import Foundation

/// Tracks the two independent asynchronous callbacks in each half of a refresh.
/// Never create new SDK wrappers during a refresh. Their deinit calls stop on the shared core.
struct DiscoveryRefresh {
    enum Phase { case idle, stopping, pendingStart, starting }
    private(set) var phase: Phase = .idle
    private var acknowledgements: Set<DualSearch.Channel> = []
    private(set) var ticket: UInt64 = 0

    mutating func begin() -> UInt64? {
        guard phase == .idle else { return nil }
        ticket &+= 1
        phase = .stopping
        acknowledgements.removeAll()
        return ticket
    }
    func accepts(_ expected: Phase, _ channel: DualSearch.Channel, _ id: UInt64) -> Bool {
        (expected == .stopping || expected == .starting) && phase == expected &&
            ticket == id && !acknowledgements.contains(channel)
    }
    mutating func acknowledge(_ expected: Phase, _ channel: DualSearch.Channel, _ id: UInt64) {
        guard accepts(expected, channel, id) else { return }
        acknowledgements.insert(channel)
        if acknowledgements.count == 2 {
            phase = expected == .stopping ? .pendingStart : .idle
            acknowledgements.removeAll()
        }
    }
    mutating func resume(foreground: Bool, canScan: Bool) -> UInt64? {
        guard phase == .pendingStart, foreground, canScan else { return nil }
        phase = .starting
        return ticket
    }
    mutating func cancel() {
        phase = .idle
        acknowledgements.removeAll()
    }
}
