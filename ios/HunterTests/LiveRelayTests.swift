#if canImport(CryptoKit)
import Foundation
import XCTest
@testable import Hunter

/// Synthetic stream records only. No network request or real location is used.
final class LiveRelayTests: XCTestCase {
    private let t: Int64 = 1_800_000_000
    private var f: [String: String] = [:]
    private var first: BookContact!

    override func setUpWithError() throws {
        let url = Bundle(for: LiveRelayTests.self).url(forResource: "BookFixture", withExtension: "txt")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("BookFixture.txt")
        let input = try String(contentsOf: url, encoding: .utf8)
        f = Dictionary(uniqueKeysWithValues: input.split(whereSeparator: { $0.isNewline }).map {
            let pair = $0.split(separator: "=", maxSplits: 1)
            return (String(pair[0]), String(pair[1]))
        })
        first = contact(f["sender"]!, f["secret"]!)
    }

    private func contact(_ peer: String, _ secret: String) -> BookContact {
        BookContact(peer: peer, selfId: f["peer"]!, name: "Test", topic: "Test", at: t,
                    secret: secret, events: [], since: t)
    }

    private func line(_ value: String? = nil, address: String? = nil, event: String = "message") throws -> Data {
        try JSONEncoder().encode(["event": event, "topic": address ?? f["liveTopic"]!,
                                  "message": value ?? f["liveEnvelope"]!])
    }

    func testIndependentVectorAndChatIsolation() throws {
        let secret = try LiveRelay.liveSecret(first.secret)
        let topic = try BookRelay.topic(secret: secret)
        XCTAssertEqual(secret, f["liveSecret"])
        XCTAssertEqual(topic, f["liveTopic"])
        XCTAssertNotEqual(topic, try BookRelay.topic(secret: first.secret))
        XCTAssertNil(try BookRelay.open(secret: first.secret, peer: first.peer, envelope: f["liveEnvelope"]!, now: t))
        let inbox = try LiveRelay.Inbox([first])
        XCTAssertEqual(topic, inbox.topics)
        XCTAssertNil(inbox.consume(try line(f["envelope"]), now: t))
        let (peer, update) = try XCTUnwrap(inbox.consume(try line(), now: t))
        XCTAssertEqual(peer, first.peer)
        XCTAssertEqual(update.text, f["liveText"])
        XCTAssertEqual(update.id, f["id"])
        XCTAssertFalse(update.outgoing)
        XCTAssertTrue(inbox.opened)
        XCTAssertNil(inbox.consume(try line(), now: t))
    }

    func testStrictExpiryAndFutureSkew() throws {
        for now in [t - 5, t, t + 49] {
            let inbox = try LiveRelay.Inbox([first])
            XCTAssertNil(inbox.consume(try line(), now: t - 6))
            XCTAssertNil(inbox.consume(try line(), now: t + 50))
            XCTAssertNil(inbox.consume(try line(), now: Int64.max))
            XCTAssertFalse(inbox.opened)
            XCTAssertNotNil(inbox.consume(try line(), now: now))
        }
    }

    func testExactTopicAndAuthenticatedSenderEvenAfterOpen() throws {
        let other = contact(String(repeating: "c", count: 64), Data(repeating: 7, count: 32).base64EncodedString())
        let inbox = try LiveRelay.Inbox([first, other])
        let firstTopic = f["liveTopic"]!
        let secondTopic = try BookRelay.topic(secret: LiveRelay.liveSecret(other.secret))
        let secret = try LiveRelay.liveSecret(first.secret)
        XCTAssertNil(inbox.consume(try line("", address: firstTopic, event: "open"), now: t))
        XCTAssertNil(inbox.consume(try line("", address: firstTopic + "," + firstTopic, event: "open"), now: t))
        XCTAssertFalse(inbox.opened)
        let reversed = inbox.topics.components(separatedBy: ",").reversed().joined(separator: ",")
        XCTAssertNil(inbox.consume(try line("", address: reversed, event: "open"), now: t))
        XCTAssertTrue(inbox.opened)
        let stop = BookEvent(id: UUID().uuidString.lowercased(), kind: "text", text: "S1|\(t * 1000)",
                             at: t, until: 0, outgoing: true)
        let own = try BookRelay.seal(secret: secret, sender: first.selfId, event: stop)
        let unrelated = try BookRelay.seal(secret: secret, sender: other.peer, event: stop)
        let wrongKind = try BookRelay.seal(secret: secret, sender: first.peer,
            event: BookEvent(id: stop.id, kind: "clear", text: "", at: t, until: 0, outgoing: true))
        let invalid = try [Data("not-json".utf8), Data(count: 8193), line(address: secondTopic),
                           line(address: inbox.topics), line(event: "keepalive"), line(own),
                           line(unrelated), line(wrongKind), line(String(f["liveEnvelope"]!.dropLast(4)))]
        for bad in invalid { XCTAssertNil(inbox.consume(bad, now: t)) }
        for person in [first!, other] {
            let key = try LiveRelay.liveSecret(person.secret)
            let body = try BookRelay.seal(secret: key, sender: person.peer, event: stop)
            let message = try line(body, address: BookRelay.topic(secret: key))
            let (peer, event) = try XCTUnwrap(inbox.consume(message, now: t))
            XCTAssertEqual(peer, person.peer)
            XCTAssertEqual(event.text, stop.text)
            XCTAssertFalse(event.outgoing)
            XCTAssertNil(inbox.consume(message, now: t))
        }
    }

    func testLimitSubscriptionsAndRejectAmbiguousKeys() throws {
        let ten = (1...10).map {
            contact(String(repeating: String($0, radix: 16), count: 64),
                    Data(repeating: UInt8($0), count: 32).base64EncodedString())
        }
        let inbox = try LiveRelay.Inbox(ten)
        XCTAssertEqual(inbox.topics.components(separatedBy: ",").count, 10)
        XCTAssertThrowsError(try LiveRelay.Inbox([]))
        XCTAssertThrowsError(try LiveRelay.Inbox(ten + [first]))
        XCTAssertThrowsError(try LiveRelay.Inbox([first, first]))
        XCTAssertThrowsError(try LiveRelay.Inbox([contact(first.selfId, first.secret)]))
        XCTAssertThrowsError(try LiveRelay.Inbox([contact(first.peer, "bad")]))
        XCTAssertThrowsError(try LiveRelay.Inbox([first, contact(ten[0].peer, first.secret)]))
    }
}
#endif
