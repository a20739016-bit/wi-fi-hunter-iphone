#if canImport(CryptoKit)
import Foundation
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Opt-in Internet transport for a single saved contact, separate from BLE discovery.
enum BookRelay {
    struct RateLimited: Error {}
    private static let prefix = "wh1."
    private static let maxWire = 4096
    private static let maxLine = 8192
    private static let maxPoll = 2 * 1024 * 1024
    private static let maxEvents = 512
    private enum Failure: Error { case invalid, unavailable }

    private struct Channel {
        let key: SymmetricKey
        let topic: String

        init(_ secret: String) throws {
            guard secret.utf8.count == 44, let bytes = Data(base64Encoded: secret),
                  bytes.count == 32, bytes.base64EncodedString() == secret else { throw Failure.invalid }
            key = SymmetricKey(data: bytes)
            // ntfy allows 64 characters. Hash the domain together with the
            // key to fit the complete digest, and authenticate this exact topic.
            let domain = Data("Hunter/book/topic/v1/".utf8)
            topic = SHA256.hash(data: domain + bytes).map { String(format: "%02x", $0) }.joined()
        }
    }

    private struct Payload: Codable {
        let id, kind, text: String
        let at, until: Int64
        let sender: String
    }

    private struct Notice: Decodable {
        let event, topic, message: String
    }

    private static func validProfile(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func valid(_ event: BookEvent) -> Bool {
        guard event.id.utf8.count == 36,
              UUID(uuidString: event.id)?.uuidString.lowercased() == event.id,
              (1...253_402_297_199).contains(event.at) else { return false }
        let text = event.text
        switch event.kind {
        case "text":
            guard event.until == 0, (1...512).contains(text.utf16.count) else { return false }
        case "place":
            guard event.until == event.at + 3600, (1...80).contains(text.utf16.count) else { return false }
        case "clear": return event.until == 0 && text.isEmpty
        default: return false
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            let n = scalar.value
            if event.kind == "text" && (n == 9 || n == 10 || n == 13) { return true }
            return n >= 32 && !(127...159).contains(n) &&
                !(0x2028...0x202e).contains(n) && !(0x2066...0x2069).contains(n)
        }
    }

    static func topic(secret: String) throws -> String { try Channel(secret).topic }

    private static func seal(_ channel: Channel, sender: String, event: BookEvent) throws -> String {
        guard event.outgoing, valid(event), validProfile(sender) else { throw Failure.invalid }
        let payload = Payload(id: event.id, kind: event.kind, text: event.text,
                              at: event.at, until: event.until, sender: sender)
        let plain = try JSONEncoder().encode(payload)
        let sealed = try AES.GCM.seal(plain, using: channel.key, nonce: AES.GCM.Nonce(),
                                      authenticating: Data(channel.topic.utf8))
        guard let combined = sealed.combined else { throw Failure.invalid }
        let envelope = prefix + combined.base64EncodedString()
        guard envelope.utf8.count <= maxWire else { throw Failure.invalid }
        return envelope
    }

    static func seal(secret: String, sender: String, event: BookEvent) throws -> String {
        try seal(Channel(secret), sender: sender, event: event)
    }

    private static func open(_ channel: Channel, peer: String, envelope: String, now: Int64) -> BookEvent? {
        guard envelope.utf8.count <= maxWire, envelope.hasPrefix(prefix) else { return nil }
        let encoded = String(envelope.dropFirst(prefix.count))
        guard let bytes = Data(base64Encoded: encoded), bytes.count > 28,
              bytes.base64EncodedString() == encoded,
              let box = try? AES.GCM.SealedBox(combined: bytes),
              let plain = try? AES.GCM.open(box, using: channel.key, authenticating: Data(channel.topic.utf8)),
              let payload = try? JSONDecoder().decode(Payload.self, from: plain),
              payload.sender == peer,
              let fields = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any],
              fields.count == 6 else { return nil }
        let event = BookEvent(id: payload.id, kind: payload.kind, text: payload.text,
                              at: payload.at, until: payload.until, outgoing: false)
        guard valid(event), event.at - 300 <= now, event.until == 0 || event.until > now else { return nil }
        return event
    }

    static func open(secret: String, peer: String, envelope: String, now: Int64) throws -> BookEvent? {
        guard validProfile(peer) else { throw Failure.invalid }
        return open(try Channel(secret), peer: peer, envelope: envelope, now: now)
    }

    private static func message(_ line: Data, topic: String) -> String? {
        guard !line.isEmpty, line.count <= maxLine,
              let item = try? JSONDecoder().decode(Notice.self, from: line),
              item.event == "message", item.topic == topic else { return nil }
        return item.message
    }

    private static func events(_ channel: Channel, peer: String, data: Data, now: Int64) throws -> [BookEvent] {
        guard data.count <= maxPoll, validProfile(peer) else { throw Failure.invalid }
        var result: [BookEvent] = []
        var seen = Set<String>()
        let lines: [Data] = data.split(separator: UInt8(10), maxSplits: 4096)
        for line in lines.prefix(4096) {
            guard let body = message(line, topic: channel.topic),
                  let event = open(channel, peer: peer, envelope: body, now: now),
                  seen.insert(event.id).inserted else { continue }
            result.append(event)
        }
        return Array(result.suffix(maxEvents))
    }

    static func decodePoll(secret: String, peer: String, data: Data, now: Int64) throws -> [BookEvent] {
        try events(Channel(secret), peer: peer, data: data, now: now)
    }

    @available(macOS 12.0, *)
    static func publish(secret: String, sender: String, event: BookEvent, transient: Bool = false) async throws {
        let channel = try Channel(secret)
        let body = try seal(channel, sender: sender, event: event)
        let response = try await request(topic: channel.topic, body: body, transient: transient)
        guard message(response, topic: channel.topic) == body else { throw Failure.unavailable }
    }

    @available(macOS 12.0, *)
    static func fetch(secret: String, peer: String) async throws -> [BookEvent] {
        guard validProfile(peer) else { throw Failure.invalid }
        let channel = try Channel(secret)
        let data = try await request(topic: channel.topic, body: nil)
        return try events(channel, peer: peer, data: data, now: Int64(Date().timeIntervalSince1970))
    }

    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    @available(macOS 12.0, *)
    private static func request(topic: String, body: String?, transient: Bool = false) async throws -> Data {
        let path = body == nil ? "/json?poll=1&since=all" : ""
        guard let url = URL(string: "https://ntfy.sh/" + topic + path) else { throw Failure.invalid }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let body {
            req.httpMethod = "POST"
            req.httpBody = Data(body.utf8)
            req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue("no", forHTTPHeaderField: "X-Firebase")
            if transient {
                req.setValue("no", forHTTPHeaderField: "X-Cache")
                req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            }
        }
        let limit = body == nil ? maxPoll : maxLine
        do {
            try Task.checkCancellation()
            // Enforce the limit even when Content-Length is absent.
            let (bytes, response) = try await session.bytes(for: req)
            if (response as? HTTPURLResponse)?.statusCode == 429 { throw RateLimited() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength <= Int64(limit),
                  http.value(forHTTPHeaderField: "X-Messages-Truncated") != "1" else { throw Failure.unavailable }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw Failure.unavailable }
                data.append(byte)
            }
            return data
        } catch let limit as RateLimited {
            throw limit
        } catch {
            // Platform errors can contain the topic URL. Keep them out of the UI.
            try Task.checkCancellation()
            throw Failure.unavailable
        }
    }
}
#endif
