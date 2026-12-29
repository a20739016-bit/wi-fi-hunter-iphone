import Foundation

struct GeoFix {
    let distance: Double
    let angle: Double // clockwise from the top of the display, signed
}

/// G6 is carried exclusively by a live, mutually confirmed RadarLink.
/// C confirms participation, P contains a local position, X withdraws.
/// Time values are monotonic seconds on THIS device. Never compare peer clocks.
final class GeoTrack {
    private struct Sample {
        let lat, lon: Int
        let error, at: Double
    }
    private var local: Sample?
    private var latitude = 0.0
    private var peer: Sample?
    private var heading: (value: Double, at: Double)?
    private var sent = [Int: Double]()
    private var serial = 0, last = 0, echo = 0
    private var deadline = -Double.infinity, next = -Double.infinity

    func reset() {
        local = nil
        latitude = 0
        heading = nil
        peer = nil
        sent.removeAll()
        echo = 0
        deadline = -.infinity
        next = -.infinity
        // Keep both sequence numbers across temporary pauses within a session.
    }

    func close() -> String {
        reset()
        serial += 1
        return "\(serial),0,X"
    }

    func paired(_ t: Double) -> Bool { t.isFinite && t >= 0 && t < deadline }

    func position(_ lat: Double, _ lon: Double, _ accuracy: Double, _ t: Double) {
        guard abs(lat) <= 89, abs(lon) <= 180, accuracy > 0, accuracy <= 20,
              t.isFinite, t >= 0 else { local = nil; latitude = 0; return }
        guard t >= (local?.at ?? 0) else { return }
        // Only sub-degree offsets leave this phone. Still treat them as precise location.
        func offset(_ v: Double) -> Int { Int(((v + 180) * 1e6).rounded()) % 1_000_000 }
        latitude = lat
        local = Sample(lat: offset(lat), lon: offset(lon), error: ceil(max(1, accuracy)*10)/10, at: t)
    }

    func course(_ h: Double, _ err: Double, _ t: Double) {
        guard h >= 0, h < 360, (0...20).contains(err), t.isFinite, t >= 0 else { heading = nil; return }
        if t >= (heading?.at ?? 0) { heading = (h, t) }
    }

    func frame(_ t: Double) -> String? {
        guard t.isFinite, t >= 0, t + 0.000001 >= next else { return nil }
        next = t + 0.6
        serial += 1
        sent = sent.filter { (0...2.5).contains(t - $0.value) }
        sent[serial] = t
        let prefix = "\(serial),\(echo),"
        guard paired(t), let p = local, (0...3).contains(t - p.at) else { return prefix + "C" }
        let age = Int(ceil((t - p.at)*1000))
        return prefix + "P,\(p.lat),\(p.lon),\(Int((p.error*10).rounded())),\(age)"
    }

    func receive(_ line: String, _ t: Double) {
        guard t.isFinite, t >= 0, line.utf8.count <= 64 else { return }
        let f = line.split(separator: ",", omittingEmptySubsequences: false)
        func number(_ i: Int, _ max: Int) -> Int? {
            guard let x = Int(f[i]), x >= 0, x <= max, String(x) == f[i] else { return nil }
            return x
        }
        guard f.count == 3 || f.count == 7, let id = number(0, 999999999), id > last,
              let reply = number(1, serial) else { return }
        if f.count == 3, f[2] == "X", reply == 0 { last = id; reset(); return }
        let age = sent[reply].map { t - $0 } ?? .infinity
        let acknowledged = (0...2.5).contains(age)
        var sample: Sample?
        if f.count == 7 {
            guard f[2] == "P", acknowledged, let lat = number(3, 999999),
                  let lon = number(4, 999999), let dm = number(5, 200), dm >= 10,
                  let ms = number(6, 3000) else { return }
            // Round trip is a conservative upper bound on one-way queue time.
            sample = Sample(lat: lat, lon: lon, error: Double(dm)/10, at: t - age - Double(ms)/1000)
        } else if f[2] != "C" { return }
        last = id
        echo = id
        peer = sample
        if acknowledged { deadline = min(t + 2.6, t - age + 3.6) }
    }

    private func estimate(_ t: Double) -> (GeoFix?, String) {
        guard paired(t) else { return (nil, "Ждём согласия на геопозицию") }
        guard let a = local, (0...3).contains(t - a.at) else { return (nil, "Ждём точную геопозицию") }
        guard let b = peer, (0...4).contains(t - b.at) else { return (nil, "Ждём позицию второго телефона") }
        // Shortest sub-degree delta across zero and the antimeridian.
        func delta(_ x: Int) -> Double { Double((x + 1500000) % 1000000 - 500000) * 0.111195 }
        let north = delta(b.lat - a.lat)
        let east = delta(b.lon - a.lon) * cos((latitude + north / 222390) * .pi / 180)
        let distance = hypot(east, north)
        guard distance <= 200 else { return (nil, "Проверьте точность геопозиции") }
        guard distance > max(5, 1.5 * (a.error + b.error + 1)) else {
            return (nil, "Слишком близко для точного угла")
        }
        guard let h = heading, (0...3).contains(t - h.at) else { return (nil, "Держите телефон экраном вверх") }
        let bearing = atan2(east, north) * 180 / .pi
        let angle = (bearing - h.value + 900).truncatingRemainder(dividingBy: 360) - 180
        return (GeoFix(distance: distance, angle: angle), "0° — верх экрана · угол примерный")
    }

    func fix(_ t: Double) -> GeoFix? { estimate(t).0 }
    func status(_ t: Double) -> String { estimate(t).1 }
}

