import Foundation

/// Only public discovery competes for two directions. A phone already
/// advertising can receive our card on the first outgoing GATT link.
/// Stagger two scanning iPhones so one starts advertising first.
struct StreetAutomaticDiscovery {
    private let limit: TimeInterval
    private let initial: TimeInterval
    private var canDefer = true
    private(set) var deadline: TimeInterval

    init(start: TimeInterval, stagger: TimeInterval = Double.random(in: 0...3)) {
        limit = start + 9
        // Two iPhones often start on the same tick. Spread their first
        // advertisements while retaining a head start for an existing peer.
        initial = start + 1.5 + min(3, max(0, stagger))
        deadline = initial
    }

    /// Only a real connection attempt earns a grace period. Repeated
    /// advertisements or new candidates cannot push the hard limit out.
    mutating func connecting(at time: TimeInterval) {
        guard canDefer, time < deadline else { return }
        deadline = limit
    }

    /// Once the last outgoing candidate has gone away there is no exchange
    /// left to protect. A fresh attempt must not silence us a second time.
    mutating func openingFailed(at time: TimeInterval) {
        guard deadline == limit, time < limit else { return }
        canDefer = false
        deadline = initial
    }

    func remaining(at time: TimeInterval, background: Bool, scannerUnavailable: Bool) -> TimeInterval {
        if background || scannerUnavailable { return 0 }
        return max(0, deadline - time)
    }
}

/// Two simultaneous GATT subscriptions can describe the same public card.
/// Only the smaller signed nonce selects a path. Its peer echoes the choice
/// on that exact encrypted link. Neither consent nor chat is implied.
final class StreetRoutes {
    enum Step: Equatable { case wait, choose, confirm, show, discard }
    private struct Entry {
        let nonce: Int64
        let card: Data
        var created: TimeInterval
        var visible = false
        var drainUntil: TimeInterval?
    }
    private let local: Int64
    private var entries: [String: Entry] = [:]
    private var elected: [Int64: String] = [:]
    private var background = false
    private var resumedUntil: TimeInterval = -.infinity
    init(_ nonce: Int64) { local = nonce }

    func preview(_ id: String, _ nonce: Int64, _ data: Data, _ negotiates: Bool, _ now: TimeInterval) -> Step {
        guard nonce != local, entries[id] == nil else { return .discard }
        if let prior = elected[nonce], let e = entries[prior], e.visible || !negotiates { return .discard }
        entries[id] = Entry(nonce: nonce, card: data, created: now)
        if !negotiates {
            elected[nonce] = id
            entries[id]?.visible = true
            return .show
        }
        guard local < nonce, elected[nonce] == nil else { return .wait }
        elected[nonce] = id
        return .choose
    }

    func choice(_ id: String) -> Step {
        guard let e = entries[id], !e.visible else { return .discard }
        if local < e.nonce {
            guard elected[e.nonce] == id else { return .discard }
            entries[id]?.visible = true
            return .show
        }
        guard elected[e.nonce] == nil else { return .discard }
        elected[e.nonce] = id
        entries[id]?.visible = true
        return .confirm
    }

    func card(_ id: String) -> Data? {
        guard let item = entries[id], item.visible else { return nil }
        return item.card
    }
    // A late duplicate has no entry of its own. Look up the selected route by nonce.
    func duplicateOwner(_ id: String, _ nonce: Int64) -> String? {
        guard let owner = elected[nonce], owner != id else { return nil }
        return owner
    }
    func duplicateOwner(_ id: String) -> String? {
        guard let item = entries[id] else { return nil }
        return duplicateOwner(id, item.nonce)
    }
    func redundant(_ id: String) -> [String] {
        guard let item = entries[id], item.visible else { return [] }
        return entries.compactMap { $0.key != id && $0.value.nonce == item.nonce ? $0.key : nil }
    }
    func setBackground(_ value: Bool, at now: TimeInterval) {
        guard background != value else { return }
        background = value
        if !value { resumedUntil = now + 2 }
    }

    func expired(_ t: TimeInterval) -> [String] {
        var expired: [String] = []
        for (id, item) in entries where !item.visible {
            // Only expire the elector's active path. Its standby gets a fresh
            // deadline when promoted, even when both arrived in the same tick.
            if local < item.nonce {
                guard elected[item.nonce] == id, t - item.created >= 15 else { continue }
            } else {
                guard t - item.created >= 35 else { continue }
            }
            // On wake the first timer can run before either the scene callback
            // or an already queued encrypted choice. Give it one bounded turn
            // to drain. Never renew a publication or an invitation here.
            if let deadline = item.drainUntil {
                if t >= deadline { expired.append(id) }
            } else if background || t < resumedUntil {
                entries[id]?.drainUntil = background ? t + 2 : resumedUntil
            } else {
                expired.append(id)
            }
        }
        return expired
    }
    /// If the first choice died before confirmation, try a surviving path.
    func remove(_ id: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String? {
        guard let item = entries.removeValue(forKey: id), elected[item.nonce] == id else { return nil }
        elected[item.nonce] = nil
        guard !item.visible, local < item.nonce,
              let next = entries.first(where: { $0.value.nonce == item.nonce })?.key else { return nil }
        entries[next]?.created = now
        elected[item.nonce] = next
        return next
    }
    func keepOnly(_ id: String) {
        entries = entries.filter { $0.key == id }
        elected = elected.filter { $0.value == id }
    }
}

/// Service Changed invalidates specific Core Bluetooth objects. A later
/// registration on the same Android phone normally has the very same UUID.
struct StreetServicePath<Service: AnyObject> {
    enum Action: Equatable { case ignore, rediscover, close }
    var current: Service?
    private var refreshed = false

