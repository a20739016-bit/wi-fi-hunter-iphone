import Foundation
import CoreLocation

/// Foreground, one-location consent. Stop the hardware before starting the HTTP exchange.
final class RadiusLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var callback: ((Int, Int) -> Void)?
    private var failure: ((String) -> Void)?
    private var timeout: DispatchWorkItem?
    private var requested = false
    private var maxError: Double = 100
    func start(radius: Int, success: @escaping (Int, Int) -> Void, fail: @escaping (String) -> Void) {
        callback = success
        failure = fail
        maxError = Double(min(1500, max(80, radius)))
        manager.delegate = self
        manager.desiredAccuracy = radius <= 500 ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
        authorize()
    }
    private func authorize() {
        guard callback != nil else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            if requested { return }
            requested = true
            let timer = DispatchWorkItem { [weak self] in
                self?.reject("Не удалось определить место с нужной точностью. Разрешите точную геопозицию или выберите больший радиус.")
            }
            timeout = timer
            DispatchQueue.main.asyncAfter(deadline: .now()+25, execute: timer)
            manager.startUpdatingLocation()
        default: reject("Для поиска по радиусу разрешите геопозицию при использовании приложения.")
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { authorize() }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let point = locations.last, CLLocationCoordinate2DIsValid(point.coordinate),
              (0...maxError).contains(point.horizontalAccuracy), abs(point.timestamp.timeIntervalSinceNow) <= 30,
              let callback else { return }
        cancel()
        callback(Int((point.coordinate.latitude*10000).rounded()), Int((point.coordinate.longitude*10000).rounded()))
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .locationUnknown { return }
        reject("Не удалось получить геопозицию. Проверьте доступ или выберите Bluetooth.")
    }
    private func reject(_ text: String) {
        let reply = failure
        cancel()
        reply?(text)
    }
    func cancel() {
        callback = nil; failure = nil; timeout?.cancel(); timeout = nil
        manager.stopUpdatingLocation()
        manager.delegate = nil
    }
}
