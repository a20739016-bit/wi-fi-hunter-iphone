/// Pure preflight state. Only the time spent in the active scene counts
/// toward the radio budget. No publication or consent clocks are changed.
struct DiscoveryPreparation {
    enum Bluetooth: String {
        case pending = "нет ответа"
        case poweredOn = "включён"
        case poweredOff = "выключен"
        case denied = "доступ ограничен"
        case unsupported = "недоступен"
    }
    enum Bonjour: String {
        case pending = "нет ответа"
        case waiting = "ожидание сети"
        case policy = "проверьте доступ к локальной сети"
        case ready = "обзор запущен, доступ не подтверждён"
        case failed = "ошибка обзора"
    }
    enum Action: Equatable {
        case checkBluetooth
        case browse
        case complete(String)
    }
    private enum Phase { case idle, waitingForScene, bluetooth, bonjour, finished }
    private var phase = Phase.idle
    private var active = false
    private var last = 0.0
    private var elapsed = 0.0
    private var changed = 0.0
    private var bluetooth = Bluetooth.pending
    private var bonjour = Bonjour.pending

    mutating func begin(active: Bool, at now: Double) -> Action? {
        guard phase == .idle else { return nil }
        self.active = active
        last = now
        phase = .waitingForScene
        return advance()
    }

    mutating func setActive(_ value: Bool, at now: Double) -> Action? {
        updateClock(now)
        if active != value {
            active = value
            // Let callbacks queued behind a system permission dialog settle.
            if active { changed = elapsed }
        }
        return advance()
    }

    mutating func radio(_ value: Bluetooth, at now: Double) -> Action? {
        guard phase == .bluetooth else { return nil }
        updateClock(now)
        if bluetooth != value { bluetooth = value; changed = elapsed }
        return advance()
    }

    mutating func network(_ value: Bonjour, at now: Double) -> Action? {
        guard phase == .bonjour else { return nil }
        updateClock(now)
        if bonjour != value { bonjour = value; changed = elapsed }
        return advance()
    }

    mutating func tick(at now: Double) -> Action? {
        updateClock(now)
        return advance()
    }

    mutating func cancel() { phase = .finished }

    private mutating func updateClock(_ now: Double) {
        guard now >= last else { return }
        if active { elapsed += now - last }
        last = now
    }

    private mutating func advance() -> Action? {
        guard active, phase != .idle, phase != .finished else { return nil }
        let stable = elapsed - changed
        if elapsed >= 8 {
            return finish()
        }
        switch phase {
        case .waitingForScene:
            phase = .bluetooth
            return .checkBluetooth
        case .bluetooth:
            // An unresponsive radio must leave time for Bonjour.
            guard elapsed >= 2.5 || (bluetooth != .pending && stable >= 0.3) else { return nil }
            phase = .bonjour
            changed = elapsed
            return .browse
        case .bonjour:
            // NWBrowser may report ready before a policy error. A policy
            // wait can also clear when the user answers the system prompt.
            guard (bonjour == .ready && stable >= 1.2) ||
                  (bonjour == .failed && stable >= 0.5) else { return nil }
            return finish()
        case .idle, .finished: return nil
        }
    }

    private mutating func finish() -> Action {
        phase = .finished
        return .complete("Bluetooth — " + bluetooth.rawValue + ". Bonjour — " + bonjour.rawValue + ".")
    }
}
