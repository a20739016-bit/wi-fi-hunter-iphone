import UIKit
import CoreLocation
import Combine

/// A one-screen grant. Receiving positions never starts CLLocationManager.
@MainActor final class LiveMapSession: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var listening = Set<String>()
    @Published private(set) var sharing = [String:Int64]()
    @Published private(set) var spots = [String:LiveSpot]()
    @Published private(set) var now = bookNow()
    @Published private(set) var status = "Выберите, чьи отметки получать"
    @Published private(set) var gpsStatus = "Ваша геопозиция не передаётся"

    private let storage: ChatArchive
    private var running = true
    private var timer: Task<Void,Never>?
    private var subscription: Task<Void,Never>?
    private var generation = UUID()
    private var tracks = [String:LiveTrack]()
    private var leases = [String:LiveLease]()
    private var recipients = [String:BookContact]()
    private var due = [String:Int64]()
    private var sends = [String:Task<Void,Never>]()
    private var pendingErrors = Set<String>()
    private var manager: CLLocationManager?
    private var fix: MapFix?
    private var updating = false
    private var milliseconds: Int64 { Int64(Date().timeIntervalSince1970*1000) }
    private var uptime: Int64 { Int64(ProcessInfo.processInfo.systemUptime*1000) }
    private var active: Bool { running && UIApplication.shared.applicationState == .active }

    init(storage: ChatArchive) {
        self.storage = storage
        super.init()
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, self.running else { return }
                self.tick()
            }
        }
    }

    private func read(_ peer: String) -> BookContact? {
        guard var c = try? storage.book.find(peer), !storage.blocked(peer) else { return nil }
        c.events.removeAll()
        return c
    }
    private func exists(_ peer: String) -> Bool {
        !storage.blocked(peer) && FileManager.default.fileExists(
            atPath: storage.directory.appendingPathComponent(peer + ".book").path)
    }
    func listen(_ peer: String, enabled: Bool) {
        guard running, enabled != listening.contains(peer) else { return }
        if enabled {
            guard active, read(peer) != nil else { status = "Контакт недоступен"; return }
            guard listening.count < 10 else { status = "Можно получать до 10 контактов"; return }
            listening.insert(peer)
            tracks[peer] = LiveTrack()
        } else {
            listening.remove(peer)
            tracks[peer] = nil
            spots[peer] = nil
        }
        subscribe()
    }
    private func subscribe() {
        subscription?.cancel()
        generation = UUID()
        let token = generation
        let people = listening.compactMap { read($0) }
        guard !people.isEmpty else { status = "Выберите, чьи отметки получать"; return }
        status = "Подключаемся…"
        subscription = Task { @MainActor [weak self] in
            var delay: UInt64 = 2
            while !Task.isCancelled {
                guard self?.generation == token, self?.running == true else { return }
                do {
                    try await LiveRelay.stream(contacts: people, ready: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == token, self.running else { return }
                            self.status = "На связи. Ждём обновлений от выбранных контактов"
                        }
                    }, receive: { [weak self] peer,event in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == token, self.active,
                                  self.listening.contains(peer), self.exists(peer),
                                  let match = people.first(where: { $0.peer == peer }),
                                  self.read(peer)?.secret == match.secret else { return }
                            let t = self.milliseconds, up = self.uptime
                            if self.tracks[peer]?.accept(event,t,up) == true {
                                let point = self.tracks[peer]?.spot(t,up)
                                self.spots[peer] = point
                            }
                        }
                    })
                } catch { if Task.isCancelled { return } }
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.status = "Связь прервалась. Повторяем подключение…"
                do { try await Task.sleep(nanoseconds:delay*1_000_000_000) } catch { return }
                delay = min(30,delay*2)
            }
        }
    }

    func share(_ peer: String) {
        guard active, leases[peer] == nil else { return }
        guard leases.count < 3 else { gpsStatus = "Одновременно можно выбрать до 3 получателей"; return }
        guard let c = read(peer) else { gpsStatus = "Контакт недоступен"; return }
        let lease = LiveLease(start: milliseconds, uptime: uptime)
        leases[peer] = lease
        recipients[peer] = c
        sharing[peer] = lease.end
        gpsStatus = "Ждём свежую геопозицию…"
        if manager == nil {
            let m = CLLocationManager()
            manager = m
            m.delegate = self
            m.desiredAccuracy = kCLLocationAccuracyBest
            m.distanceFilter = kCLDistanceFilterNone
            m.pausesLocationUpdatesAutomatically = false
            m.allowsBackgroundLocationUpdates = false
            if m.authorizationStatus == .notDetermined { m.requestWhenInUseAuthorization() }
            else { check(m) }
        }
    }
    private func check(_ m: CLLocationManager) {
        guard running, m === manager, !sharing.isEmpty else { return }
        switch m.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            if !updating { updating = true; m.startUpdatingLocation() }
        case .notDetermined: gpsStatus = "Ожидаем разрешение на геопозицию"
        default:
            stopAllSharing()
            gpsStatus = "Нет доступа к геопозиции. Проверьте настройки iPhone"
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { check(manager) }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, active, !sharing.isEmpty, let l = locations.last,
              CLLocationCoordinate2DIsValid(l.coordinate),
              abs(l.timestamp.timeIntervalSinceNow) < 30 else { return }
        let candidate = MapFix(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude,
                               accuracy: l.horizontalAccuracy, measured: Int64(l.timestamp.timeIntervalSince1970*1000))
        guard candidate.usable(milliseconds), candidate.measured >= (fix?.measured ?? 0) else { return }
        fix = candidate
        tick()
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager else { return }
        fix = nil
        if let locationError = error as? CLError, locationError.code == .denied { stopAllSharing() }
        gpsStatus = "Геопозиция недоступна. Проверьте разрешение и сигнал"
    }

    private func tick() {
        guard running else { return }
        let ms = milliseconds, up = uptime
        if now != ms/1000 { now = ms/1000 }
        for peer in Array(listening) {
            if !exists(peer) { listen(peer,enabled:false); continue }
            let point = tracks[peer]?.spot(ms,up)
            if point != spots[peer] { spots[peer] = point }
        }
        for peer in Array(leases.keys) {
            if leases[peer]?.active(ms,up) != true || !exists(peer) { stopSharing(peer) }
        }
        guard active, !leases.isEmpty else { return }
        guard let sample = fix, sample.usable(ms) else {
            if updating { gpsStatus = "Ждём свежую геопозицию. Старые точки не отправляются" }
            return
        }
        for peer in Array(leases.keys) {
            guard sends[peer] == nil, up >= (due[peer] ?? 0), let lease = leases[peer],
                  let event = LivePosition.location(sample,ms,lease,up) else { continue }
            guard let c = recipients[peer], read(peer)?.secret == c.secret else {
                stopSharing(peer)
                continue
            }
            due[peer] = up + (leases.count == 1 ? 10_000 : 20_000)
            sends[peer] = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self else { return }
                defer { if self.leases[peer]?.start == lease.start { self.sends[peer] = nil } }
                guard self.active, self.leases[peer]?.start == lease.start, self.exists(peer),
                      lease.active(self.milliseconds,self.uptime) else { return }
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
                    self.due[peer] = self.uptime + 30_000
                    self.gpsStatus = "Передача не подтверждена. Проверьте интернет или лимит сервиса"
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
        if let c = recipients.removeValue(forKey:peer), read(peer)?.secret == c.secret {
            let stop = LivePosition.stop(milliseconds)
            Task { try? await LiveRelay.publish(contact:c,event:stop) }
        }
        if leases.isEmpty {
            manager?.stopUpdatingLocation()
            manager?.delegate = nil
            manager = nil
            updating = false
            fix = nil
            gpsStatus = "Ваша геопозиция не передаётся"
        }
    }
    func stopAllSharing() { for peer in Array(leases.keys) { stopSharing(peer) } }
    func close() {
        guard running else { return }
        running = false
        timer?.cancel()
        generation = UUID()
        subscription?.cancel()
        subscription = nil
        stopAllSharing()
        listening.removeAll()
        tracks.removeAll()
        spots.removeAll()
    }
}
