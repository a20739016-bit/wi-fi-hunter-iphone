#if canImport(CryptoKit)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One approved chat per socket. No history or server receipts are assumed.
/// The owner stores outgoing events until the peer acknowledges the original UUID.
enum BookWire {
    private enum Failure: Error { case invalid, unavailable }
    private static let maxWire = 4096
    private static let host = "router.metapage.io"
    private static let prefix = "hunter-chat-v2-"

    static func hello() -> BookEvent {
        BookEvent(id: UUID().uuidString.lowercased(), kind: "hello", text: "",
                  at: bookNow(), until: 0, outgoing: true)
    }

    static func ack(_ id: String) -> BookEvent {
        BookEvent(id: id, kind: "ack", text: "", at: bookNow(), until: 0, outgoing: true)
    }

    static func pushAck(_ id: String) -> BookEvent {
        BookEvent(id: id, kind: "pushack", text: "", at: bookNow(), until: 0, outgoing: true)
    }

    static func vapid(_ key: String) -> BookEvent {
        BookEvent(id: UUID().uuidString.lowercased(), kind: "vapid", text: key,
                  at: bookNow(), until: 0, outgoing: true)
    }

    static func push(_ subscription: String) -> BookEvent {
        BookEvent(id: UUID().uuidString.lowercased(), kind: "push", text: subscription,
                  at: bookNow(), until: 0, outgoing: true)
    }

    private static func hex(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    static func endpoint(_ topic: String, socket: Bool) throws -> URL {
        guard hex(topic),
              let url = URL(string: (socket ? "wss://" : "https://") + host + "/" + prefix + topic)
        else { throw Failure.invalid }
        return url
    }

    private static func valid(_ c: BookContact) -> Bool {
        c.peer != c.selfId && hex(c.peer) && hex(c.selfId) && c.since >= 0
    }

    // Only control frames have a short lifetime. A queued chat message can be
    // older than five minutes when its recipient finally opens the app.
    private static func current(_ event: BookEvent, _ contact: BookContact, _ now: Int64) -> Bool {
        guard (1...253_402_297_199).contains(now), (1...253_402_297_199).contains(event.at),
              event.at >= contact.since - 300, event.at <= now + 300,
              event.until == 0 || event.until > now else { return false }
        switch event.kind {
        case "hello", "ack", "vapid", "push", "pushack": return event.at >= now - 300
        case "text", "place", "clear": return true
        default: return false
        }
    }

    /// The caller merges idempotently and may need to ACK the same data twice.
    static func decode(_ envelope: String, contact: BookContact, now: Int64) -> BookEvent? {
        guard valid(contact), (1...maxWire).contains(envelope.utf8.count),
              let event = try? BookRelay.open(secret: contact.secret, peer: contact.peer,
                                              envelope: envelope, now: now),
              current(event, contact, now) else { return nil }
        return event
    }

    static func publication(contact: BookContact, event: BookEvent, now: Int64) throws -> URLRequest {
        guard valid(contact), event.outgoing, current(event, contact, now) else { throw Failure.invalid }
        let topic = try BookRelay.topic(secret: contact.secret)
        let url = try endpoint(topic, socket: false)
        let wire = try BookRelay.seal(secret: contact.secret, sender: contact.selfId, event: event)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.httpBody = Data(wire.utf8)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return req
    }

    private static func session(socket: Bool) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = socket ? 75 : 10
        c.timeoutIntervalForResource = socket ? 86_400 : 15
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: BookRelay.NoRedirect(), delegateQueue: nil)
    }

    // Reuse TLS connections for messages and receipts without retaining a history.
    private static let requests = session(socket: false)

    @available(macOS 12.0, *)
    static func publish(contact: BookContact, event: BookEvent) async throws {
        try Task.checkCancellation()
        let req = try publication(contact: contact, event: event, now: bookNow())
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await requests.bytes(for: req)
            guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
            if http.statusCode == 429 { throw BookRelay.RateLimited() }
            guard http.statusCode == 200, http.expectedContentLength <= Int64(maxWire)
            else { throw Failure.unavailable }
            var count = 0
            for try await _ in bytes {
                count += 1
                guard count <= maxWire else { throw Failure.unavailable }
            }
        } catch let limited as BookRelay.RateLimited { throw limited }
        catch {
            // URLSession errors can contain the channel name. Never surface them.
            try Task.checkCancellation()
            throw Failure.unavailable
        }
    }

    @available(macOS 12.0, *)
    private static func pulse(_ socket: URLSessionWebSocketTask,
                              ready: @escaping @Sendable () -> Void) async {
        var announced = false
        while !Task.isCancelled {
            let watchdog = Task {
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                if !Task.isCancelled { socket.cancel() }
            }
            do {
                try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                    socket.sendPing { error in
                        if let error { reply.resume(throwing: error) }
                        else { reply.resume(returning: ()) }
                    }
                }
            } catch { watchdog.cancel(); socket.cancel(); return }
            watchdog.cancel()
            guard !Task.isCancelled else { return }
            if !announced { announced = true; ready() }
            do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
        }
    }

    @available(macOS 12.0, *)
    static func stream(contact: BookContact, ready: @escaping @Sendable () -> Void,
                       receive: @escaping @Sendable (BookEvent, String) -> Void) async throws {
        try Task.checkCancellation()
        guard valid(contact) else { throw Failure.invalid }
        let url = try endpoint(BookRelay.topic(secret: contact.secret), socket: true)
        let client = session(socket: true)
        let socket = client.webSocketTask(with: url)
        socket.maximumMessageSize = maxWire
        defer { client.invalidateAndCancel() }
        do {
            try await withTaskCancellationHandler(operation: {
                try Task.checkCancellation()
                socket.resume()
                let heartbeat = Task { await pulse(socket, ready: ready) }
                defer { heartbeat.cancel(); socket.cancel() }
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    try Task.checkCancellation()
                    let wire: String
                    switch message {
                    case .string(let value): wire = value
                    case .data(let data):
                        guard data.count <= maxWire, let value = String(data: data, encoding: .utf8)
                        else { continue }
                        wire = value
                    @unknown default: continue
                    }
                    guard let event = decode(wire, contact: contact, now: bookNow()) else { continue }
                    try Task.checkCancellation()
                    receive(event, wire)
                }
            }, onCancel: { socket.cancel(); client.invalidateAndCancel() })
        } catch {
            try Task.checkCancellation()
            throw Failure.unavailable
        }
        try Task.checkCancellation()
        throw Failure.unavailable
    }
}
#endif
