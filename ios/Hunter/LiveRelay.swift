#if canImport(CryptoKit)
import Foundation
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Ephemeral opt-in contact updates. No history polling, no chat topic reuse.
enum LiveRelay {
    private enum Failure: Error { case invalid, unavailable }
    private static let maxLine = 8192
    private static let maxStream = 8 * 1024 * 1024

    static func liveSecret(_ secret: String) throws -> String {
        guard secret.utf8.count == 44, let bytes = Data(base64Encoded: secret),
              bytes.count == 32, bytes.base64EncodedString() == secret else { throw Failure.invalid }
        let domain = Data("Hunter/live/v1/".utf8)
        return Data(SHA256.hash(data: domain + bytes)).base64EncodedString()
    }

    private static func validate(_ contact: BookContact) throws {
        guard contact.peer != contact.selfId else { throw Failure.invalid }
        for id in [contact.peer, contact.selfId] {
            guard id.utf8.count == 64, id.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) else { throw Failure.invalid }
        }
    }

    private static func fresh(_ event: BookEvent, now: Int64) -> Bool {
        event.kind == "text" && event.until == 0 && (1...253_402_297_199).contains(event.at) &&
            event.at + 50 > now && event.at - 5 <= now
    }

    @available(macOS 12.0, *)
    static func publish(contact: BookContact, event: BookEvent) async throws {
        try Task.checkCancellation()
        try validate(contact)
        guard event.outgoing, fresh(event, now: bookNow()) else { throw Failure.invalid }
        let secret = try liveSecret(contact.secret)
        try await BookRelay.publish(secret: secret, sender: contact.selfId, event: event, transient: true)
    }

    /// The relay's topic selects a possible key. Only the authenticated event
    /// inside the envelope can establish the sender and the freshness window.
    final class Inbox {
        private struct Route {
            let secret, peer: String
        }
        private struct Notice: Decodable {
            let event, topic: String
            let message: String?
        }
        private let routes: [String: Route]
        private var seen = Set<String>()
        private var order: [String] = []
        let topics: String
        private(set) var opened = false

        init(_ contacts: [BookContact]) throws {
            guard (1...10).contains(contacts.count), Set(contacts.map(\.peer)).count == contacts.count,
                  Set(contacts.map(\.selfId)).count == 1 else { throw Failure.invalid }
            var entries = [String: Route]()
            for contact in contacts {
                try LiveRelay.validate(contact)
                let secret = try LiveRelay.liveSecret(contact.secret)
                let topic = try BookRelay.topic(secret: secret)
                guard entries[topic] == nil else { throw Failure.invalid }
                entries[topic] = Route(secret: secret, peer: contact.peer)
            }
            routes = entries
            topics = entries.keys.sorted().joined(separator: ",")
        }

        func consume(_ line: Data, now: Int64) -> (String, BookEvent)? {
            guard !line.isEmpty, line.count <= LiveRelay.maxLine,
                  let notice = try? JSONDecoder().decode(Notice.self, from: line) else { return nil }
            if notice.event == "open" {
                if notice.topic.utf8.count == topics.utf8.count,
                   Set(notice.topic.components(separatedBy: ",")) == Set(routes.keys) {
                    opened = true
                }
                return nil
            }
            guard notice.event == "message", let route = routes[notice.topic],
                  let box = notice.message,
                  let event = try? BookRelay.open(secret: route.secret, peer: route.peer,
                                                  envelope: box, now: now),
                  LiveRelay.fresh(event, now: now) else { return nil }
            let key = route.peer + event.id
            guard seen.insert(key).inserted else { return nil }
            order.append(key)
            if order.count > 512 { seen.remove(order.removeFirst()) }
            opened = true
            return (route.peer, event)
        }
    }

    @available(macOS 12.0, *)
    static func stream(contacts: [BookContact], ready: @escaping @Sendable () -> Void,
                       receive: @escaping @Sendable (String, BookEvent) -> Void) async throws {
        try Task.checkCancellation()
        let inbox = try Inbox(contacts)
        guard let url = URL(string: "https://ntfy.sh/" + inbox.topics + "/json") else { throw Failure.invalid }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 75
        configuration.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: configuration, delegate: BookRelay.NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 75)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let subscription = request
        do {
            try await withTaskCancellationHandler(operation: {
                let (bytes, response) = try await session.bytes(for: subscription)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.expectedContentLength <= Int64(maxStream) else { throw Failure.unavailable }
                // Avoid AsyncBytes.lines allocating unbounded memory on a missing delimiter.
                var line = Data()
                var received = 0
                for try await byte in bytes {
                    received += 1
                    guard received <= maxStream else { throw Failure.unavailable }
                    if byte != 10 {
                        guard line.count < maxLine else { throw Failure.unavailable }
                        line.append(byte)
                        continue
                    }
                    try Task.checkCancellation()
                    let wasOpen = inbox.opened
                    let update = inbox.consume(line, now: bookNow())
                    line.removeAll(keepingCapacity: true)
                    if !wasOpen && inbox.opened { try Task.checkCancellation(); ready() }
                    if let update { try Task.checkCancellation(); receive(update.0, update.1) }
                }
            }, onCancel: { session.invalidateAndCancel() })
        } catch {
            // Do not surface platform exception strings containing topic URLs.
            try Task.checkCancellation()
            throw Failure.unavailable
        }
        try Task.checkCancellation()
        throw Failure.unavailable // EOF triggers reconnection in the owner.
    }
}
#endif
