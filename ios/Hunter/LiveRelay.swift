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
    private static let host = "router.metapage.io"
    private static let channelPrefix = "hunter-map-v2-"

    static func endpoint(_ topic: String, socket: Bool) throws -> URL {
        guard topic.utf8.count == 64, topic.utf8.allSatisfy({
            (48...57).contains($0) || (97...102).contains($0)
        }), let url = URL(string: (socket ? "wss://" : "https://") + host + "/" + channelPrefix + topic)
        else { throw Failure.invalid }
        return url
    }

    private static func session(_ timeout: TimeInterval) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout > 20 ? 86_400 : 15
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: BookRelay.NoRedirect(), delegateQueue: nil)
    }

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
        let channel = try BookRelay.topic(secret: secret)
        let wire = try BookRelay.seal(secret: secret, sender: contact.selfId, event: event)
        let url = try endpoint(channel, socket: false)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.httpBody = Data(wire.utf8)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let client = session(10)
        defer { client.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            // The router acknowledges the POST, never receipt or storage by the peer.
            let (_, response) = try await client.bytes(for: req)
            guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
            if http.statusCode == 429 { throw BookRelay.RateLimited() }
            guard http.statusCode == 200 else { throw Failure.unavailable }
        } catch let error as BookRelay.RateLimited { throw error }
        catch { try Task.checkCancellation(); throw Failure.unavailable }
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
            guard notice.event == "message", let box = notice.message else { return nil }
            return consumeFrame(Data(box.utf8), topic: notice.topic, now: now)
        }

        // Bind raw frames to the local socket, never to an address from the network.
        func consumeFrame(_ data: Data, topic: String, now: Int64) -> (String, BookEvent)? {
            guard (1...4096).contains(data.count), let route = routes[topic],
                  let box = String(data: data, encoding: .utf8),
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

    /// Each selected contact has its own connection and duplicate window. One
    /// disconnected contact cannot prevent the others from receiving updates.
    @available(macOS 12.0, *)
    static func stream(contacts: [BookContact], ready: @escaping @Sendable () -> Void,
                       receive: @escaping @Sendable (String, BookEvent) -> Void) async throws {
        try Task.checkCancellation()
        _ = try Inbox(contacts) // also enforces the aggregate limit and distinct channels
        try await withThrowingTaskGroup(of: Void.self) { group in
            for contact in contacts {
                group.addTask {
                    let inbox = try Inbox([contact])
                    var delay: UInt64 = 2
                    while !Task.isCancelled {
                        let time = ProcessInfo.processInfo.systemUptime
                        do {
                            try await listen(inbox, ready: ready, receive: receive)
                        } catch { try Task.checkCancellation() }
                        if contacts.count == 1 { throw Failure.unavailable }
                        if ProcessInfo.processInfo.systemUptime - time > 60 { delay = 2 }
                        try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                        delay = min(30, delay * 2)
                    }
                }
            }
            try await group.waitForAll()
        }
        try Task.checkCancellation()
        throw Failure.unavailable
    }

    @available(macOS 12.0, *)
    private static func listen(_ inbox: Inbox, ready: @escaping @Sendable () -> Void,
                               receive: @escaping @Sendable (String, BookEvent) -> Void) async throws {
        let url = try endpoint(inbox.topics, socket: true)
        let client = session(75)
        let socket = client.webSocketTask(with: url)
        socket.maximumMessageSize = 4096
        defer { client.invalidateAndCancel() }
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            socket.resume()
            // The watchdog cancels a dead connection, including a stalled opening.
            let heartbeat = Task {
                var first = true
                while !Task.isCancelled {
                    let timeout = Task {
                        do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                        socket.cancel()
                    }
                    do {
                        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                            socket.sendPing { error in
                                if let error { reply.resume(throwing: error) }
                                else { reply.resume(returning: ()) }
                            }
                        }
                    } catch { timeout.cancel(); socket.cancel(); return }
                    timeout.cancel()
                    if Task.isCancelled { return }
                    if first { first = false; ready() }
                    do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
                }
            }
            defer { heartbeat.cancel(); socket.cancel() }
            while !Task.isCancelled {
                let message = try await socket.receive()
                try Task.checkCancellation()
                let frame: Data
                switch message {
                case .string(let value): frame = Data(value.utf8)
                case .data(let data): frame = data
                @unknown default: continue
                }
                if let update = inbox.consumeFrame(frame, topic: inbox.topics, now: bookNow()) {
                    receive(update.0, update.1)
                }
            }
        }, onCancel: { socket.cancel(); client.invalidateAndCancel() })
    }
}
#endif
