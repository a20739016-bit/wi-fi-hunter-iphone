import Foundation

/// Both managers share one main queue. Prefixes are local routing information.
/// Never put a Core Bluetooth identifier in a public card or diagnostic event.
final class StreetRadio {
    private let central: StreetCentral
    private let peripheral: StreetPeripheral
    private let resumeAsPeripheral: Bool?
    private var automatic: StreetAutomaticDiscovery?
    private var publicationStarted = false
    private var pendingPublication: DispatchWorkItem?
    let routes: StreetRoutes
    private var running = false
    private var background = false
    var canContinueSearch: () -> Bool = { true }
    private var active = Set<String>()
    private var failed = Set<String>()
    private var errors: [String: String] = [:]
    var onRoleReady: (Bool) -> Void = { _ in }
    private var locked: String?
    var onProgress: (DiscoveryDiagnostics.Event) -> Void = { _ in }
    private var receivedSignal = false
    private var scanPaused = false
    private var publicationStatus: String?
    var onReady: () -> Void = {}
    var onFailure: (String) -> Void = { _ in }
    var onState: (String) -> Void = { _ in }
    var onOpen: (String) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }
    var onFrame: (String, Data) -> Void = { _, _ in }
    var onSignal: (String, Int) -> Void = { _, _ in }

    init(_ nonce: Int64) {
        routes = StreetRoutes(nonce)
        resumeAsPeripheral = nil
        central = StreetCentral()
        peripheral = StreetPeripheral()
    }

    // Recreate only the previous role. The ephemeral UUID selects the peer
    // to try, but only StreetLink can authenticate the previous session.
    init(_ nonce: Int64, resumeAsPeripheral: Bool, service: UUID) {
        routes = StreetRoutes(nonce)
        self.resumeAsPeripheral = resumeAsPeripheral
        central = StreetCentral(recoveryService: service)
        peripheral = StreetPeripheral(recoveryService: service)
    }
    // Bluetooth may wake the app before the publication timer runs. Recheck
    // expiry on the event itself, before opening a link or sending any card.
    private func permitted() -> Bool {
        guard running else { return false }
        guard locked == nil, !canContinueSearch() else { return true }
        stop()
        onFailure(resumeAsPeripheral == nil ? "Срок поиска истёк. Подтвердите новый запрос." :
                  "Не удалось восстановить Bluetooth. Повторите поиск.")
        return false
    }

    func setBackground(_ value: Bool) {
        guard background != value else { return }
        background = value
        if running && !permitted() { return }
        routes.setBackground(value, at: ProcessInfo.processInfo.systemUptime)
        central.setBackground(value)
        peripheral.setBackground(value)
        guard running, locked == nil else { return }
        if value, pendingPublication != nil { beginPublication() }
        onProgress(value ? .bleBackground : .bleForeground)
        report()
    }
    func isPeripheral(_ id: String) -> Bool { id.hasPrefix("p") }
    private func raw(_ id: String) -> String { String(id.dropFirst()) }
    func supportsSelection(_ id: String) -> Bool {
        !isPeripheral(id) && central.supportsSelection(raw(id))
    }
    private func ready(_ side: String) {
        guard running, locked == nil, !failed.contains(side) else { return }
        let first = active.isEmpty
        guard active.insert(side).inserted else { return }
        onRoleReady(side == "p")
        if first { onReady() }
        report()
    }
    private func report() {
        guard running, locked == nil else { return }
        if resumeAsPeripheral != nil {
            onState("Восстанавливаем связь Bluetooth…")
            return
        }
        let scan: String
        if failed.contains("c") { scan = "недоступен" }
        else if scanPaused { scan = "пауза, сохранены ранее открытые соединения" }
        else if active.contains("c") { scan = receivedSignal ? "сигнал получен" : "идёт" }
        else { scan = "запуск" }
        let ad: String
        if failed.contains("p") { ad = "недоступна" }
        else if pendingPublication != nil { ad = "автозапуск" }
        else if let publicationStatus { ad = publicationStatus }
        else { ad = active.contains("p") ? "идёт" : "запуск" }
        let details = ["c", "p"].compactMap { errors[$0] }.joined(separator: " ")
        let summary = "Только Bluetooth · Поиск — " + scan + ". Публикация — " + ad + "." +
            (background ? " В фоне iOS может обнаруживать устройства медленнее." : "")
        onState(details.isEmpty ? summary : summary + " " + details)
    }
    private func failure(_ side: String, _ reason: String) {
        guard running else { return }
        errors[side] = reason
        failed.insert(side)
        active.remove(side)
        if resumeAsPeripheral != nil || failed.count == 2 || locked?.hasPrefix(side) == true {
            onFailure(reason)
        } else if locked == nil {
            if side == "c", pendingPublication != nil { beginPublication() }
            report()
        }
    }
    // Recheck the monotonic deadline when the timer fires. A connection may
    // have started in the meantime, or the search may have expired.
    private func schedulePublication() {
        guard running, locked == nil, !publicationStarted, let automatic, permitted() else { return }
        let delay = automatic.remaining(at: ProcessInfo.processInfo.systemUptime,
                                        background: background,
                                        scannerUnavailable: scanPaused || failed.contains("c"))
        guard delay > 0 else { beginPublication(); return }
        let task = DispatchWorkItem { [weak self] in self?.schedulePublication() }
        pendingPublication = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }
    private func cancelPublicationTimer() {
        pendingPublication?.cancel()
        pendingPublication = nil
        automatic = nil
    }
    private func beginPublication() {
        cancelPublicationTimer()
        guard running, locked == nil, !publicationStarted, resumeAsPeripheral != false, permitted() else { return }
        publicationStarted = true
        peripheral.start()
    }
    func start() {
        guard !running else { return }
        running = true
        guard permitted() else { return }
        central.canContinue = { [weak self] in self?.permitted() == true }
        peripheral.canContinue = { [weak self] in self?.permitted() == true }
        if background { onProgress(.bleBackground) }
        central.onProgress = { [weak self] event in
            guard let self, self.running, self.locked == nil else { return }
            self.onProgress(event)
            switch event {
            case .signal: self.receivedSignal = true
            case .bleAttempt:
                self.automatic?.connecting(at: ProcessInfo.processInfo.systemUptime)
            case .blePaused:
                self.scanPaused = true
                if self.pendingPublication != nil { self.beginPublication() }
            case .bleResumed: self.scanPaused = false
            default: return
            }
            self.report()
        }
        peripheral.onProgress = { [weak self] event in
            guard let self, self.running, self.locked == nil else { return }
            self.onProgress(event)
            switch event {
            case .bleServiceRetry: self.publicationStatus = "повторная регистрация службы"
            case .bleServiceRegistered: self.publicationStatus = nil
            case .blePublicationRestart: self.publicationStatus = "запуск повторно"
            case .blePublicationPaused: self.publicationStatus = "пауза, сохранены ранее открытые соединения"
            case .blePublicationResumed: self.publicationStatus = nil
            default: return
            }
            self.report()
        }
        central.onReady = { [weak self] in self?.ready("c") }
        central.onIdleAfterDisconnect = { [weak self] in
            guard let self, self.running, self.locked == nil, self.resumeAsPeripheral == nil,
                  self.pendingPublication != nil, !self.publicationStarted else { return }
            self.automatic?.openingFailed(at: ProcessInfo.processInfo.systemUptime)
            self.pendingPublication?.cancel()
            self.pendingPublication = nil
            self.schedulePublication()
        }
        peripheral.onReady = { [weak self] in self?.ready("p") }
        central.onFailure = { [weak self] in self?.failure("c", $0) }
        peripheral.onFailure = { [weak self] in self?.failure("p", $0) }
        central.onOpen = { [weak self] in self?.onOpen("c" + $0) }
        peripheral.onOpen = { [weak self] in self?.onOpen("p" + $0) }
        central.onClose = { [weak self] in self?.onClose("c" + $0) }
        peripheral.onClose = { [weak self] in self?.onClose("p" + $0) }
        central.onFrame = { [weak self] in self?.onFrame("c" + $0, $1) }
        peripheral.onFrame = { [weak self] in self?.onFrame("p" + $0, $1) }
        central.onSignal = { [weak self] in self?.onSignal("c" + $0, $1) }
        if let resumeAsPeripheral {
            // Private recovery reuses exactly the negotiated role and UUID.
            if resumeAsPeripheral { beginPublication() } else { central.start() }
        } else {
            automatic = StreetAutomaticDiscovery(start: ProcessInfo.processInfo.systemUptime)
            schedulePublication()
            if running { central.start() }
        }
    }
    func writeProgress(_ id: String) -> StreetWriteProgress? {
        guard running, locked == id else { return nil }
        return isPeripheral(id) ? peripheral.writeProgress(raw(id)) : central.writeProgress(raw(id))
    }
    func send(_ id: String, _ frame: Data) -> Bool {
        guard permitted(), locked == nil || locked == id else { return false }
        return isPeripheral(id) ? peripheral.send(raw(id), frame) : central.send(raw(id), frame)
    }
    func retry(_ id: String) {
        central.retireRoute(id, retry: true)
        if isPeripheral(id) { peripheral.drop(raw(id)) } else { central.retry(raw(id)) }
    }
    func drop(_ id: String, duplicateOf: String? = nil) {
        central.retireRoute(id, retry: false)
        if isPeripheral(id) { peripheral.drop(raw(id)) } else { central.drop(raw(id), duplicateOf: duplicateOf) }
    }
    func keepOnly(_ id: String) {
        cancelPublicationTimer()
        locked = id
        routes.keepOnly(id)
        onState("Только Bluetooth · На связи. Поиск и публикация остановлены.")
        if isPeripheral(id) {
            peripheral.keepOnly(raw(id))
            central.stop()
        } else {
            central.keepOnly(raw(id))
            peripheral.stop()
        }
    }
    func stop() {
        guard running else { return }
        running = false
        cancelPublicationTimer()
        publicationStarted = false
        let details = ["c", "p"].compactMap { errors[$0] }.joined(separator: " ")
        onState("Только Bluetooth · Каналы остановлены." + (details.isEmpty ? "" : " " + details))
        central.stop()
        peripheral.stop()
    }
}
