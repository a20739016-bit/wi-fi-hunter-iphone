import Foundation

/// One instance per search. A reservation is never an approval.
final class DualSearch {
    enum Channel { case publication, discovery }
    let nonce: Int64
    private var channels = Set<Channel>()
    private var target: String?
    private var selected: PublicPreview?
    private var sent = false
    private var incoming = false
    private var verifying = false
    private var stopped = false
    init(nonce: Int64) { self.nonce = nonce }

    // A single GATT connection carries both directions. Keep Nearby's
    // two-start rule separate from the BLE transport's actual capabilities.
    private var duplex = false
    func startedBluetooth(_ channel: Channel) {
        guard !stopped else { return }
        duplex = true
        channels.insert(channel)
    }
    var ready: Bool { !stopped && (duplex || channels.count == 2) }
    var available: Bool { ready && target == nil }
    var publishing: Bool { !stopped && channels.contains(.publication) }
    var searching: Bool { !stopped && channels.contains(.discovery) }

    func started(_ channel: Channel) {
        if !stopped { channels.insert(channel) }
    }

    func stop() { stopped = true }

    // Only the higher signed nonce defers. An incoming request cancels the deferred send.
    func reserve(_ id: String, _ preview: PublicPreview) -> Int? {
        guard available, nonce != preview.nonce else { return nil }
        target = id
        selected = preview
        return nonce < preview.nonce ? 0 : 1500
    }
    func beginSend(_ id: String) -> Bool {
        guard ready, target == id, !sent, !incoming, !verifying else { return false }
        sent = true
        return true
    }
    func awaitingSendResult(_ id: String) -> Bool {
        ready && target == id && sent && !incoming && !verifying
    }
    func canReceive(_ id: String, _ preview: PublicPreview) -> Bool {
        ready && nonce != preview.nonce && !verifying && !incoming &&
            (target == nil || (target == id && selected == preview))
    }
    func receive(_ id: String, _ preview: PublicPreview) -> Bool {
        guard canReceive(id, preview) else { return false }
        target = id
        selected = preview
        incoming = true
        return true
    }
    func beginVerification(_ id: String) -> Bool {
        guard ready, target == id, !verifying, incoming || sent else { return false }
        verifying = true
        return true
    }
    func releaseVerification(_ id: String) -> Bool {
        guard duplex, ready, target == id, verifying else { return false }
        target = nil
        selected = nil
        sent = false
        incoming = false
        verifying = false
        return true
    }
}

struct DashboardSnapshot {
    let nearby: Int
    let sameRoleHint: String?
    let matches: [SearchPerson]
    let infos: [String:RadarInfo]
    let slots: [String:Int]
    init(_ items: [SearchPerson], local: Card, now: Int64, tracker: RadarSlots = RadarSlots(),
         trend: ((SearchPerson) -> String)? = nil, signal: (SearchPerson) -> Int = { _ in -200 }) {
        var seen = Set<Int64>()
        let active = items.filter { item in
            guard item.state == "discovered", let preview = item.preview, preview.fresh(now) else { return false }
            return seen.insert(preview.nonce).inserted
        }
        nearby = active.count
        let roleHints = active.compactMap { person in
            person.preview.flatMap { MatchReport.sameRoleHint(local, $0.card) }
        }
        sameRoleHint = roleHints.count == active.count ? roleHints.first : nil
        // Snapshot measured signals once. Equal keys keep discovery order.
        var ranked: [(person: SearchPerson, db: Int, info: RadarInfo)] = []
        var byID: [String:RadarInfo] = [:]
        for item in active {
            let level = signal(item)
            let db = (-103 ... -1).contains(level) ? level : -200
            if let info = radarInfo(local, item, now, db, trend?(item) ?? "") {
                ranked.append((item, db, info))
                byID[item.id] = info
            }
        }
        ranked.sort { a, b in
            if a.person.selectedOnline != b.person.selectedOnline { return a.person.selectedOnline }
            if a.person.wantsChat != b.person.wantsChat { return a.person.wantsChat }
            if let x = a.person.radiusMeters, let y = b.person.radiusMeters, x != y { return x < y }
            if a.db != b.db { return a.db > b.db }
            return a.info.percent > b.info.percent
        }
        infos = byID
        matches = ranked.map { $0.person }
        let visible = ranked.prefix(4).map { $0.person }
        func key(_ p:SearchPerson) -> String { p.id + ":" + String(p.preview?.nonce ?? 0) }
        let assigned = tracker.assign(visible.map(key))
        var result = [String:Int]()
        for item in visible { result[item.id] = assigned[key(item)] }
        slots = result
    }
}
