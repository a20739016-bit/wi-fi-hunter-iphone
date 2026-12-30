import Foundation
import CoreBluetooth

/// Event-driven GATT client. All entry points and callbacks run on the main queue.
/// A subscription only opens a transport. The caller handles cards and consent.
final class StreetCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onProgress: (DiscoveryDiagnostics.Event) -> Void = { _ in }
    var canContinue: () -> Bool = { true }
    private var background = false
    private var scanRequested = false
    private var health = StreetScanHealth(start: 0)
    var onReady: () -> Void = {}
    var onIdleAfterDisconnect: () -> Void = {}
    var onFailure: (String) -> Void = { _ in }
    var onOpen: (String) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }
    var onFrame: (String, Data) -> Void = { _, _ in }
    var onSignal: (String, Int) -> Void = { _, _ in }

    private static let serviceID = CBUUID(string: "8D683553-5B05-4B70-841F-8D3A7C448C01")
    private static let rxID = CBUUID(string: "8D683553-5B05-4B70-841F-8D3A7C448C02")
    private static let txID = CBUUID(string: "8D683553-5B05-4B70-841F-8D3A7C448C03")
    private static let selectionID = CBUUID(string: "8D683553-5B05-4B70-841F-8D3A7C448C04")
    private static let frameLimit = 20
    private static let queueLimit = 2048
    private static let linkLimit = 4
    // The per-session UUID is a scan filter only. Discover the stable GATT
    // service and characteristics after connecting, including on Android.
    private let recoveryService: CBUUID?
    init(recoveryService: UUID? = nil) {
        self.recoveryService = recoveryService.map { CBUUID(string: $0.uuidString) }
        super.init()
    }

    private final class Candidate {
        var peripheral: CBPeripheral
        var window: StreetAttemptWindow
        var seen: TimeInterval { window.seen }
        var strength = 127
        var failures = 0
        var gate = StreetCandidateGate()
        var blocked: Bool { gate.blocked }
        init(_ peripheral: CBPeripheral, first: TimeInterval, publicSearch: Bool) {
            self.peripheral = peripheral
            // A Xiaomi may arrive well after local publication has started.
            // Give the outgoing path a short head start even in that case.
            window = publicSearch ? StreetAttemptWindow(first: first, jitter: Double.random(in: 0...0.25))
                                  : StreetAttemptWindow(first: first)
        }
    }

    private enum Phase { case connecting, services, characteristics, subscribing, open }

    private final class Link {
        // Never expose the Core Bluetooth identifier to the application or the peer.
        let id = UUID().uuidString
        let candidate: Candidate
        var peripheral: CBPeripheral { candidate.peripheral }
        var phase = Phase.connecting
        var deadline: TimeInterval
        var opened = 0.0
        var service = StreetServicePath<CBService>()
        var rx: CBCharacteristic?
        var tx: CBCharacteristic?
        var selection = false
        var writing = false
        var outbound: ArraySlice<Data> = []
        let writes = StreetWriteProgress()
        var inbound = StreetInboundFrames()
        var lastSignal = -Double.infinity
        var nextRead = 0.0
        var readPendingUntil = 0.0

        init(_ candidate: Candidate, now: TimeInterval) {
            self.candidate = candidate
            deadline = now + 15
        }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var manager: CBCentralManager?
    private var probe: CBCentralManager?
    private var probeWindow = StreetForegroundProbe()
    private var timer: Timer?
    private var generation = 0
    private var ready = false
    private var locked = false
    private var nextConnect = 0.0
    private var candidates: [UUID: Candidate] = [:]
    private var links: [String: Link] = [:]

    private func link(for peripheral: CBPeripheral) -> Link? {
        links.values.first { $0.peripheral === peripheral }
    }

    func setBackground(_ value: Bool) {
        guard background != value else { return }
        background = value
        stopProbe()
        probeWindow.arm(at: now)
        guard let central = manager, central.state == .poweredOn, scanRequested, canContinue() else { return }
        if value {
            timer?.invalidate()
            timer = nil
            // Locking the phone between discovery and the first jittered
            // attempt must not lose the event already delivered by iOS.
            for candidate in Array(candidates.values) {
                guard manager === central, !locked, links.count < Self.linkLimit else { break }
                connect(candidate, central, time: now)
            }
        } else {
            let time = now
            // Let already queued write / connection callbacks run before
            // counting a long suspended interval as a transport failure.
            for link in links.values where link.deadline.isFinite {
                link.deadline = max(link.deadline, time + 2)
            }
            if !locked {
                health.returnedToForeground(at: time)
                if !central.isScanning { scan(central) }
            }
            startPulse()
        }
    }

    private func startPulse() {
        guard !background, timer == nil, manager != nil else { return }
        let pulse = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self, self.timer === timer else { timer.invalidate(); return }
            self.tick()
        }
        timer = pulse
        RunLoop.main.add(pulse, forMode: .common)
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard manager == nil else { return }
        generation += 1
        manager = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        tearDown()
    }

    deinit { tearDown() }

    private func tearDown() {
        generation += 1
        stopProbe()
        timer?.invalidate()
        timer = nil
        manager?.delegate = nil
        if let manager, manager.state == .poweredOn, manager.isScanning { manager.stopScan() }
        for link in Array(links.values) { close(link, notify: false) }
        manager = nil
        candidates.removeAll()
        locked = false
        scanRequested = false
        ready = false
        nextConnect = 0
    }

    private func fail(_ message: String) {
        let opened = links.values.filter { $0.phase == .open }.map { $0.id }
        tearDown()
        // A callback may synchronously stop or start another search.
        let stopped = generation
        for id in opened {
            guard generation == stopped else { return }
            onClose(id)
        }
        if generation == stopped { onFailure(message) }
    }

    func keepOnly(_ id: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let keep = links[id], keep.phase == .open else { return }
        locked = true
        stopProbe()
        if let manager, manager.state == .poweredOn { manager.stopScan() }
        for link in Array(links.values) where link !== keep { close(link, notify: false) }
        candidates.removeAll()
        // Keep polling the live connection for RSSI and write deadlines.
    }

    func retireRoute(_ id: String, retry: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard manager != nil, !locked else { return }
        for candidate in candidates.values {
            guard candidate.gate.retire(id, retry: retry) else { continue }
            candidate.failures = 0
            candidate.window.deferUntil(now, delay: Double.random(in: 1...2))
            if links.isEmpty { health.lostLastLink(at: now) }
        }
    }

    func drop(_ id: String, duplicateOf: String? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let link = links[id] else { return }
        link.candidate.gate.dismiss(duplicateOf: duplicateOf)
        close(link, notify: false)
    }

    /// Retry a failed card exchange after backoff and a fresh advertisement.
    func retry(_ id: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let link = links[id] else { return }
        close(link, notify: false, retry: true)
    }

    func supportsSelection(_ id: String) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        return links[id]?.selection == true
    }

    // Only explicit transport failures qualify for reusing a coalesced
    // discovery. Never retry a rejection, a missing service or bad properties.
    private func transientOpeningError(_ error: Error?) -> Bool {
        if let transport = error as? CBError {
            return [CBError.Code.notConnected, .connectionTimeout, .peripheralDisconnected,
                    .connectionFailed, .outOfSpace].contains(transport.code)
        }
        if let attribute = error as? CBATTError {
            return attribute.code == .insufficientResources || attribute.code == .unlikelyError
        }
        return false
    }

    private func close(_ link: Link, notify: Bool = true, retry: Bool = false, openingFailure: Bool = false) {
        guard links[link.id] === link else { return }
        links[link.id] = nil
        let peripheral = link.peripheral
        let awaitingDisconnect = peripheral.state != .disconnected
        peripheral.delegate = nil
        if let manager, manager.state == .poweredOn,
           peripheral.state == .connecting || peripheral.state == .connected {
            manager.cancelPeripheralConnection(peripheral)
        }
        link.inbound.close()
        link.outbound = []
        guard notify || retry else { return }
        let candidate = link.candidate
        let time = now
        if link.phase == .open && time - link.opened >= 30 { candidate.failures = 0 }
        // Avoid repeated simultaneous retries when two phones start at the same time.
        let retryOpening = openingFailure && !locked && link.phase != .open
        candidate.window.deferUntil(time, delay: min(60, Double(2 << candidate.failures) + Double.random(in: 0...1)),
                                    earlyBackgroundFailure: retryOpening, waitingForDisconnect: awaitingDisconnect)
        candidate.failures = min(5, candidate.failures + 1)
        if links.isEmpty && !locked { health.lostLastLink(at: time) }
        if notify && link.phase == .open { onClose(link.id) }
        // A genuine failure or retry, never explicit stop/drop/keepOnly.
        // onClose may already have retired the entire public search.
        if links.isEmpty, manager != nil, !locked, recoveryService == nil {
            onIdleAfterDisconnect()
        }
        // Ask Core Bluetooth to apply the remaining delay. A Swift timer
        // might not fire at all until unlock, and a second signal is optional.
        if background, retryOpening, !awaitingDisconnect, let manager { connect(candidate, manager, time: time) }
    }

    private func scan(_ manager: CBCentralManager) {
        // iOS ignores the duplicate option in the background. Keep the UUID
        // filter at all times so that iOS overflow advertisements are visible.
        scanRequested = true
        manager.scanForPeripherals(withServices: [recoveryService ?? Self.serviceID],
                                  options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    // Keep the main manager's hardware filter intact. A separate observer
    // isolates late unfiltered callbacks from ordinary and private discovery.
    private func maintainProbe(at time: TimeInterval) {
        guard probeWindow.observe(time, foreground: !background,
                                  publicSearch: recoveryService == nil && scanRequested && !locked,
                                  idle: links.isEmpty) else { stopProbe(); return }
        if probe == nil {
            probe = CBCentralManager(delegate: self, queue: .main,
                                     options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    private func stopProbe() {
        guard let observer = probe else { return }
        probe = nil
        observer.delegate = nil
        if observer.state == .poweredOn, observer.isScanning { observer.stopScan() }
    }
    private func confirmScan() {
        guard !ready else { return }
        ready = true
        onReady()
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central === probe {
            guard central.state == .poweredOn, !central.isScanning, !background, !locked,
                  recoveryService == nil, manager?.state == .poweredOn, canContinue() else { return }
            central.scanForPeripherals(withServices: nil,
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            onProgress(.bleProbe)
            return
        }
        guard manager === central, canContinue() else { return }
        switch central.state {
        case .poweredOn:
            guard !scanRequested, !locked else { return }
            health = StreetScanHealth(start: now)
            probeWindow.arm(at: now, startingSearch: recoveryService == nil && !background)
            scan(central)
            startPulse()
            if central.isScanning { confirmScan() }
        case .unknown:
            if ready { fail("Связь Bluetooth прервана. Запустите поиск заново.") }
        case .poweredOff:
            fail("Bluetooth выключен. Включите его в настройках iPhone и повторите поиск.")
        case .unauthorized:
            fail("Разрешите доступ к Bluetooth в «Настройки» → «Конфиденциальность и безопасность» → Bluetooth.")
        case .unsupported:
            fail("На этом устройстве поиск по Bluetooth LE недоступен.")
        case .resetting:
            // A replacement manager can still observe the previous reset.
            // Wait for poweredOn within the owner's bounded recovery window.
            if recoveryService != nil, !scanRequested { return }
            fail("Bluetooth перезапускается. Повторите поиск через несколько секунд.")
        @unknown default:
            fail("Проверьте доступность Bluetooth в настройках iPhone.")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard scanRequested, !locked,
              (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue != false
        else { return }
        if central === probe {
            // Validate service data before accessing an identifier, retaining
            // a peripheral, updating diagnostics, or initiating a connection.
            guard !background, recoveryService == nil, links.isEmpty,
                  StreetForegroundProbe.matches(Self.serviceID,
                      advertised: advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID],
                      overflow: advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID],
                      serviceData: advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]),
                  let primary = manager, primary.state == .poweredOn, canContinue(),
                  let target = primary.retrievePeripherals(withIdentifiers: [peripheral.identifier]).first,
                  target.identifier == peripheral.identifier else { return }
            record(primary, target, RSSI.intValue)
            return
        }
        guard central === manager, canContinue() else { return }
        record(central, peripheral, RSSI.intValue)
    }

    private func record(_ central: CBCentralManager, _ peripheral: CBPeripheral, _ strength: Int) {
        confirmScan()
        guard manager === central, !locked else { return }
        if health.signal(scanning: central.isScanning) { onProgress(.signal) }
        let time = now
        let candidate: Candidate
        if let existing = candidates[peripheral.identifier] {
            guard !existing.blocked else { return }
            // A new Core Bluetooth object can represent a rediscovered phone.
            // Never replace the delegate target while a link is in flight.
            if existing.peripheral !== peripheral {
                guard link(for: existing.peripheral) == nil else { return }
                existing.window.replacedPeripheral()
                existing.peripheral = peripheral
            }
            candidate = existing
        } else {
            if candidates.count >= 64 {
                let idle = candidates.values.filter {
                    !$0.blocked && time >= $0.window.retryAt && link(for: $0.peripheral) == nil
                }
                guard let oldest = idle.min(by: { $0.seen < $1.seen }) else { return }
                candidates[oldest.peripheral.identifier] = nil
            }
            candidate = Candidate(peripheral, first: time, publicSearch: recoveryService == nil)
            candidates[peripheral.identifier] = candidate
        }
        candidate.window.observe(time)
        candidate.strength = strength
        if background {
            onProgress(.bleBackgroundDiscovery)
            connect(candidate, central, time: time)
        } else if let link = link(for: candidate.peripheral), link.phase == .open {
            signal(link, candidate.strength)
        }
    }

    private func tick() {
        guard !background, let central = manager, central.state == .poweredOn, canContinue() else { return }
        let time = now
        if !locked {
            if central.isScanning { confirmScan() }
            guard manager === central, !locked else { return }
            maintainProbe(at: time)
            switch health.step(time, scanning: central.isScanning, hasLinks: !links.isEmpty) {
            case .wait: break
            case .restart:
                if central.isScanning { central.stopScan() }
                scan(central)
                onProgress(.bleRestart)
            case .paused: onProgress(.blePaused)
            case .resumed: onProgress(.bleResumed)
            case .failed:
                fail("Сканирование Bluetooth остановилось. Проверьте Bluetooth и начните поиск заново.")
                return
            }
        }
        for link in Array(links.values) {
            guard manager === central else { return }
            guard links[link.id] === link else { continue }
            if time >= link.deadline {
                if link.phase == .subscribing { onProgress(.bleSubscriptionFailed) }
                close(link)
            } else if link.phase == .open, link.peripheral.state == .connected,
                      time >= link.nextRead, time >= link.readPendingUntil, time - link.lastSignal >= 0.45 {
                // RSSI is optional and has a timeout independent of acknowledged writes.
                link.nextRead = time + 0.5
                link.readPendingUntil = time + 1.5
                link.peripheral.readRSSI()
            }
        }
        guard manager === central, !locked, links.count < Self.linkLimit, time >= nextConnect else { return }
        let available = candidates.values.filter {
            !$0.blocked && $0.window.ready(time) &&
            $0.peripheral.state == .disconnected && link(for: $0.peripheral) == nil
        }
        guard let candidate = available.min(by: { $0.window.lastAttempt < $1.window.lastAttempt }) else { return }
        connect(candidate, central, time: time)
    }

    private func connect(_ candidate: Candidate, _ central: CBCentralManager, time: TimeInterval) {
        guard manager === central, !locked, central.state == .poweredOn,
              !candidate.blocked, let delay = candidate.window.connectionDelay(time, background: background),
              links.count < Self.linkLimit, candidate.peripheral.state == .disconnected,
              link(for: candidate.peripheral) == nil, canContinue() else { return }
        candidate.window.attempted(time)
        let pending = Link(candidate, now: time + delay)
        stopProbe()
        probeWindow.arm(at: time)
        links[pending.id] = pending
        nextConnect = time + 1
        pending.peripheral.delegate = self
        onProgress(.bleAttempt)
        let options: [String: Any]? = delay > 0 ? [CBConnectPeripheralOptionStartDelayKey: NSNumber(value: delay)] : nil
        central.connect(pending.peripheral, options: options)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard manager === central, let link = link(for: peripheral), link.phase == .connecting, canContinue() else { return }
        onProgress(.bleConnected)
        link.phase = .services
        link.deadline = now + 12
        peripheral.discoverServices([Self.serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard manager === central, let link = link(for: peripheral), link.phase == .connecting else { return }
        close(link, openingFailure: error == nil || transientOpeningError(error))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard manager === central, peripheral.state == .disconnected else { return }
        if let link = link(for: peripheral) {
            close(link, openingFailure: error == nil || transientOpeningError(error))
            return
        }
        // A failed GATT operation cancelled its link. The OS may deliver no
        // further discovery and no timer while locked. Consume this event once.
        let time = now
        guard let candidate = candidates[peripheral.identifier], candidate.peripheral === peripheral,
              candidate.window.disconnected(time), background, scanRequested else { return }
        connect(candidate, central, time: time)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let link = link(for: peripheral), link.phase == .services, canContinue() else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.serviceID })
        else { close(link, openingFailure: transientOpeningError(error)); return }
        link.service.current = service
        link.phase = .characteristics
        link.deadline = now + 10
        peripheral.discoverCharacteristics([Self.rxID, Self.txID, Self.selectionID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard let link = link(for: peripheral), link.phase == .characteristics,
              service === link.service.current, canContinue() else { return }
        if (error as? CBATTError)?.code == .invalidHandle {
            invalidate(link, services: [service])
            return
        }
        guard error == nil, let characteristics = service.characteristics,
              let rx = characteristics.first(where: { $0.uuid == Self.rxID }), rx.properties.contains(.write),
              let tx = characteristics.first(where: { $0.uuid == Self.txID }), tx.properties.contains(.notify),
              peripheral.maximumWriteValueLength(for: .withResponse) >= Self.frameLimit
        else { close(link, openingFailure: transientOpeningError(error)); return }
        link.rx = rx
        link.tx = tx
        // Optional capability marker. No value is read; 0.23 peers only have RX and TX.
        link.selection = characteristics.contains { $0.uuid == Self.selectionID }
        onProgress(.bleService)
        link.phase = .subscribing
        link.deadline = now + 10
        peripheral.setNotifyValue(true, for: tx)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let link = link(for: peripheral), characteristic === link.tx, canContinue() else { return }
        guard error == nil, characteristic.isNotifying else {
            if link.phase == .subscribing { onProgress(.bleSubscriptionFailed) }
            if (error as? CBATTError)?.code == .invalidHandle, let service = link.service.current {
                invalidate(link, services: [service])
                return
            }
            close(link, openingFailure: transientOpeningError(error))
            return
        }
        guard link.phase == .subscribing, link.inbound.beginOpen() else { return }
        link.phase = .open
        link.deadline = .infinity
        link.opened = now
        onOpen(link.id)
        deliver(link)
        if links[link.id] === link, now - link.candidate.seen <= 3 {
            signal(link, link.candidate.strength)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard let link = link(for: peripheral), canContinue() else { return }
        invalidate(link, services: invalidatedServices)
    }

    private func invalidate(_ link: Link, services: [CBService]) {
        switch link.service.invalidate(services, opened: link.phase == .open) {
        case .ignore: return
        case .close: close(link)
        case .rediscover:
            // The GATT server may have restarted while we were subscribing.
            // Reuse the live connection instead of requiring a second scan
            // event that iOS can coalesce while the screen is locked.
            guard link.peripheral.state == .connected else { close(link); return }
            link.rx = nil
            link.tx = nil
            link.selection = false
            link.inbound = StreetInboundFrames()
            link.phase = .services
            link.deadline = now + 12
            onProgress(.bleServiceRediscovery)
            link.peripheral.discoverServices([Self.serviceID])
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let link = link(for: peripheral), characteristic === link.tx, canContinue() else { return }
        guard error == nil, let frame = characteristic.value, (1...Self.frameLimit).contains(frame.count),
              link.phase == .subscribing || link.phase == .open, link.inbound.enqueue([frame])
        else { close(link); return }
        if link.inbound.beginDelivery() { deliver(link) }
    }

    private func deliver(_ link: Link) {
        // Keep notifications received before CCCD acknowledgement ahead of
        // any delivered during onOpen or while processing an earlier frame.
        while links[link.id] === link, let frame = link.inbound.next() {
            onFrame(link.id, frame)
        }
    }

    func writeProgress(_ id: String) -> StreetWriteProgress? { links[id]?.writes }

    /// True means enqueued. The in-flight frame occupies its slot until the ATT response.
    func send(_ id: String, _ frame: Data) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard manager?.state == .poweredOn, let link = links[id], link.phase == .open,
              link.peripheral.state == .connected, link.rx != nil,
              (1...Self.frameLimit).contains(frame.count), link.outbound.count < Self.queueLimit
        else { return false }
        link.outbound.append(frame)
        link.writes.enqueue()
        pump(link)
        return true
    }

    private func pump(_ link: Link) {
        guard !link.writing, let rx = link.rx, let frame = link.outbound.first else { return }
        link.writing = true
        link.deadline = now + 8
        link.peripheral.writeValue(frame, for: rx, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let link = link(for: peripheral), characteristic === link.rx, link.writing, canContinue() else { return }
        guard error == nil else { close(link); return }
        link.writing = false
        link.deadline = .infinity
        link.outbound.removeFirst()
        link.writes.advance()
        if link.outbound.isEmpty { link.outbound = [] }
        else if link.outbound.startIndex >= 256 { link.outbound = ArraySlice(Array(link.outbound)) }
        pump(link)
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard let link = link(for: peripheral), link.phase == .open else { return }
        link.readPendingUntil = 0
        if error == nil { signal(link, RSSI.intValue) }
    }

    private func signal(_ link: Link, _ db: Int) {
        guard !background, (-127 ... -1).contains(db), now - link.lastSignal >= 0.45 else { return }
        link.lastSignal = now
        onSignal(link.id, db)
    }
}
