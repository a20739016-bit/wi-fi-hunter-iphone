import Foundation

// Compatibility fixtures for protocol v1. The v2 map neither publishes
// viewer requests nor waits for them before honouring a confirmed grant.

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
