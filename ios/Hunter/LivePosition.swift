import Foundation

struct LiveSpot: Equatable {
    let latitude: Double
    let longitude: Double
    let accuracy: Double
    let at: Int64
}
struct MapFix {
    let latitude: Double
    let longitude: Double
    let accuracy: Double
    let measured: Int64
    func usable(_ nowMs: Int64) -> Bool {
        (-90.0...90.0).contains(latitude) && (-180.0...180.0).contains(longitude) &&
        (0.0...1_000_000.0).contains(accuracy) && (nowMs-25_000...nowMs+5_000).contains(measured)
    }
}
struct LiveLease {
    let start: Int64
    let uptime: Int64
    var continuous: Bool = false
    var end: Int64 { start/1000 + 900 }
    func deadline(_ ms: Int64) -> Int64 { continuous ? ms/1000 + 50 : end }
    func active(_ nowMs: Int64, _ elapsed: Int64) -> Bool {
        nowMs >= start && elapsed >= uptime &&
        (continuous || (nowMs < end*1000 && elapsed-uptime < 900_000))
    }
}
enum LivePosition {
    private static func event(_ ms: Int64, _ text: String) -> BookEvent {
        BookEvent(id: UUID().uuidString.lowercased(), kind: "text", text: text,
                  at: ms/1000, until: 0, outgoing: true)
    }
    static func stop(_ ms: Int64) -> BookEvent { event(ms, "S1|\(ms)") }
    static func location(_ f: MapFix, _ ms: Int64, _ lease: LiveLease, _ elapsed: Int64) -> BookEvent? {
        guard lease.active(ms,elapsed), f.usable(ms), f.measured >= lease.start else { return nil }
        let lat = Int64((f.latitude*1e6).rounded())
        let lon = Int64((f.longitude*1e6).rounded())
        let a = max(1,Int64(ceil(f.accuracy)))
        return event(ms,"L1|\(ms)|\(lat)|\(lon)|\(a)|\(f.measured)|\(lease.deadline(ms))")
    }
}

// One in-memory record per selected contact. Never persist a trail or write to chat.
struct LiveTrack {
    private var last: Int64 = 0
    private var expiry: Int64 = 0
    private var elapsedExpiry: Int64 = 0
    private var point: LiveSpot?
    mutating func spot(_ nowMs: Int64, _ elapsed: Int64) -> LiveSpot? {
        if nowMs >= expiry || elapsed >= elapsedExpiry || last > nowMs+5000 { point = nil }
        return point
    }
    @discardableResult mutating func accept(_ e: BookEvent, _ nowMs: Int64, _ elapsed: Int64) -> Bool {
        guard e.kind == "text", !e.outgoing, e.until == 0, e.text.utf8.count <= 120 else { return false }
        let parts = e.text.split(separator:"|", omittingEmptySubsequences:false)
        guard parts.count >= 2, let ms = Int64(parts[1]), ms > 0, ms/1000 == e.at,
              ms > nowMs-50_000, ms <= nowMs+5000, ms >= last else { return false }
        if parts[0] == "S1", parts.count == 2 {
            last = ms
            point = nil
            return true
        }
        guard ms != last, parts.count == 7, parts[0] == "L1",
              let lat = Int64(parts[2]), let lon = Int64(parts[3]), let accuracy = Int64(parts[4]),
              let measured = Int64(parts[5]), let end = Int64(parts[6]),
              (-90_000_000...90_000_000).contains(lat), (-180_000_000...180_000_000).contains(lon),
              (1...1_000_000).contains(accuracy), (ms-25_000...ms+5_000).contains(measured),
              measured <= nowMs+5000, end > ms/1000, end <= ms/1000 + 900 else { return false }
        last = ms
        expiry = min(ms+50_000, measured+50_000, end*1000, nowMs+50_000)
        elapsedExpiry = elapsed + (expiry-nowMs)
        point = expiry <= nowMs ? nil : LiveSpot(latitude: Double(lat)/1e6, longitude: Double(lon)/1e6,
                                                accuracy: Double(accuracy), at: measured/1000)
        return true
    }
}
