import Foundation

/// Core Bluetooth applies notification backpressure to the entire manager.
/// A lost readiness callback must not leave the next subscriber blocked.
final class StreetNotificationGate {
    typealias Schedule = (TimeInterval, @escaping () -> Void) -> Void
    private let schedule: Schedule
    private var generation: UInt64 = 0
    private var retry: (() -> Void)?
    var blocked: Bool { retry != nil }

    init(schedule: @escaping Schedule = { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
    }) {
        self.schedule = schedule
    }

    /// Only call after updateValue returned false. The frame stays at the
    /// head of its queue until Core Bluetooth accepts it or its owner leaves.
    func wait(_ action: @escaping () -> Void) {
        guard !blocked else { return }
        retry = action
        let current = generation
        schedule(2) { [weak self] in
            guard let self, self.generation == current else { return }
            self.ready()
        }
    }

    func ready() {
        guard let action = retry else { return }
        cancel()
        action()
    }

    func cancel() {
        generation &+= 1
        retry = nil
    }
}
