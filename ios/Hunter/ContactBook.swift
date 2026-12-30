import Foundation

func bookNow() -> Int64 { Int64(Date().timeIntervalSince1970) }
enum BookFailure: Error { case invalid, missing }
func bookName(_ value: String) throws -> String {
    let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard name.utf16.count <= 32, name.rangeOfCharacter(from: .controlCharacters) == nil else { throw BookFailure.invalid }
    return name.isEmpty ? "Участник" : name
}
struct BookEncounter: Codable, Equatable {
    let id: String
    let topic: String
    let category: String
    let at: Int64
}
struct BookLink {
    let selfId: String
    let name: String
    let secret: String
}
struct BookEvent: Codable, Equatable {
    let id: String
    let kind: String
    let text: String
    let at: Int64
    let until: Int64
    let outgoing: Bool
    static func create(kind: String, text: String) throws -> BookEvent {
        let t = bookNow()
        let event = BookEvent(id: UUID().uuidString.lowercased(), kind: kind,
                              text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                              at: t, until: kind == "place" ? t + 3600 : 0, outgoing: true)
        guard event.valid(t) else { throw BookFailure.invalid }
        return event
    }
    func valid(_ t: Int64) -> Bool {
        guard at > 0, at <= t+300, UUID(uuidString: id)?.uuidString.lowercased() == id else { return false }
        let blank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch kind {
        case "text": return until == 0 && !blank && text.utf16.count <= 512
        case "place": return until == at + 3600 && !blank && text.utf16.count <= 80 && text.rangeOfCharacter(from: .controlCharacters) == nil
        case "clear": return until == 0 && text.isEmpty
        default: return false
        }
    }
}
struct BookContact: Codable, Equatable {
    let peer: String
    let selfId: String
    var name: String
    let topic: String
    let at: Int64
    let secret: String
    var events: [BookEvent]
    let since: Int64
    // Missing in v1 archives. Existing history is not an implicit authorization to resend.
    private var pendingIDs: [String]?
    var pending: [String] {
        get { pendingIDs ?? [] }
        set { pendingIDs = newValue.isEmpty ? nil : newValue }
    }
    init(peer: String, selfId: String, name: String, topic: String, at: Int64, secret: String,
         events: [BookEvent], since: Int64, pending: [String] = []) {
        self.peer = peer
        self.selfId = selfId
        self.name = name
        self.topic = topic
        self.at = at
        self.secret = secret
        self.events = events
        self.since = since
        self.pendingIDs = pending.isEmpty ? nil : pending
    }
    func place(outgoing: Bool) -> BookEvent? {
        guard let last = events.last(where: { $0.outgoing == outgoing && $0.kind != "text" }),
              last.kind == "place", last.until > bookNow() else { return nil }
        return last
    }
}

