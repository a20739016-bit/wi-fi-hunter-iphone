import Foundation

struct RememberPeer {
    let storage: ChatArchive
    let offer: PeerOffer
    let identify: (PeerOffer) -> String?
    var bookLink: ((PeerOffer, String) throws -> BookLink)? = nil
}
struct PeerOffer: Codable {
    let key: String
    let signature: String
    var bookName: String?
    var bookKey: String?
    var bookProof: String?
    var extended: Bool { bookName != nil || bookKey != nil || bookProof != nil }
}
struct SavedChat: Codable {
    let peer: String
    let topic: String
    let draft: String
    var lines: [ChatLine]
    let updated: Int64
}
final class ChatArchive {
    lazy var book = ContactBook(self)
    let directory: URL
    init(directory: URL) { self.directory = directory }
    private func valid(_ peer: String) -> Bool {
        peer.utf8.count == 64 && peer.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private func path(_ peer: String, _ ext: String) -> URL {
        directory.appendingPathComponent(peer).appendingPathExtension(ext)
    }
    func ids(_ ext: String) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func time(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return files.filter { $0.pathExtension == ext }.sorted { time($0) > time($1) }
            .map { $0.deletingPathExtension().lastPathComponent }.filter(valid)
    }
    func write(_ data: Data, to file: URL) throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    func blocked(_ peer: String) -> Bool {
        !valid(peer) || FileManager.default.fileExists(atPath: path(peer, "blocked").path)
    }
    func block(_ peer: String) throws {
        guard valid(peer) else { throw CocoaError(.fileWriteInvalidFileName) }
        try write(Data(), to: path(peer, "blocked"))
        try book.delete(peer)
    }
    func remove(_ peer: String, blocked: Bool = false) throws {
        guard valid(peer) else { throw CocoaError(.fileWriteInvalidFileName) }
        let file = path(peer, blocked ? "blocked" : "json")
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
    func save(_ chat: SavedChat) throws {
        guard !blocked(chat.peer), chat.lines.count <= 500, chat.draft.utf16.count <= 2000 else { throw CocoaError(.fileWriteUnknown) }
        try write(JSONEncoder().encode(chat), to: path(chat.peer, "json"))
    }
    func load(_ peer: String) throws -> SavedChat? {
        guard valid(peer) else { throw CocoaError(.fileReadInvalidFileName) }
        let file = path(peer, "json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8_000_000 else { throw CocoaError(.fileReadCorruptFile) }
        var chat = try JSONDecoder().decode(SavedChat.self, from: Data(contentsOf: file))
        guard chat.peer == peer, chat.lines.count <= 500, Set(chat.lines.map { $0.id }).count == chat.lines.count else { throw CocoaError(.fileReadCorruptFile) }
        for j in chat.lines.indices where chat.lines[j].outgoing && chat.lines[j].status != "Доставлено" {
            chat.lines[j].status = "Нет подтверждения"
        }
        return chat
    }
}