    mutating func invalidate(_ invalidated: [Service], opened: Bool) -> Action {
        guard let current, invalidated.contains(where: { $0 === current }) else { return .ignore }
        self.current = nil
        // Never splice a replacement service into an authenticated link.
        guard !opened, !refreshed else { return .close }
        refreshed = true
        return .rediscover
    }
}

/// An optional foreground observation supplements the service-filtered scan.
/// It must not outlive a role change, a lock, or a switch to private recovery.
struct StreetForegroundProbe {
    private var next = TimeInterval.infinity
    private var until = -TimeInterval.infinity
    private var cooldown = -TimeInterval.infinity

    mutating func arm(at now: TimeInterval, startingSearch: Bool = false) {
        until = -.infinity
        next = max(cooldown, now + (startingSearch ? 2 : 8))
    }

    mutating func observe(_ now: TimeInterval, foreground: Bool, publicSearch: Bool, idle: Bool) -> Bool {
        guard foreground, publicSearch, idle else {
            arm(at: now)
            return false
        }
        if now >= next {
            until = now + 8
            cooldown = now + 60
            next = cooldown
        }
        return now < until
    }

    // A name, RSSI, or a similar UUID must never trigger a GATT connection.
    static func matches<ID: Hashable>(_ service: ID, advertised: [ID]?, overflow: [ID]?,
                                      serviceData: [ID: Data]?) -> Bool {
        advertised?.contains(service) == true || overflow?.contains(service) == true ||
            serviceData?[service] != nil
    }
}

/// Delay only the first attempt for each new candidate, without postponing
/// it when duplicate advertisements arrive. All times are monotonic seconds.
struct StreetAttemptWindow {
    private(set) var seen = -Double.infinity
    private(set) var lastAttempt = -Double.infinity
    private(set) var retryAt: TimeInterval
    private var initial = true
    private var reusedSignal = false
    private var disconnectDeadline: TimeInterval?

    init(first: TimeInterval, jitter: TimeInterval = Double.random(in: 0...1.5)) {
        retryAt = first + jitter
    }
    mutating func observe(_ time: TimeInterval) {
        seen = time
        reusedSignal = false
    }
    mutating func attempted(_ time: TimeInterval) {
        initial = false
        lastAttempt = time
        disconnectDeadline = nil
    }
    mutating func deferUntil(_ time: TimeInterval, delay: TimeInterval, earlyBackgroundFailure earlyOpeningFailure: Bool = false,
                             waitingForDisconnect: Bool = false) {
        initial = false
        disconnectDeadline = nil
        retryAt = time + delay
        // iOS may coalesce discoveries. Only a transient opening failure
        // before subscription may reuse it once, within its ORIGINAL lifetime.
        if earlyOpeningFailure, !reusedSignal, lastAttempt.isFinite, lastAttempt <= time,
           time >= seen, delay > 0, retryAt - seen <= 6 {
            reusedSignal = true
            // Cancel is asynchronous. Further advertisements must not extend
            // the deadline of a callback belonging to the old connection.
            if waitingForDisconnect { disconnectDeadline = seen + 6 }
        } else {
            seen = -.infinity
        }
    }
    mutating func disconnected(_ time: TimeInterval) -> Bool {
        guard let deadline = disconnectDeadline else { return false }
        disconnectDeadline = nil
        return time <= deadline && time >= lastAttempt
    }
    mutating func replacedPeripheral() { disconnectDeadline = nil }
    func ready(_ time: TimeInterval, background: Bool = false) -> Bool {
        // Core Bluetooth coalesces discoveries while suspended. The very
        // first event must be usable without a second event or timer tick.
        if let deadline = disconnectDeadline, time <= deadline { return false }
        return (time >= retryAt || (initial && background)) && (0...6).contains(time - seen)
    }
    // A single advertisement may arrive during a short retry delay. Delegate
    // the remaining pause to iOS only if that signal will still be fresh.
    func connectionDelay(_ time: TimeInterval, background: Bool) -> TimeInterval? {
        if let deadline = disconnectDeadline, time <= deadline { return nil }
        if ready(time, background: background) { return 0 }
        guard background, time >= seen, retryAt > time, retryAt - seen <= 6 else { return nil }
        return retryAt - time
    }
}

/// Retire a duplicate with its owner. Dismissals and validation failures stay blocked.
struct StreetCandidateGate {
    private var owner: String?
    private(set) var blocked = false

    mutating func dismiss(duplicateOf: String?) {
        guard !blocked else { return }
        blocked = true
        owner = duplicateOf
    }

    mutating func retire(_ id: String, retry: Bool) -> Bool {
        guard owner == id else { return false }
        owner = nil
        blocked = !retry
        return retry
    }
}