final class ContactBook {
    private static let historyLimit = 500
    private static let outboxLimit = 500
    private unowned let archive: ChatArchive
    private let now: () -> Int64
    private var lastSeen = Set<String>()
    init(_ storage: ChatArchive, now: @escaping () -> Int64 = bookNow) {
        archive = storage
        self.now = now
    }
    private var recent: URL { archive.directory.appendingPathComponent("encounters.v1") }
    private func hex(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private func file(_ peer: String) throws -> URL {
        guard hex(peer) else { throw BookFailure.invalid }
        return archive.directory.appendingPathComponent(peer + ".book")
    }
    private func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8_000_000 else { throw BookFailure.invalid }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
    private func store(_ rows: [BookEncounter]) throws {
        let limited = Array(rows.prefix(200))
        try archive.write(JSONEncoder().encode(limited), to: recent)
        lastSeen = Set(limited.map(\.id))
    }
    func encounters() throws -> [BookEncounter] {
        let rows = try read([BookEncounter].self, recent) ?? []
        let t = now()
        let current = rows.filter { $0.at > t - 30*86400 && $0.at <= t + 300 }
        if current.count != rows.count { try store(current) }
        return current
    }
    func record(_ preview: PublicPreview) throws {
        let t = now(), c = preview.card
        guard c.valid, preview.fresh(t/60), c.confirmed?.customTopic != "Проверка связи" else { return }
        let id = "\(preview.nonce)-\(c.createdAtMinutes)"
        guard !lastSeen.contains(id) else { return }
        let rows = try encounters()
        if !rows.contains(where: { $0.id == id }) {
            try store([BookEncounter(id: id, topic: c.topic, category: c.category, at: t)] + rows)
        } else { lastSeen = Set(rows.map(\.id)) }
    }
    private func remove(_ path: URL) throws {
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
    }
    func clearEncounters() throws { try remove(recent); lastSeen.removeAll() }
    private func cancelSharing(_ peer: String) throws {
        NotificationCenter.default.post(name: .hunterCancelLocation, object: peer)
        try remove(archive.directory.appendingPathComponent(peer + ".book-inbox"))
        try remove(archive.directory.appendingPathComponent(peer + ".book-wake"))
    }
    func delete(_ peer: String) throws {
        let url = try file(peer)
        try cancelSharing(peer)
        try remove(url)
    }
    private func save(_ c: BookContact) throws {
        guard !archive.blocked(c.peer), hex(c.selfId), c.selfId != c.peer,
              Data(base64Encoded: c.secret)?.count == 32 else { throw BookFailure.invalid }
        try archive.write(JSONEncoder().encode(c), to: file(c.peer))
    }
    func remember(_ peer: String, link: BookLink, topic: String) throws {
        let existing = try find(peer)
        let old = existing?.secret == link.secret && existing?.selfId == link.selfId ? existing : nil
        if existing != nil && old == nil { try cancelSharing(peer) }
        let t = now()
        try save(BookContact(peer: peer, selfId: link.selfId, name: old?.name ?? bookName(link.name),
                             topic: topic, at: t, secret: link.secret, events: old?.events ?? [], since: old?.since ?? t,
                             pending: old?.pending ?? []))
    }
    func find(_ peer: String) throws -> BookContact? {
        let path = try file(peer)
        guard !archive.blocked(peer), var c = try read(BookContact.self, path) else { return nil }
        guard c.peer == peer, c.events.count <= Self.historyLimit + Self.outboxLimit + 2,
              c.pending.count <= Self.outboxLimit + 1 else { throw BookFailure.invalid }
        let t = now()
        if c.events.contains(where: { $0.kind == "place" && $0.until <= t }) {
            try compact(&c,t)
            try save(c)
        }
        return c
    }
    func contacts() throws -> [BookContact] {
        try archive.ids("book").compactMap { try find($0) }.sorted { $0.at > $1.at }
    }
    func rename(_ peer: String, name: String) throws {
        guard var c = try find(peer) else { throw BookFailure.missing }
        c.name = try bookName(name)
        try save(c)
    }
    private func compact(_ c: inout BookContact, _ t: Int64) throws {
        var seen = Set<String>()
        let all = c.events.filter { seen.insert($0.id + ($0.outgoing ? "s" : "r")).inserted }
        func before(_ x: BookEvent, _ y: BookEvent) -> Bool {
            if x.at != y.at { return x.at < y.at }
            if (x.kind == "clear") != (y.kind == "clear") { return y.kind == "clear" }
            return x.id < y.id
        }
        let pending = Set(c.pending)
        // Keep outstanding sends outside the rolling window of confirmed history.
        let queued = all.filter { $0.outgoing && $0.kind == "text" && pending.contains($0.id) }
        guard queued.count <= Self.outboxLimit else { throw BookFailure.invalid }
        var keep = Set(queued.map(\.id))
        let controls = [true,false].compactMap { side -> BookEvent? in
            guard let last = all.filter({ $0.outgoing == side && $0.kind != "text" }).max(by: before) else { return nil }
            if last.kind == "place", last.until <= t {
                return BookEvent(id: last.id, kind: "clear", text: "", at: last.at, until: 0, outgoing: side)
            }
            if side && pending.contains(last.id) { keep.insert(last.id) }
            return last
        }
        // Preserve arrival order. A delayed offline text must survive a full
        // history window even if its sender's timestamp predates every row.
        let texts = all.filter { $0.kind == "text" }
        var skip = max(0, texts.count - queued.count - Self.historyLimit)
        let history = texts.filter { message in
            if skip == 0 || (message.outgoing && pending.contains(message.id)) { return true }
            skip -= 1
            return false
        }
        c.events = history + controls
        c.pending = c.pending.filter { keep.contains($0) }
    }
    func merge(_ peer: String, events: [BookEvent]) throws {
        guard var c = try find(peer) else { throw BookFailure.missing }
        let t = now()
        let original = c
        c.events += events.filter { $0.valid(t) && $0.at >= original.since-300 }
        try compact(&c,t)
        if c != original { try save(c) }
    }
    func queue(_ peer: String, event: BookEvent) throws {
        guard var c = try find(peer) else { throw BookFailure.missing }
        let t = now()
        guard event.outgoing, event.valid(t), event.at >= c.since - 300,
              event.kind != "place" || event.until > t else { throw BookFailure.invalid }
        if let old = c.events.first(where: { $0.outgoing && $0.id == event.id }) {
            guard old == event else { throw BookFailure.invalid }
            return
        }
        c.events.append(event)
        c.pending.append(event.id)
        try compact(&c,t)
        guard c.pending.contains(event.id) else { throw BookFailure.invalid }
        try save(c)
    }
    func acknowledge(_ peer: String, id: String) throws {
        guard var c = try find(peer), c.pending.contains(id) else { return }
        c.pending.removeAll { $0 == id }
        try compact(&c,now())
        try save(c)
    }
}

extension Notification.Name {
    static let hunterCancelLocation = Notification.Name("org.nearbyhunter.prototype.cancelLocation")
}
