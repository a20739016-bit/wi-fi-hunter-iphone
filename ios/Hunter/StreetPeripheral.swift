import Foundation
import CoreBluetooth

/// Event-driven iPhone transport. All entry points and callbacks run on the main queue.
/// A subscription is a transport connection only. Consent belongs to the caller.
final class StreetPeripheral: NSObject, CBPeripheralManagerDelegate {
    var onProgress: (DiscoveryDiagnostics.Event) -> Void = { _ in }
    var canContinue: () -> Bool = { true }
    private var background = false
    var onReady: () -> Void = {}
    var onFailure: (String) -> Void = { _ in }
    var onOpen: (String) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }
    var onFrame: (String, Data) -> Void = { _, _ in }

    private static let serviceID = CBUUID(string: "8D683553-5B05-4B70-841F-8D3A7C448C01")
    private static let rxID = CBUUID(string: "8D683553-5B05-4B70-841F-8D3A7C448C02")
    private static let txID = CBUUID(string: "8D683553-5B05-4B70-841F-8D3A7C448C03")
    private static let selectionID = CBUUID(string: "8D683553-5B05-4B70-841F-8D3A7C448C04")
    private static let frameLimit = 20
    private static let queueLimit = 2048
    private let recoveryService: CBUUID?
    init(recoveryService: UUID? = nil) {
        self.recoveryService = recoveryService.map { CBUUID(string: $0.uuidString) }
        super.init()
    }

    private final class Peer {
        let central: CBCentral
        var inbound = StreetInboundFrames()
        var opened: Bool { inbound.opened }
        var frames: ArraySlice<Data> = []
        let writes = StreetWriteProgress()
        init(_ central: CBCentral) { self.central = central }

        func sent() {
            frames.removeFirst()
            writes.advance()
            // A slice may keep consumed entries alive during a long conversation.
            if frames.isEmpty { frames = [] }
            else if frames.startIndex >= 256 { frames = ArraySlice(Array(frames)) }
        }
    }

    private enum Phase { case stopped, poweringUp, adding, retrying, advertising, ready }
    private var phase = Phase.stopped
    private var manager: CBPeripheralManager?
    private var tx: CBMutableCharacteristic?
    private var peers = StreetSubscriptions<Peer>()
    private var commitments = StreetPendingCommitments<CBATTRequest>()
    private var pending: [String] = [] // One entry per nonempty FIFO, round robin.
    private let notifications = StreetNotificationGate()
    private var locked = false
    private var publicationTimer: Timer?
    private var publication = StreetPublicationHealth(start: 0)
    private var registration = StreetServiceRegistration()

    func setBackground(_ value: Bool) {
        guard background != value else { return }
        background = value
        if value {
            // Do not withdraw the service or the iOS overflow advertisement.
            stopPublicationWatch()
            if phase == .advertising { checkPublication() }
        } else if !locked, phase == .adding || phase == .advertising || phase == .ready {
            guard manager?.state == .poweredOn, canContinue() else { return }
            let now = ProcessInfo.processInfo.systemUptime
            registration.returnedToForeground(at: now)
            publication.returnedToForeground(at: now)
            startPublicationWatch()
            checkPublication()
        }
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard phase == .stopped else { return }
        registration = StreetServiceRegistration()
        startManager()
    }

    private func startManager() {
        phase = .poweringUp
        manager = CBPeripheralManager(delegate: self, queue: .main,
                                      options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        tearDown()
    }

    deinit { tearDown() }

    private func tearDown() {
        stopPublicationWatch()
        let old = manager
        manager = nil
        phase = .stopped
        old?.delegate = nil
        rejectPendingWrites(old)
        if let old, old.state == .poweredOn {
            old.stopAdvertising()
            old.removeAllServices()
        }
        tx = nil
        for id in peers.ids { peers.remove(id)?.inbound.close() }
        pending.removeAll()
        notifications.cancel()
        locked = false
    }

    private func rejectPendingWrites(_ peripheral: CBPeripheralManager?) {
        let held = commitments.drain()
        guard let peripheral, peripheral.state == .poweredOn else { return }
        for item in held { peripheral.respond(to: item.request, withResult: .insufficientAuthorization) }
    }

    private func fail(_ message: String) {
        let opened = peers.ids.filter { peers[$0]?.opened == true }
        let close = onClose
        let failure = onFailure
        tearDown()
        for id in opened { close(id) }
        failure(message)
    }

    /// Intentional local removals are silent. Only a fresh subscription can reopen
    /// a dropped channel. Core Bluetooth does not let a peripheral disconnect a central.
    func drop(_ id: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        if let peer = peers.remove(id) {
            commitments.retire(peer.central.identifier)
            peer.inbound.close()
        }
        pending.removeAll { $0 == id }
        if pending.isEmpty { notifications.cancel() }
    }

    func keepOnly(_ id: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard phase == .ready, !locked, peers[id]?.opened == true else { return }
        locked = true
        rejectPendingWrites(manager)
        stopPublicationWatch()
        if let manager, manager.state == .poweredOn { manager.stopAdvertising() }
        for other in peers.ids where other != id { drop(other) }
    }

    private func closed(_ id: String) {
        let wasOpen = peers[id]?.opened == true
        drop(id)
        if wasOpen { onClose(id) }
    }

    func writeProgress(_ id: String) -> StreetWriteProgress? { peers[id]?.writes }

    /// True means accepted locally, not a delivery acknowledgement.
    func send(_ id: String, _ frame: Data) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard phase == .ready, manager?.state == .poweredOn, tx != nil,
              let peer = peers[id], peer.opened, (1...Self.frameLimit).contains(frame.count),
              frame.count <= peer.central.maximumUpdateValueLength,
              peer.frames.count < Self.queueLimit else { return false }
        if peer.frames.isEmpty { pending.append(id) }
        peer.frames.append(frame)
        peer.writes.enqueue()
        drain()
        return true
    }

    private func drain() {
        guard !notifications.blocked, phase == .ready, let manager, manager.state == .poweredOn,
              let tx, canContinue() else { return }
        while let id = pending.first {
            guard let peer = peers[id], let frame = peer.frames.first else {
                pending.removeFirst()
                continue
            }
            // Backpressure applies to the manager. Retry this exact frame on readiness.
            guard manager.updateValue(frame, for: tx, onSubscribedCentrals: [peer.central]) else {
                notifications.wait { [weak self] in self?.drain() }
                return
            }
            peer.sent()
            pending.removeFirst()
            if !peer.frames.isEmpty { pending.append(id) }
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard manager === peripheral, canContinue() else { return }
        notifications.ready()
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard manager === peripheral, canContinue() else { return }
        switch peripheral.state {
        case .poweredOn:
            guard phase == .poweringUp else { return }
            let service = CBMutableService(type: Self.serviceID, primary: true)
            let input = CBMutableCharacteristic(type: Self.rxID, properties: [.write],
                                                value: nil, permissions: [.writeable])
            let output = CBMutableCharacteristic(type: Self.txID, properties: [.notify],
                                                 value: nil, permissions: [])
            tx = output
            // Optional marker. A 0.23 central simply ignores it.
            let marker = CBMutableCharacteristic(type: Self.selectionID, properties: [.read],
                                                 value: Data([1]), permissions: [.readable])
            service.characteristics = [input, output, marker]
            phase = .adding
            registration.begin(at: ProcessInfo.processInfo.systemUptime)
            startPublicationWatch()
            peripheral.add(service)
        case .unknown:
            if phase != .poweringUp { fail("Связь Bluetooth прервана. Запустите поиск заново.") }
        case .poweredOff:
            fail("Bluetooth выключен. Включите его в настройках iPhone и повторите поиск.")
        case .unauthorized:
            fail("Нет доступа к Bluetooth. На iPhone откройте «Настройки» → «Конфиденциальность и безопасность» → Bluetooth и разрешите доступ приложению.")
        case .unsupported:
            fail("Этот iPhone не поддерживает публикацию по Bluetooth.")
        case .resetting:
            if recoveryService != nil, phase == .poweringUp { return }
            fail("Bluetooth перезапускается. Повторите поиск через несколько секунд.")
        @unknown default:
            fail("Bluetooth недоступен. Проверьте настройки iPhone.")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard manager === peripheral, phase == .adding, service.uuid == Self.serviceID, canContinue() else { return }
        guard peripheral.state == .poweredOn else {
            fail("Служба Bluetooth недоступна. Проверьте Bluetooth и повторите поиск.")
            return
        }
        checkRegistration(peripheral, result: error == nil)
    }

    // Both initial and watchdog restarts must use the same locator. The
    // characteristics remain on the ordinary GATT service for cache stability.
    private func advertise(_ peripheral: CBPeripheralManager) {
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [recoveryService ?? Self.serviceID]])
    }

    private func checkRegistration(_ peripheral: CBPeripheralManager, result: Bool? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        switch registration.step(now, result: result) {
        case .wait: break
        case .registered:
            phase = .advertising
            publication = StreetPublicationHealth(start: now)
            advertise(peripheral)
            onProgress(.bleServiceRegistered)
        case .retry:
            // No stream has opened in .adding. Replace only this role. Old
            // callbacks and pending writes must not enter the new service.
            phase = .retrying
            rejectPendingWrites(peripheral)
            stopPublicationWatch()
            onProgress(.bleServiceRetry)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak peripheral] in
                guard let self, let peripheral, self.manager === peripheral,
                      self.phase == .retrying, !self.locked, self.canContinue() else { return }
                self.tearDown()
                self.startManager()
            }
        case .failed:
            fail("Не удалось зарегистрировать службу Bluetooth после двух попыток. Повторите поиск.")
        }
    }

    private func startPublicationWatch() {
        stopPublicationWatch()
        guard !background else { return }
        let pulse = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, self.publicationTimer === timer else { timer.invalidate(); return }
            self.checkPublication()
        }
        publicationTimer = pulse
        RunLoop.main.add(pulse, forMode: .common)
    }

    private func stopPublicationWatch() {
        publicationTimer?.invalidate()
        publicationTimer = nil
    }

    private func checkPublication() {
        guard let peripheral = manager, !locked, !background || phase == .advertising,
              peripheral.state == .poweredOn, canContinue() else { return }
        if phase == .adding { checkRegistration(peripheral); return }
        guard phase == .advertising || phase == .ready else { return }
        let live = peripheral.isAdvertising
        let action = publication.step(ProcessInfo.processInfo.systemUptime, advertising: live,
                                      hasLinks: phase == .ready && !peers.isEmpty, background: background)
        switch action {
        case .wait: break
        case .restart:
            // Do not tear down the GATT service or suspend a working queue.
            advertise(peripheral)
            onProgress(.blePublicationRestart)
        case .paused: onProgress(.blePublicationPaused)
        case .resumed: onProgress(.blePublicationResumed)
        case .failed:
            fail("Публикация Bluetooth не восстановилась. Проверьте Bluetooth и повторите поиск.")
            return
        }
        // A missing didStartAdvertising must not strand early subscribers.
        if live { confirmPublication(peripheral) }
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard manager === peripheral, !locked, phase == .advertising,
              peripheral.state == .poweredOn, canContinue() else { return }
        if error != nil {
            publication.recordStartupFailure()
            // There is no periodic watchdog in the background. Handle this
            // callback while the app is awake, without restarting the scanner.
            if background { checkPublication() }
            return
        }
        confirmPublication(peripheral)
    }

    private func confirmPublication(_ peripheral: CBPeripheralManager) {
        guard manager === peripheral, !locked, phase == .advertising else { return }
        phase = .ready
        if publication.step(ProcessInfo.processInfo.systemUptime, advertising: true,
                            hasLinks: !peers.isEmpty, background: background) == .resumed {
            onProgress(.blePublicationResumed)
        }
        onReady()
        // A central that cached this service can subscribe during startup.
        for id in peers.ids {
            guard manager === peripheral else { return }
            open(id)
        }
    }

    private func open(_ id: String) {
        guard phase == .ready, !locked, let peer = peers[id], peer.inbound.beginOpen() else { return }
        onOpen(id)
        deliver(id, peer)
    }

    private func deliver(_ id: String, _ peer: Peer) {
        // onOpen and onFrame may stop, drop or replace this subscription.
        while phase == .ready, peers[id] === peer, let frame = peer.inbound.next() {
            onFrame(id, frame)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard manager === peripheral, !locked, characteristic.uuid == Self.txID, canContinue(),
              phase == .adding || phase == .advertising || phase == .ready else { return }
        if phase == .advertising, peripheral.isAdvertising {
            confirmPublication(peripheral)
            guard manager === peripheral, !locked else { return }
        }
        let item = commitments.take(central.identifier)
        guard commitments.canSubscribe(central.identifier),
              let id = peers.add(central.identifier, Peer(central)), let peer = peers[id] else {
            if let item { peripheral.respond(to: item.request, withResult: .insufficientResources) }
            return
        }
        if let item {
            // A real subscription on this manager is the only success path.
            // Queue the first fragment before open() can deliver a later one.
            let accepted = item.timely(at: ProcessInfo.processInfo.systemUptime) &&
                peer.inbound.enqueue([item.frame])
            peripheral.respond(to: item.request, withResult: accepted ? .success : .insufficientAuthorization)
            guard manager === peripheral, peers[id] === peer else { return }
            guard accepted else { drop(id); return }
        }
        open(id)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard manager === peripheral, characteristic.uuid == Self.txID else { return }
        if let item = commitments.take(central.identifier) {
            peripheral.respond(to: item.request, withResult: .insufficientAuthorization)
        }
        if let id = peers.id(for: central.identifier) { closed(id) }
        commitments.unsubscribed(central.identifier)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard manager === peripheral, canContinue() else { return }
        peripheral.respond(to: request, withResult: .readNotPermitted)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard manager === peripheral, let first = requests.first else { return }
        // A subscribed central may write before didStartAdvertising.
        guard canContinue(), phase == .adding || phase == .advertising || phase == .ready else {
            peripheral.respond(to: first, withResult: .insufficientAuthorization)
            return
        }
        let central = first.central.identifier
        guard let id = peers.id(for: central), let peer = peers[id] else {
            // With-response writes are serialized. Never defer a batch, arbitrary
            // payload or later fragment, and never deliver one on a timer.
            guard !locked, requests.count == 1, first.characteristic.uuid == Self.rxID,
                  first.offset == 0, let frame = first.value,
                  let token = commitments.hold(first, from: central, frame: frame,
                                               at: ProcessInfo.processInfo.systemUptime) else {
                peripheral.respond(to: first, withResult: .insufficientAuthorization)
                return
            }
            onProgress(.bleEarlyWrite)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self, weak peripheral] in
                guard let self, let peripheral, self.manager === peripheral,
                      let item = self.commitments.take(central, token: token) else { return }
                peripheral.respond(to: item.request, withResult: .insufficientAuthorization)
            }
            return
        }
        guard peer.inbound.canAccept(requests.count) else {
            peripheral.respond(to: first, withResult: .insufficientResources)
            if peers[id] === peer { closed(id) }
            return
        }
        // One ATT response for the batch, addressed to the first request. No partial writes.
        var frames: [Data] = []
        var result: CBATTError.Code = .success
        for request in requests {
            guard request.central.identifier == peer.central.identifier,
                  request.characteristic.uuid == Self.rxID else { result = .writeNotPermitted; break }
            guard request.offset == 0 else { result = .invalidOffset; break }
            guard let data = request.value, (1...Self.frameLimit).contains(data.count) else {
                result = .invalidAttributeValueLength
                break
            }
            frames.append(data)
        }
        if result == .success && !peer.inbound.enqueue(frames) { result = .insufficientResources }
        peripheral.respond(to: first, withResult: result)
        guard manager === peripheral, peers[id] === peer else { return }
        guard result == .success else { closed(id); return }
        if peer.inbound.beginDelivery() { deliver(id, peer) }
    }
}
