import Foundation

/// The relay authenticates peer, topic and envelope first. Control packets carry
/// only a type and timestamp. Neither a location nor a stop marker is a request.
enum WatchSignal: String {
    case W1, H1

    func event(_ ms: Int64) -> BookEvent {
        BookEvent(id: UUID().uuidString.lowercased(), kind: "text", text: "\(rawValue)|\(ms)",
                  at: ms / 1000, until: 0, outgoing: true)
    }

    func read(_ e: BookEvent, _ now: Int64) -> Int64? {
        guard !e.outgoing, e.kind == "text", e.until == 0, (4...18).contains(e.text.utf8.count),
              e.text.hasPrefix(rawValue + "|") else { return nil }
        let stamp = e.text.dropFirst(3)
        guard let ms = Int64(stamp), ms > 0, String(ms) == stamp, ms / 1000 == e.at,
              ms > now - 50_000, ms <= now + 5_000 else { return nil }
        return ms
    }
}

/// One in-memory high-water mark per signal per peer, including across reconnects.
final class WatchGate {
    private var watch: Int64 = 0
    private var hello: Int64 = 0
    private var expires: Int64 = 0
    private var elapsedExpiry: Int64 = 0
    private var nextHello: Int64 = 0
    private var nextAnswer: Int64 = 0
    private var nextReady: Int64 = 0

    func clearInterest() { expires = 0; elapsedExpiry = 0 }

    func wanted(_ now: Int64, _ up: Int64) -> Bool {
        if now >= expires || up >= elapsedExpiry || watch > now + 5_000 { clearInterest() }
        return expires > 0
    }

    @discardableResult func accept(_ e: BookEvent, _ now: Int64, _ up: Int64) -> Bool {
        guard let ms = WatchSignal.W1.read(e, now), ms > watch else { return false }
        watch = ms
        expires = min(ms, now) + 180_000
        elapsedExpiry = up + (expires - now)
        return true
    }

    func sendHello(_ now: Int64, _ up: Int64) -> Bool {
        guard !wanted(now, up), up >= nextHello else { return false }
        nextHello = up + 90_000
        return true
    }

    // The viewer's first W1 can precede the sender opening its stream. Answer
    // the first H1 even if we sent a periodic W1 just before it arrived.
    func answer(_ e: BookEvent, _ now: Int64, _ up: Int64) -> Bool {
        guard let ms = WatchSignal.H1.read(e, now), ms > hello else { return false }
        hello = ms
        guard up >= nextAnswer else { return false }
        nextAnswer = up + 30_000
        return true
    }

    // A rapid reconnect must delay the first packet, not skip a whole renewal.
    func announcementDelay(_ up: Int64) -> Int64 {
        guard up >= nextReady else { return nextReady - up }
        nextReady = up + 10_000
        return 0
    }
}

/// Drop keys and viewer interest immediately on removal. Retain only short-lived
/// replay and rate-limit counters across a disconnect.
final class WatchList {
    private let limit: Int
    private(set) var people = [String: BookContact]()
    private var counters = [String: WatchGate]()
    private var retired = [String: Int64]()

    init(_ limit: Int) { self.limit = limit }
    func gate(_ peer: String) -> WatchGate? { people[peer] == nil ? nil : counters[peer] }

    func select(_ input: [BookContact], _ up: Int64) -> Bool {
        var next = [String: BookContact]()
        if input.count <= limit, Set(input.map(\.peer)).count == input.count,
           input.allSatisfy({ $0.selfId == input.first?.selfId && $0.peer != $0.selfId }) {
            for var c in input {
                c.events = []
                next[c.peer] = c
            }
        }
        func retained(_ c: BookContact) -> Bool {
            guard let other = next[c.peer] else { return false }
            return c.selfId == other.selfId && c.secret == other.secret
        }
        if next.count == people.count && people.values.allSatisfy(retained) { return false }
        for c in people.values where !retained(c) {
            counters[c.peer]?.clearInterest()
            retired[c.peer] = up + 180_000
        }
        for (peer, deadline) in retired where deadline <= up {
            counters[peer] = nil
            retired[peer] = nil
        }
        for peer in next.keys {
            retired[peer] = nil
            if counters[peer] == nil { counters[peer] = WatchGate() }
        }
        people = next
        return true
    }
}

