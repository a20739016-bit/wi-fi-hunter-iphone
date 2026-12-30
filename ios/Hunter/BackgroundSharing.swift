import UIKit
import CoreLocation
import Combine

/// Only an explicit, confirmed action in the foreground may create a grant.
/// The phone's existing unlocked session can continue with the screen locked.
/// Never restore a grant from disk or try to launch in response to a peer.
@MainActor final class BackgroundSharing: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = BackgroundSharing()
    @Published private(set) var sharing = [String:Int64]()
    @Published private(set) var gpsStatus = "Ваша геопозиция не передаётся"

    private var archive: ChatArchive?
    private var recipients = [String:BookContact]()
    private var leases = [String:LiveLease]()
    private var due = [String:Int64]()
    private var sends = [String:Task<Void,Never>]()
    private var pendingErrors = Set<String>()
    private var manager: CLLocationManager?
    private var timer: Task<Void,Never>?
    private let watch = LiveWatch()
    private var fix: MapFix?
    private var updating = false
    private var milliseconds: Int64 { Int64(Date().timeIntervalSince1970*1000) }
    private var uptime: Int64 { Int64(ProcessInfo.processInfo.systemUptime*1000) }

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(revoked(_:)), name: .hunterCancelLocation, object:nil)
        center.addObserver(self, selector: #selector(resumed), name: UIApplication.didBecomeActiveNotification, object:nil)
        center.addObserver(self, selector: #selector(backgrounded), name: UIApplication.didEnterBackgroundNotification, object:nil)
        center.addObserver(self, selector: #selector(terminate), name: UIApplication.willTerminateNotification, object:nil)
    }
    @objc private func revoked(_ note: Notification) {
        if let peer = note.object as? String { stopSharing(peer) }
    }
    @objc private func terminate() { stopAllSharing() }
    @objc private func backgrounded() {
        // Never initiate tracking from a permission dialog that was abandoned.
        if !updating { stopAllSharing() }
    }
    @objc private func resumed() {
        guard let archive, let manager else { return }
        if UIApplication.shared.isProtectedDataAvailable {
            for peer in Array(recipients.keys) {
                guard let c = try? archive.book.find(peer), c.selfId == recipients[peer]?.selfId,
                      c.secret == recipients[peer]?.secret else { stopSharing(peer); continue }
            }
        }
        check(manager)
    }

    func share(_ peer: String, storage: ChatArchive) {
        guard UIApplication.shared.applicationState == .active, leases[peer] == nil else { return }
        guard leases.count < 3 else { gpsStatus = "Одновременно можно выбрать до 3 получателей"; return }
        guard archive == nil || archive === storage, var c = try? storage.book.find(peer),
              !storage.blocked(peer) else { gpsStatus = "Контакт недоступен"; return }
        // The archive uses complete file protection. Hold only the selected peer's
        // routing data and pair key in memory. Never reopen the archive while locked.
        c.events.removeAll()
        c.name = ""
        let route = BookContact(peer:c.peer,selfId:c.selfId,name:"",topic:"",at:c.at,
                                secret:c.secret,events:[],since:c.since)
        archive = storage
        let lease = LiveLease(start:milliseconds, uptime:uptime, continuous:true)
        leases[peer] = lease
        recipients[peer] = route
        sharing[peer] = lease.start/1000
        if let manager {
            if updating { updateWatch() } else { check(manager) }
            return
        }
        let m = CLLocationManager()
        manager = m
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        m.distanceFilter = kCLDistanceFilterNone
        m.pausesLocationUpdatesAutomatically = false
        m.showsBackgroundLocationIndicator = true
        if m.authorizationStatus == .notDetermined {
            gpsStatus = "Ожидаем разрешение на геопозицию"
            m.requestWhenInUseAuthorization()
        } else { check(m) }
    }

    private func check(_ m: CLLocationManager) {
        guard m === manager, !sharing.isEmpty else { return }
        switch m.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            if updating { return }
            // When-in-use authorization permits a visible, already running session
            // to continue. Only start the location manager from the foreground.
            guard UIApplication.shared.applicationState == .active else { return }
            updating = true
            m.allowsBackgroundLocationUpdates = true
            m.startUpdatingLocation()
            updateWatch()
            timer = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                    guard let self, self.updating else { return }
                    self.tick()
                }
            }
        case .notDetermined:
            if updating { stopAllSharing() }
            gpsStatus = "Ожидаем разрешение на геопозицию"
        default:
            stopAllSharing()
            gpsStatus = "Нет доступа к геопозиции. Проверьте настройки iPhone"
        }
    }

    private func updateWatch() {
        watch.update(Array(recipients.values))
        if !recipients.isEmpty { gpsStatus = "Показ включён. Ждём открытия карты у контакта" }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { check(manager) }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, updating, let l = locations.last,
              CLLocationCoordinate2DIsValid(l.coordinate), abs(l.timestamp.timeIntervalSinceNow) < 30 else { return }
        let sample = MapFix(latitude:l.coordinate.latitude, longitude:l.coordinate.longitude,
                            accuracy:l.horizontalAccuracy, measured:Int64(l.timestamp.timeIntervalSince1970*1000))
        guard sample.usable(milliseconds), sample.measured >= (fix?.measured ?? 0) else { return }
        fix = sample
        // CLLocation callbacks, not a foreground-only timer, also drive delivery.
        tick()
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager else { return }
        fix = nil
        if let locationError = error as? CLError, locationError.code == .denied { stopAllSharing() }
        gpsStatus = "Геопозиция недоступна. Проверьте разрешение и сигнал"
    }

    private func tick() {
        guard updating, let manager else { return }
        check(manager)
        guard updating else { return }
        let ms = milliseconds, up = uptime
        for peer in Array(leases.keys) where leases[peer]?.active(ms,up) != true { stopSharing(peer) }
        guard !leases.isEmpty else { return }
        let targets = leases.keys.filter { watch.wanted($0) }
        guard !targets.isEmpty else {
            gpsStatus = "Показ включён. Ждём открытия карты у контакта"
            return
        }
        guard let sample = fix, sample.usable(ms) else {
            gpsStatus = "Показ включён. Ждём свежую геопозицию"
            return
        }
        for peer in targets {
            guard sends[peer] == nil, up >= (due[peer] ?? 0), let lease = leases[peer],
                  let c = recipients[peer], let event = LivePosition.location(sample,ms,lease,up) else { continue }
            due[peer] = up+25_000
            sends[peer] = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self else { return }
                defer { if self.leases[peer]?.start == lease.start { self.sends[peer] = nil } }
                guard self.updating, self.leases[peer]?.start == lease.start, self.watch.wanted(peer),
                      sample.usable(self.milliseconds), lease.active(self.milliseconds,self.uptime) else { return }
                do {
                    try await LiveRelay.publish(contact:c,event:event)
                    guard !Task.isCancelled, self.leases[peer]?.start == lease.start else { return }
                    self.pendingErrors.remove(peer)
                    if self.pendingErrors.isEmpty {
                        self.gpsStatus = "Передано сервису · точность ±\(Int(ceil(sample.accuracy))) м"
                    }
                } catch {
                    guard !Task.isCancelled, self.leases[peer]?.start == lease.start else { return }
                    self.pendingErrors.insert(peer)
                    let limited = error is BookRelay.RateLimited
                    self.due[peer] = self.uptime + (limited ? 300_000 : 45_000)
                    self.gpsStatus = limited ? "Лимит ntfy.sh. Повтор через 5 минут" :
                        "Передача не подтверждена. Проверьте интернет"
                }
            }
        }
    }

    func stopSharing(_ peer: String) {
        guard leases.removeValue(forKey:peer) != nil else { return }
        sharing[peer] = nil
        sends.removeValue(forKey:peer)?.cancel()
        pendingErrors.remove(peer)
        due[peer] = nil
        if let c = recipients.removeValue(forKey:peer) {
            let stop = LivePosition.stop(milliseconds)
            Task { try? await LiveRelay.publish(contact:c,event:stop) }
        }
        if leases.isEmpty {
            watch.update([])
            timer?.cancel()
            timer = nil
            updating = false
            manager?.stopUpdatingLocation()
            manager?.allowsBackgroundLocationUpdates = false
            manager?.delegate = nil
            manager = nil
            fix = nil
            archive = nil
            gpsStatus = "Ваша геопозиция не передаётся"
        } else if updating { updateWatch() }
    }
    func stopAllSharing() { for peer in Array(leases.keys) { stopSharing(peer) } }
}
