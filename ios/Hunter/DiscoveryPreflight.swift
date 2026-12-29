import Foundation
import CoreBluetooth
import Network

/// Short-lived permission prompts before Nearby opens the real search.
/// The caller owns one instance and invokes it only on the main queue.
final class DiscoveryPreflight: NSObject, CBCentralManagerDelegate {
    private var preparation = DiscoveryPreparation()
    private var active = true
    private var completion: ((String) -> Void)?
    private var serviceType = ""
    private var central: CBCentralManager?
    private var browser: NWBrowser?
    private var timer: Timer?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func start(serviceType: String, completion: @escaping (String) -> Void) {
        cancel()
        preparation = DiscoveryPreparation()
        self.serviceType = serviceType
        self.completion = completion
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self, self.timer === timer else { timer.invalidate(); return }
            self.performAction(self.preparation.tick(at: self.now))
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        performAction(preparation.begin(active: active, at: now))
    }

    func setActive(_ active: Bool) {
        self.active = active
        guard completion != nil else { return }
        performAction(preparation.setActive(active, at: now))
    }

    func cancel() {
        preparation.cancel()
        completion = nil
        timer?.invalidate()
        timer = nil
        central?.delegate = nil
        central = nil
        browser?.stateUpdateHandler = nil
        browser?.cancel()
        browser = nil
    }

    deinit { cancel() }

    private func performAction(_ action: DiscoveryPreparation.Action?) {
        guard let action, let completion else { return }
        switch action {
        case .checkBluetooth:
            // Prompt only. No BLE scanning or advertising by this manager.
            central = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
        case .browse:
            central?.delegate = nil
            central = nil
            let probe = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: NWParameters.tcp)
            browser = probe
            probe.stateUpdateHandler = { [weak self, weak probe] state in
                guard let self, let probe, self.browser === probe else { return }
                let result: DiscoveryPreparation.Bonjour
                switch state {
                case .setup: return
                case .ready: result = .ready
                case .waiting(.dns(let code)) where code == -65570:
                    result = .policy
                case .failed(.dns(let code)) where code == -65570:
                    result = .policy
                case .waiting: result = .waiting
                case .failed, .cancelled: result = .failed
                @unknown default: result = .waiting
                }
                self.performAction(self.preparation.network(result, at: self.now))
            }
            // No endpoint names or addresses are read, saved or forwarded.
            probe.start(queue: .main)
        case .complete(let summary):
            cancel()
            completion(summary)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        let status: DiscoveryPreparation.Bluetooth
        switch central.state {
        case .poweredOn: status = .poweredOn
        case .poweredOff: status = .poweredOff
        case .unauthorized: status = .denied
        case .unsupported: status = .unsupported
        case .unknown, .resetting: status = .pending
        @unknown default: status = .pending
        }
        performAction(preparation.radio(status, at: now))
    }
}
