#if canImport(CryptoKit)
import Foundation
import XCTest
@testable import Hunter

/// Uses a test-only key and transcript. No URLSession is created.
final class BookRelayTests: XCTestCase {
    private func fixture() throws -> [String: String] {
        let url = Bundle(for: BookRelayTests.self).url(forResource: "BookFixture", withExtension: "txt")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("BookFixture.txt")
        let input = try String(contentsOf: url, encoding: .utf8)
        return Dictionary(uniqueKeysWithValues: input.split(whereSeparator: { $0.isNewline }).map {
            let pair = $0.split(separator: "=", maxSplits: 1)
            return (String(pair[0]), String(pair[1]))
        })
    }

    private let t: Int64 = 1_800_000_000

    private func event(_ kind: String = "text", _ text: String = "Кофе?", until: Int64 = 0,
                       outgoing: Bool = true) -> BookEvent {
        BookEvent(id: "ea6c169a-d59a-4f4f-ad83-e0676d4a948e", kind: kind, text: text,
                  at: t, until: until, outgoing: outgoing)
    }

    func testIndependentFixtureAndExpectedSender() throws {
        let f = try fixture()
        let secret = f["secret"]!, sender = f["sender"]!, sample = f["envelope"]!
        let topic = try BookRelay.topic(secret: secret)
        XCTAssertEqual(topic, f["topic"])
        XCTAssertEqual(topic.count, 64)
        let received = try XCTUnwrap(BookRelay.open(secret: secret, peer: sender, envelope: sample, now: t))
        XCTAssertEqual(received.text, String(data: Data(base64Encoded: f["text64"]!)!, encoding: .utf8))
        XCTAssertEqual(received.id, f["id"])
        XCTAssertFalse(received.outgoing)
        XCTAssertNil(try BookRelay.open(secret: secret, peer: f["peer"]!, envelope: sample, now: t))
        XCTAssertNil(try BookRelay.open(secret: secret, peer: sender, envelope: sample, now: t - 301))
        let unrelated = Data(repeating: 7, count: 32).base64EncodedString()
        XCTAssertNil(try BookRelay.open(secret: unrelated, peer: sender, envelope: sample, now: t))
        XCTAssertThrowsError(try BookRelay.topic(secret: String(secret.dropLast())))
    }

    func testTamperedAndOversizedEnvelopes() throws {
        let f = try fixture()
        let secret = f["secret"]!, sender = f["sender"]!, sample = f["envelope"]!
        let bytes = Data(base64Encoded: String(sample.dropFirst(4)))!
        for i in [0, 12, bytes.count - 1] {
            var changed = bytes
            changed[i] ^= 1
            let body = "wh1." + changed.base64EncodedString()
            XCTAssertNil(try BookRelay.open(secret: secret, peer: sender, envelope: body, now: t))
        }
        for body in ["", "wh1.", "wh1." + String(repeating: "a", count: 4096),
                     sample + "\n", "wh2." + String(sample.dropFirst(4))] {
            XCTAssertNil(try BookRelay.open(secret: secret, peer: sender, envelope: body, now: t))
        }
    }

    func testFreshNoncesAndUTF16Boundaries() throws {
        let f = try fixture()
        let secret = f["secret"]!, sender = f["sender"]!
        for item in [event(), event("text", String(repeating: "👋", count: 256)),
                     event("text", "{\"msg\": [1]}\r\n\t☕"), event("clear", ""),
                     event("place", String(repeating: "Я", count: 80), until: t + 3600)] {
            let one = try BookRelay.seal(secret: secret, sender: sender, event: item)
            let two = try BookRelay.seal(secret: secret, sender: sender, event: item)
            XCTAssertNotEqual(one.prefix(20), two.prefix(20))
            XCTAssertTrue(one.hasPrefix("wh1.") && one.utf8.count <= 4096)
            let incoming = try XCTUnwrap(BookRelay.open(secret: secret, peer: sender, envelope: one, now: t))
            XCTAssertEqual(incoming.text, item.text)
            XCTAssertEqual(incoming.kind, item.kind)
            XCTAssertFalse(incoming.outgoing)
            if item.kind == "place" {
                XCTAssertNil(try BookRelay.open(secret: secret, peer: sender, envelope: one, now: t + 3600))
            }
        }
    }

    func testInvalidShapesNeverGetSealed() throws {
        let f = try fixture()
        let secret = f["secret"]!, sender = f["sender"]!
        for item in [event("text", ""), event("text", "  "), event("text", String(repeating: "a", count: 513)),
                     event("text", "\u{202e}abc"), event("text", "a\u{0}"), event(outgoing: false),
                     event("unknown"), event("clear"), event(until: t + 1),
                     event("place", "Москва", until: t + 3601), event("place", "A\nB", until: t + 3600),
                     event("place", String(repeating: "A", count: 81), until: t + 3600)] {
            XCTAssertThrowsError(try BookRelay.seal(secret: secret, sender: sender, event: item))
        }
        XCTAssertThrowsError(try BookRelay.seal(secret: secret, sender: sender.uppercased(), event: event()))
    }

    func testPollAcceptsOnlyUniqueAuthenticatedMessagesForExpectedPeerAndTopic() throws {
        let f = try fixture()
        let secret = f["secret"]!, peer = f["sender"]!, sample = f["envelope"]!
        func line(_ value: String, _ topic: String? = nil, type: String = "message") throws -> String {
            let obj = ["event": type, "topic": topic ?? f["topic"]!, "message": value]
            return String(decoding: try JSONEncoder().encode(obj), as: UTF8.self)
        }
        let own = try BookRelay.seal(secret: secret, sender: f["peer"]!, event: event())
        let unrelated = try ["not-json", line(own), line(sample, type: "open"),
                             line(sample, "other"), line(String(sample.dropLast(4)))].joined(separator: "\n")
        XCTAssertTrue(try BookRelay.decodePoll(secret: secret, peer: peer, data: Data(unrelated.utf8), now: t).isEmpty)
        let poll = try [unrelated, line(sample), line(sample), ""].joined(separator: "\n")
        let events = try BookRelay.decodePoll(secret: secret, peer: peer, data: Data(poll.utf8), now: t)
        XCTAssertEqual(events.map(\.id), [f["id"]!])
        XCTAssertThrowsError(try BookRelay.decodePoll(secret: secret, peer: peer,
                                                       data: Data(count: 2 * 1024 * 1024 + 1), now: t))
    }
}
#endif
