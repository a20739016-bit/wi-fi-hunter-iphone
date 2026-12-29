import Foundation

/// Android can receive the CCCD response before Core Bluetooth dispatches
/// didSubscribeTo on the iPhone. Only the initial commitment fragment may
/// wait for that callback. Holding a request neither accepts it nor opens a link.
struct StreetPendingCommitments<Request> {
    struct Item {
        let token = UUID()
        let request: Request
        let frame: Data
        let received: TimeInterval

        func timely(at time: TimeInterval) -> Bool {
            time >= received && time < received + 0.3
        }
    }

    private var waiting: [UUID: Item] = [:]
    private var retired = Set<UUID>()

    // Drop is local. A delayed or duplicate subscribe must not recreate the
    // dropped route before the corresponding unsubscribe has been observed.
    func canSubscribe(_ central: UUID) -> Bool {
        !retired.contains(central) && retired.count < 64
    }

    mutating func hold(_ request: Request, from central: UUID, frame: Data,
                       at time: TimeInterval) -> UUID? {
        guard canSubscribe(central), waiting.count < 8, waiting[central] == nil,
              frame.count == 20, frame.starts(with: [0, 0, 0, 33]),
              let kind = frame.dropFirst(4).first, kind == 1 || kind == 9 else { return nil }
        let item = Item(request: request, frame: frame, received: time)
        waiting[central] = item
        return item.token
    }

    // Take ownership before responding. An old timer cannot consume a new
    // request even when Core Bluetooth reuses a central's identifier.
    mutating func take(_ central: UUID, token: UUID? = nil) -> Item? {
        if let token, waiting[central]?.token != token { return nil }
        return waiting.removeValue(forKey: central)
    }

    mutating func retire(_ central: UUID) { retired.insert(central) }
    mutating func unsubscribed(_ central: UUID) { retired.remove(central) }

    mutating func drain() -> [Item] {
        let items = Array(waiting.values)
        waiting.removeAll()
        retired.removeAll()
        return items
    }
}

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
