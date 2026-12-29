import CoreLocation
import UIKit

/// A manager belongs to exactly one foreground measurement. Never consult its
/// cached location or heading. Keep only times and validity, not coordinates.
final class GeoSensors: NSObject, CLLocationManagerDelegate {
    private var permission: CLLocationManager?
    private var active: CLLocationManager?
    private var position: ((Double, Double, Double, Double) -> Void)?
    private var heading: ((Double, Double, Double) -> Void)?
    private var status: ((String) -> Void)?
    private var watch: Timer?
    private var started = 0.0
    private var wallStart = Date.distantPast
    private var lastPosition = -Double.infinity
    private var lastHeading = -Double.infinity
    private var positionSince = 0.0
    private var headingSince = 0.0
    private var canReadHeading = false
    private var facingUp: Bool?
    private var watchingOrientation = false
    private var locationNote = ""
    private var headingNote = ""
    private var reported: String?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Called only from the user's permission action. Granting access does
    /// not start sensors or implicitly accept a radar session.
    func requestAccess() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.requestAccess() }
            return
        }
        guard active == nil, permission == nil, UIApplication.shared.applicationState == .active else { return }
        let manager = CLLocationManager()
        guard manager.authorizationStatus == .notDetermined else { return }
        permission = manager
        manager.delegate = self
        manager.requestWhenInUseAuthorization()
    }

    private func accessError(_ manager: CLLocationManager) -> String? {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            if manager.accuracyAuthorization != .fullAccuracy {
                return "Включите «Точная геопозиция» в настройках приложения."
            }
            return nil
        case .restricted:
            return "Геопозиция ограничена на этом устройстве."
        case .notDetermined:
            return "Разрешите доступ к геопозиции при использовании приложения."
        default:
            return "Проверьте службы геолокации и доступ приложения к геопозиции."
        }
    }

    func start(_ position: @escaping (Double, Double, Double, Double) -> Void,
               _ heading: @escaping (Double, Double, Double) -> Void,
               _ status: @escaping (String) -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.sync { self.start(position, heading, status) }
            return
        }
        stop()
        let manager = CLLocationManager()
        self.position = position
        self.heading = heading
        self.status = status
        active = manager
        started = now
        wallStart = Date()
        positionSince = started
        headingSince = started
        locationNote = "Ждём свежую геопозицию…"
        headingNote = "Определяем истинный север…"
        reported = nil
        guard allowed(manager) else { return }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(inactive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(inactive), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(poseChanged), name: UIDevice.orientationDidChangeNotification, object: nil)
        watchingOrientation = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        guard active === manager else { return }

        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.headingFilter = kCLHeadingFilterNone
        manager.headingOrientation = .portrait
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = false
        canReadHeading = CLLocationManager.headingAvailable()
        manager.delegate = self
        manager.startUpdatingLocation()
        if canReadHeading { manager.startUpdatingHeading() }
        watch = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self, weak manager] _ in
            guard let self, let manager, self.active === manager else { return }
            self.check(manager)
        }
        check(manager)
    }

    func stop() {
        guard Thread.isMainThread else {
            DispatchQueue.main.sync { self.stop() }
            return
        }
        guard let manager = active else { return }
        active = nil
        manager.delegate = nil
        manager.stopUpdatingHeading()
        manager.stopUpdatingLocation()
        NotificationCenter.default.removeObserver(self)
        if watchingOrientation {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            watchingOrientation = false
        }
        watch?.invalidate()
        watch = nil
        position = nil
        heading = nil
        status = nil
        lastPosition = -.infinity
        lastHeading = -.infinity
        canReadHeading = false
        facingUp = nil
    }

    private func finish(_ manager: CLLocationManager, _ reason: String) {
        guard active === manager else { return }
        let t = now
        position?(0, 0, -1, t)
        guard active === manager else { return }
        heading?(0, -1, t)
        guard active === manager else { return }
        let notify = status
        stop()
        notify?(reason)
    }

    @objc private func inactive() {
        if let manager = active { finish(manager, "Замер остановлен. Откройте радар заново.") }
    }

    @objc private func poseChanged() {
        if let manager = active { check(manager) }
    }

    private func allowed(_ manager: CLLocationManager) -> Bool {
        guard active === manager else { return false }
        guard UIApplication.shared.applicationState == .active else { inactive(); return false }
        if let issue = accessError(manager) {
            finish(manager, issue)
            return false
        }
        return true
    }

    private func report(_ manager: CLLocationManager) {
        guard active === manager else { return }
        let text = locationNote.isEmpty ? headingNote : locationNote
        if reported != text {
            reported = text
            status?(text)
        }
    }

    private func losePosition(_ text: String, _ t: Double) {
        locationNote = text
        lastPosition = -.infinity
        positionSince = t
        position?(0, 0, -1, t)
    }

    private func loseHeading(_ text: String, _ t: Double) {
        headingNote = text
        lastHeading = -.infinity
        headingSince = t
        heading?(0, -1, t)
    }

    private func check(_ manager: CLLocationManager) {
        guard allowed(manager) else { return }
        let t = now
        if abs(Date().timeIntervalSince(wallStart) - (t - started)) > 0.5 {
            finish(manager, "Изменилось системное время. Повторите замер.")
            return
        }
        if lastPosition.isFinite && t - lastPosition > 3 {
            losePosition("Нет свежей геопозиции. Выйдите на открытое место.", t)
        }
        guard active === manager else { return }
        let portrait = UIApplication.shared.connectedScenes.contains {
            $0.activationState == .foregroundActive && ($0 as? UIWindowScene)?.interfaceOrientation == .portrait
        }
        let flat = portrait && UIDevice.current.orientation == .faceUp
        if !canReadHeading {
            if headingNote != "Компас недоступен." { loseHeading("Компас недоступен.", t) }
        } else if flat != facingUp {
            facingUp = flat
            if flat {
                headingSince = t
                headingNote = "Определяем истинный север…"
            } else {
                loseHeading("Держите телефон горизонтально, экраном вверх, верхним краем к цели.", t)
            }
        } else if lastHeading.isFinite && t - lastHeading > 3 {
            loseHeading("Нет свежего курса. Отойдите от магнитов и металла.", t)
        }
        report(manager)
    }

    /// Convert the sample's actual wall-clock timestamp to uptime. Never give
    /// an old sample a fresh timestamp by using the delegate delivery time.
    private func stamp(_ date: Date) -> Double? {
        let age = Date().timeIntervalSince(date)
        guard date > wallStart, age.isFinite, (0...3.0).contains(age) else { return nil }
        let t = started + date.timeIntervalSince(wallStart)
        let elapsed = now - t
        return (0...3.0).contains(elapsed) ? t : nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager === permission {
            if manager.authorizationStatus != .notDetermined {
                manager.delegate = nil
                permission = nil
            }
            return
        }
        if active === manager { check(manager) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard allowed(manager), let fix = locations.last, let t = stamp(fix.timestamp),
              t > lastPosition, t >= positionSince else { return }
        let pos = fix.coordinate
        guard CLLocationCoordinate2DIsValid(pos), fix.horizontalAccuracy.isFinite, fix.horizontalAccuracy >= 0 else {
            losePosition("Не удалось определить геопозицию.", now)
            report(manager)
            return
        }
        lastPosition = t
        locationNote = ""
        position?(pos.latitude, pos.longitude, fix.horizontalAccuracy, t)
        report(manager)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading value: CLHeading) {
        guard active === manager else { return }
        check(manager)
        guard active === manager, canReadHeading, facingUp == true, let t = stamp(value.timestamp),
              t > lastHeading, t >= headingSince else { return }
        let degrees = value.trueHeading
        let error = value.headingAccuracy
        guard degrees.isFinite, (0..<360.0).contains(degrees), error.isFinite, error >= 0 else {
            loseHeading("Курс ненадёжен. Отойдите от магнитов и металла.", now)
            report(manager)
            return
        }
        lastHeading = t
        headingNote = ""
        heading?(degrees, error, t)
        report(manager)
    }

    func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { false }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard allowed(manager) else { return }
        switch (error as? CLError)?.code {
        case .denied:
            finish(manager, "Нет доступа к геопозиции. Проверьте настройки iPhone.")
            return
        case .headingFailure:
            loseHeading("Компас временно недоступен.", now)
        default:
            losePosition("Геопозиция временно недоступна. Выйдите на открытое место.", now)
        }
        report(manager)
    }
}
