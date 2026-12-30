import Foundation
import XCTest
@testable import Hunter

/// Synthetic contacts and clocks only. No service is contacted by these tests.
final class LiveWatchTests: XCTestCase {
    private let t: Int64 = 1_800_000_000_000
    private let up: Int64 = 10_000

    private func incoming(_ signal: WatchSignal, _ ms: Int64? = nil) -> BookEvent {
        let e = signal.event(ms ?? t)
        return BookEvent(id: e.id, kind: e.kind, text: e.text, at: e.at, until: e.until, outgoing: false)
    }

    private func contact(_ i: Int, key: Int? = nil, events: [BookEvent] = []) -> BookContact {
        let secret = Data(repeating: UInt8(key ?? i), count: 32).base64EncodedString()
        return BookContact(peer: String(repeating: String(i, radix: 16), count: 64),
                           selfId: String(repeating: "f", count: 64), name: "Test", topic: "Test",
                           at: t/1000, secret: secret, events: events, since: t/1000)
    }

    func testOnlyCanonicalFreshControlsMayAffectInterest() {
        for s in [WatchSignal.W1, WatchSignal.H1] {
            let e = incoming(s)
            let prefix = s.rawValue
            XCTAssertEqual(e.text, "\(prefix)|\(t)")
            XCTAssertEqual(s.read(e, t - 5000), t)
            XCTAssertEqual(s.read(e, t + 49999), t)
            XCTAssertNil(s.read(e, t - 5001))
            XCTAssertNil(s.read(e, t + 50000))
            XCTAssertNil(s.read(s.event(t), t))
            func changed(_ text: String, kind: String = "text", offset: Int64 = 0, until: Int64 = 0) -> BookEvent {
                BookEvent(id: e.id, kind: kind, text: text, at: e.at + offset, until: until, outgoing: false)
            }
            for bad in [changed(e.text, kind: "place"), changed(e.text, offset: 1), changed(e.text, until: 1),
                        changed("\(prefix)|+\(t)"), changed("\(prefix)|0\(t)"), changed("\(prefix)|\(t)|1"),
                        changed("L1|\(t)"), changed("S1|\(t)"), changed("\(prefix)|\(t)\n"),
                        changed("\(prefix)|" + String(repeating: "9", count: 40))] {
                XCTAssertNil(s.read(bad, t))
            }
        }
        XCTAssertFalse(WatchGate().accept(incoming(.H1), t, up))
        XCTAssertFalse(WatchGate().answer(incoming(.W1), t, up))
    }

    #if canImport(CryptoKit)
    func testEncryptedHelloAndResponseDoNotBecomeLocations() throws {
        let c = contact(1)
        let secret = try LiveRelay.liveSecret(c.secret)
        let topic = try BookRelay.topic(secret: secret)
        let inbox = try LiveRelay.Inbox([c])
        func deliver(_ signal: WatchSignal) throws -> BookEvent {
            let box = try BookRelay.seal(secret: secret, sender: c.peer, event: signal.event(t))
            let line = try JSONEncoder().encode(["event": "message", "message": box, "topic": topic])
            let (peer, e) = try XCTUnwrap(inbox.consume(line, now: t/1000))
            XCTAssertEqual(peer, c.peer)
            XCTAssertNil(inbox.consume(line, now: t/1000))
            var track = LiveTrack()
            XCTAssertFalse(track.accept(e, t, up))
            return e
        }
        let gate = WatchGate()
        XCTAssertTrue(gate.answer(try deliver(.H1), t, up))
        XCTAssertFalse(gate.wanted(t, up))
        XCTAssertTrue(gate.accept(try deliver(.W1), t, up))
        XCTAssertTrue(gate.wanted(t, up))
    }
    #endif

    func testFullDayOfRenewalsAnd3456FreshPositionsThenStop() throws {
        func received(_ e: BookEvent) -> BookEvent {
            BookEvent(id: e.id, kind: e.kind, text: e.text, at: e.at, until: e.until, outgoing: false)
        }
        let day: Int64 = 86_400_000
        let lease = LiveLease(start: t, uptime: up, continuous: true)
        let gate = WatchGate()
        var track = LiveTrack()
        var requests = 0, positions = 0
        XCTAssertFalse(gate.wanted(t, up))
        for dt in stride(from: Int64(0), to: day, by: 5_000) {
            let now = t + dt, elapsed = up + dt
            if dt % 120_000 == 0 {
                XCTAssertTrue(gate.accept(incoming(.W1, now), now, elapsed))
                requests += 1
            }
            guard dt % 25_000 == 0 else { continue }
            XCTAssertTrue(gate.wanted(now, elapsed))
            let fix = MapFix(latitude: 12.0 + Double(dt) / 1e9, longitude: -64, accuracy: 9, measured: now)
            let update = try XCTUnwrap(LivePosition.location(fix, now, lease, elapsed))
            XCTAssertTrue(track.accept(received(update), now, elapsed))
            XCTAssertEqual(track.spot(now, elapsed)?.at, now / 1000)
            positions += 1
        }
        XCTAssertEqual(requests, 720)
        XCTAssertEqual(positions, 3456)
        let end = t + day, elapsed = up + day
        XCTAssertTrue(lease.active(end, elapsed))
        XCTAssertTrue(gate.wanted(end, elapsed))
        XCTAssertNotNil(track.spot(end, elapsed))
        let stale = MapFix(latitude: 12, longitude: -64, accuracy: 9, measured: end - 25_001)
        XCTAssertNil(LivePosition.location(stale, end, lease, elapsed))
        // A fresh packet already in transit must not restore a stopped position.
        let fresh = MapFix(latitude: 12, longitude: -64, accuracy: 9, measured: end)
        let delayed = try XCTUnwrap(LivePosition.location(fresh, end, lease, elapsed))
        gate.clearInterest()
        XCTAssertFalse(gate.wanted(end + 1, elapsed + 1))
        XCTAssertTrue(track.accept(received(LivePosition.stop(end + 1)), end + 1, elapsed + 1))
        XCTAssertFalse(track.accept(received(delayed), end + 2, elapsed + 2))
        XCTAssertNil(track.spot(end + 2, elapsed + 2))
    }