#if canImport(CryptoKit)
private var watchNow: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
private var watchUptime: Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }

@available(macOS 12.0, *)
@MainActor private final class WatchPosts {
    private var jobs = [UUID: Task<Void, Never>]()

    func send(_ c: BookContact, _ signal: WatchSignal) {
        let id = UUID()
        jobs[id] = Task { @MainActor [weak self] in
            defer { self?.jobs[id] = nil }
            guard !Task.isCancelled else { return }
            // Never queue a failed packet or put it in chat history.
            try? await LiveRelay.publish(contact: c, event: signal.event(watchNow))
        }
    }

    func cancel() {
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
    }

    deinit { for job in jobs.values { job.cancel() } }
}

/// The sharing screen calls update only for currently granted recipients.
@available(macOS 12.0, *)
@MainActor final class LiveWatch {
    private var closed = false
    private let channels = WatchList(3)
    private let posts = WatchPosts()
    private var subscription: Task<Void, Never>?
    private var stream: UUID?

    func wanted(_ peer: String) -> Bool {
        channels.gate(peer)?.wanted(watchNow, watchUptime) == true
    }

    func update(_ contacts: [BookContact]) {
        guard !closed, channels.select(contacts, watchUptime) else { return }
        stream = nil
        subscription?.cancel()
        subscription = nil
        posts.cancel()
        let people = Array(channels.people.values)
        guard !people.isEmpty else { return }
        subscription = Task { @MainActor [weak self] in
            var backoff: UInt64 = 2
            while !Task.isCancelled, self != nil {
                let token = UUID()
                self?.stream = token
                let start = watchUptime
                do {
                    try await LiveRelay.stream(contacts: people, ready: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.stream == token else { return }
                            for c in people where self.channels.gate(c.peer)?.sendHello(watchNow, watchUptime) == true {
                                self.posts.send(c, .H1)
                            }
                        }
                    }, receive: { [weak self] peer, event in
                        Task { @MainActor [weak self] in
                            guard let self, self.stream == token else { return }
                            self.channels.gate(peer)?.accept(event, watchNow, watchUptime)
                        }
                    })
                } catch { if Task.isCancelled { return } }
                guard !Task.isCancelled, self?.stream == token else { return }
                self?.stream = nil
                if watchUptime - start >= 60_000 { backoff = 2 }
                do { try await Task.sleep(nanoseconds: backoff * 1_000_000_000) } catch { return }
                backoff = min(backoff * 2, 30)
            }
        }
    }

    func close() {
        update([])
        closed = true
    }

    deinit { subscription?.cancel() }
}

/// W1 exists only while the viewer explicitly subscribes to selected contacts.
@available(macOS 12.0, *)
@MainActor final class LiveViewer {
    private let channels = WatchList(10)
    private let posts = WatchPosts()
    private var timers = [Task<Void, Never>]()

    func ready(_ contacts: [BookContact]) {
        guard channels.select(contacts, watchUptime) else { return }
        for timer in timers { timer.cancel() }
        timers.removeAll()
        posts.cancel()
        for c in channels.people.values {
            guard let gate = channels.gate(c.peer) else { continue }
            timers.append(Task { @MainActor [weak self] in
                while !Task.isCancelled, self != nil {
                    let wait = gate.announcementDelay(watchUptime)
                    if wait == 0 { self?.posts.send(c, .W1) }
                    let ms: UInt64 = wait > 0 ? UInt64(wait) : 120_000
                    do { try await Task.sleep(nanoseconds: ms * 1_000_000) } catch { return }
                }
            })
        }
    }

    func incoming(_ peer: String, _ event: BookEvent) {
        guard let c = channels.people[peer],
              channels.gate(peer)?.answer(event, watchNow, watchUptime) == true else { return }
        posts.send(c, .W1)
    }

    func reset() { ready([]) }

    deinit { for timer in timers { timer.cancel() } }
}
#endif
