import Foundation

final class InviteGate {
    private var hits: [(String, TimeInterval)] = []
    private let now: () -> TimeInterval
    init(_ now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }
    func allow(_ key: String) -> Bool {
        let instant = now()
        hits.removeAll { $0.1 > instant || instant - $0.1 >= 60 }
        guard hits.count < 12, hits.filter({ $0.0 == key }).count < 3 else { return false }
        hits.append((key, instant))
        return true
    }
}