    func testNoCoordinatesBeforeRequestAndReplaysCannotExtendInterest() {
        let gate = WatchGate()
        let e = incoming(.W1)
        XCTAssertFalse(gate.wanted(t, up))
        XCTAssertTrue(gate.accept(e, t, up))
        XCTAssertFalse(gate.accept(incoming(.W1, t - 1), t, up))
        XCTAssertFalse(gate.accept(e, t + 40_000, up + 40_000))
        XCTAssertTrue(gate.wanted(t + 179_999, up + 179_999))
        XCTAssertFalse(gate.wanted(t + 180_000, up))
        XCTAssertFalse(gate.wanted(t, up))
        XCTAssertTrue(gate.accept(incoming(.W1, t + 1), t + 1, up))
        XCTAssertFalse(gate.wanted(t + 1, up + 180_000))
        XCTAssertTrue(gate.accept(incoming(.W1, t + 2), t + 2, up))
        XCTAssertFalse(gate.wanted(t - 5000, up))
    }

    func testRenewalAt120SecondsAndBoundedLifetimeForDelayedRequests() {
        let gate = WatchGate()
        XCTAssertTrue(gate.accept(incoming(.W1), t + 40_000, up))
        let next = t + 120_000
        XCTAssertTrue(gate.accept(incoming(.W1, next), next, up + 80_000))
        XCTAssertTrue(gate.wanted(next + 179_999, up + 259_999))
        XCTAssertFalse(gate.wanted(next + 180_000, up + 260_000))
        let delayed = WatchGate()
        XCTAssertTrue(delayed.accept(incoming(.W1), t + 40_000, up))
        XCTAssertFalse(delayed.wanted(t + 40_000, up + 140_000))
    }

    func testRapidReconnectsAndHelloFloodsAreThrottled() {
        let gate = WatchGate()
        XCTAssertEqual(gate.announcementDelay(up), 0)
        XCTAssertEqual(gate.announcementDelay(up + 1), 9999)
        XCTAssertEqual(gate.announcementDelay(up + 10_000), 0)
        XCTAssertTrue(gate.sendHello(t, up))
        XCTAssertFalse(gate.sendHello(t, up + 89_999))
        XCTAssertTrue(gate.sendHello(t, up + 90_000))
        XCTAssertTrue(gate.accept(incoming(.W1), t, up + 90_000))
        XCTAssertFalse(gate.sendHello(t, up + 180_000))
        let viewer = WatchGate()
        XCTAssertEqual(viewer.announcementDelay(up), 0)
        XCTAssertTrue(viewer.answer(incoming(.H1), t, up))
        let flood = incoming(.H1, t + 1)
        XCTAssertFalse(viewer.answer(flood, t + 1, up + 1))
        XCTAssertFalse(viewer.answer(flood, t + 30_000, up + 30_000))
        XCTAssertTrue(viewer.answer(incoming(.H1, t + 2), t + 30_000, up + 30_000))
    }

    func testSelectionKeepsUnchangedPeersAndDropsRemovedOrRekeyedPeers() throws {
        let list = WatchList(3)
        let a = contact(1), b = contact(2)
        let w = incoming(.W1)
        XCTAssertNil(list.gate(a.peer))
        XCTAssertTrue(list.select([contact(1, events: [w])], up))
        XCTAssertTrue(try XCTUnwrap(list.people[a.peer]).events.isEmpty)
        XCTAssertTrue(try XCTUnwrap(list.gate(a.peer)).accept(w, t, up))
        XCTAssertTrue(list.select([a, b], up))
        XCTAssertFalse(list.select([b, a], up))
        XCTAssertFalse(try XCTUnwrap(list.gate(b.peer)).wanted(t, up))
        XCTAssertTrue(try XCTUnwrap(list.gate(a.peer)).wanted(t, up))
        XCTAssertTrue(list.select([], up))
        XCTAssertNil(list.gate(a.peer))
        XCTAssertTrue(list.select([a], up))
        let gate = try XCTUnwrap(list.gate(a.peer))
        XCTAssertFalse(gate.wanted(t, up))
        XCTAssertFalse(gate.accept(w, t, up))
        XCTAssertTrue(gate.accept(incoming(.W1, t + 1), t + 1, up))
        XCTAssertTrue(list.select([contact(1, key: 2)], up))
        XCTAssertFalse(try XCTUnwrap(list.gate(a.peer)).wanted(t + 1, up))
        XCTAssertTrue(list.select((1...4).map { contact($0) }, up))
        XCTAssertTrue(list.people.isEmpty)
        let viewer = WatchList(10)
        XCTAssertTrue(viewer.select((1...10).map { contact($0) }, up))
        XCTAssertTrue(viewer.select((1...11).map { contact($0) }, up))
        XCTAssertTrue(viewer.people.isEmpty)
    }
}
