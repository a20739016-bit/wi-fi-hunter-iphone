import Foundation

/// Core Bluetooth can reuse the same central identifier after a disconnect.
/// The application must see a distinct local route on every new subscription.
struct StreetSubscriptions<Value> {
    private struct Entry {
        let central: UUID
        let value: Value
    }
    private var entries: [String: Entry] = [:]
    var ids: [String] { Array(entries.keys) }
    var isEmpty: Bool { entries.isEmpty }
    subscript(_ id: String) -> Value? { entries[id]?.value }

    func id(for central: UUID) -> String? {
        entries.first { $0.value.central == central }?.key
    }

    mutating func add(_ central: UUID, _ value: @autoclosure () -> Value) -> String? {
        guard entries.count < 8, id(for: central) == nil else { return nil }
        let route = UUID().uuidString
        entries[route] = Entry(central: central, value: value())
        return route
    }

    mutating func remove(_ id: String) -> Value? {
        entries.removeValue(forKey: id)?.value
    }
}

/// One FIFO per subscription. The owner checks that the subscription is still
/// current before taking each frame. No callback runs inside a mutating method.
struct StreetInboundFrames {
    private enum Phase { case waiting, idle, delivering, closed }
    private var phase = Phase.waiting
    private var pending: [Data] = []
    var opened: Bool { phase == .idle || phase == .delivering }

    mutating func close() {
        phase = .closed
        pending.removeAll()
    }

    func canAccept(_ count: Int) -> Bool {
        phase != .closed && count > 0 && count <= 64 - pending.count
    }

    /// The caller validates every ATT request before committing a batch.
    mutating func enqueue(_ frames: [Data]) -> Bool {
        guard canAccept(frames.count) else { return false }
        pending.append(contentsOf: frames)
        return true
    }

    /// Reserve delivery while onOpen installs the link. A reentrant write may
    /// append frames but cannot start a second delivery loop.
    mutating func beginOpen() -> Bool {
        guard phase == .waiting else { return false }
        phase = .delivering
        return true
    }

    mutating func beginDelivery() -> Bool {
        guard phase == .idle, !pending.isEmpty else { return false }
        phase = .delivering
        return true
    }

    mutating func next() -> Data? {
        guard phase == .delivering else { return nil }
        guard !pending.isEmpty else { phase = .idle; return nil }
        return pending.removeFirst()
    }
}
