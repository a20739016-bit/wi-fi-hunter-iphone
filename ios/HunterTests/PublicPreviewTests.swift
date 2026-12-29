import XCTest
@testable import Hunter

final class PublicPreviewTests: XCTestCase {
    let now: Int64 = 29474280

    func testPairCheckIsExactlyTheSharedCustomTopic() throws {
        let test = Card.bluetoothPairCheck(now: now, offset: 180)
        XCTAssertTrue(test.valid)
        XCTAssertEqual(test.category, "social")
        XCTAssertEqual(test.action, "together")
        XCTAssertEqual(test.confirmed, ConfirmedRequest(topicId: "custom", customTopic: "Проверка связи",
                                                        timeMode: "any", budgetMode: "unspecified"))
        let bytes = try PublicPreview.create(test, now: now, nonce: 42).encode(now: now)
        XCTAssertEqual(bytes.count, 85)
        XCTAssertEqual(bytes.map { String(format: "%02x", $0) }.joined(),
                       "4e483038030000ff01c1bde800b401c1bdf7000000000000002a01000000000000000000ffffffffffffffffffffffffffffffff00000000001bd09fd180d0bed0b2d0b5d180d0bad0b020d181d0b2d18fd0b7d0b8")
        XCTAssertEqual(PublicPreview.decode(bytes, now: now)?.card, test)
        XCTAssertNil(PublicPreview.decode(bytes, now: now + 15))
    }

    func testPairCheckNeedsRealPreviewAndSeparateConsent() throws {
        let local = Card.bluetoothPairCheck(now: now, offset: -300)
        let remote = Card.bluetoothPairCheck(now: now, offset: 180)
        let preview = PublicPreview.create(remote, now: now, nonce: 42)
        let results = SearchResults()
        XCTAssertTrue(results.ordered(local: local, now: now).isEmpty)
        XCTAssertTrue(results.advertised("peer", data: try preview.encode(now: now), now: now, local: local))
        XCTAssertEqual(results.ordered(local: local, now: now).map { $0.id }, ["peer"])
        XCTAssertTrue(results.canRequest("peer", local: local, now: now))
        XCTAssertFalse(results.canRequest("peer", local: card(), now: now))
        XCTAssertNil(results.people.first?.card)
        let consent = ConnectionConsent(local: local, preview: preview, clock: { 0 }, wall: { self.now })
        XCTAssertFalse(consent.canEstablish())
        consent.reject()
        XCTAssertFalse(consent.approve())
        XCTAssertFalse(consent.canEstablish())
    }

    func testRetryAfterClockCorrectionStillValidatesEachCard() throws {
        let data = try PublicPreview.create(card(), now: now, nonce: 42).encode(now: now)
        let future = PublicPreview.inspect(data, now: now - 2)
        XCTAssertNil(future.preview)
        XCTAssertTrue(future.retryAfterFreshSignal)
        XCTAssertNotNil(PublicPreview.inspect(data, now: now - 1).preview)
        let stale = PublicPreview.inspect(data, now: now + 15)
        XCTAssertNil(stale.preview)
        XCTAssertTrue(stale.retryAfterFreshSignal)
        XCTAssertFalse(PublicPreview.inspect(Data(data.prefix(10)), now: now).retryAfterFreshSignal)
    }
    func card(_ topic: String = "coffee") -> Card {
        let r = ConfirmedRequest(topicId: topic, timeMode: "unspecified", budgetMode: "unspecified")
        return Card(category: "social", action: "together", topic: r.summary("social", offset: 180), createdAtMinutes: now, utcOffsetMinutes: 180, confirmed: r)
    }
    func testGoldenAndRoundTrip() throws {
        let data = try PublicPreview.create(card(), now: now, nonce: 42).encode(now: now)
        XCTAssertEqual(data.map { String(format: "%02x", $0) }.joined(), "4e4830380300000001c1bde800b401c1bdf7000000000000002a00000000000000000000ffffffffffffffffffffffffffffffff000000000000")
        XCTAssertEqual(PublicPreview.decode(data, now: now)?.card, card())
    }
    func testExpiredAndMalformed() throws {
        let data = try PublicPreview.create(card(), now: now).encode(now: now)
        XCTAssertNil(PublicPreview.decode(data, now: now + 15))
        XCTAssertNil(PublicPreview.decode(Data("Hunter iPhone".utf8), now: now))
        XCTAssertNil(PublicPreview.decode(data + Data([0]), now: now))
    }
    func testResultsBeforeConnection() throws {
        let r = SearchResults()
        XCTAssertTrue(r.advertised("a", data: try PublicPreview.create(card(), now: now).encode(now: now), now: now))
        XCTAssertNil(r.people.first?.card)
        XCTAssertEqual(r.ordered(local: card(), now: now).count, 1)
        XCTAssertTrue(r.canRequest("a", local: card(), now: now))
        XCTAssertEqual(r.ordered(local: card("tea"), now: now).count, 0)
        XCTAssertEqual(PeerTextFilter.filter(r.people, query: "кофе").count, 1)
    }
    func testConsentRequiredAndTimeout() {
        var elapsed: TimeInterval = 0
        let consent = ConnectionConsent(local: card(), preview: PublicPreview.create(card(), now: now), clock: { elapsed }, wall: { self.now })
        XCTAssertFalse(consent.canEstablish()); XCTAssertTrue(consent.approve()); XCTAssertTrue(consent.canEstablish())
        elapsed = 120; XCTAssertFalse(consent.canEstablish())
    }
    func testDeferredOnlyOnePromptAndNoApprovalOnWake() throws {
        let p = PublicPreview.create(card(), now: now)
        var q = DeferredStreetProposal()
        var time: TimeInterval = 10
        let c = ConnectionConsent(local: card(), preview: p, clock: { time }, wall: { self.now })
        XCTAssertTrue(q.offer("first", request: c))
        XCTAssertFalse(q.offer("second", request: ConnectionConsent(local: card(), preview: p, wall: { self.now })))
        XCTAssertNil(q.take("second", current: p, eligible: true))
        XCTAssertEqual(q.id, "first")
        time += 119
        let resumed = try XCTUnwrap(q.take("first", current: p, eligible: true))
        XCTAssertTrue(resumed === c)
        XCTAssertFalse(resumed.canEstablish())
        XCTAssertNil(q.take("first", current: p, eligible: true))
        XCTAssertTrue(resumed.approve())
        time += 1
        XCTAssertFalse(resumed.canEstablish())
    }

    func testDeferredExpiresDuringSleepWithPausedUptime() {
        let p = PublicPreview.create(card(), now: now)
        var q = DeferredStreetProposal()
        var wall: TimeInterval = 300
        let c = ConnectionConsent(local: card(), preview: p, clock: { 0 }, wall: { self.now }, seconds: { wall })
        XCTAssertTrue(q.offer("a", request: c))
        wall += 120
        XCTAssertTrue(q.expired)
        XCTAssertNil(q.take("a", current: p, eligible: true))
        XCTAssertNil(q.id)
        XCTAssertFalse(c.approve())
    }

    func testDeferredClearedOnStopLossReplacementOrMismatch() {
        let p = PublicPreview.create(card(), now: now, nonce: 1)
        let changed = PublicPreview.create(card(), now: now, nonce: 2)
        var q = DeferredStreetProposal()
        XCTAssertFalse(q.offer("a", request: ConnectionConsent(local: card("tea"), preview: p, wall: { self.now })))
        let stopped = ConnectionConsent(local: card(), preview: p, wall: { self.now })
        XCTAssertTrue(q.offer("a", request: stopped))
        q.clear()
        XCTAssertFalse(stopped.approve())
        for (current, eligible) in [(nil as PublicPreview?, true), (changed, true), (p, false)] {
            let c = ConnectionConsent(local: card(), preview: p, wall: { self.now })
            XCTAssertTrue(q.offer("a", request: c))
            XCTAssertNil(q.take("a", current: current, eligible: eligible))
            XCTAssertNil(q.id)
            XCTAssertFalse(c.approve())
        }
    }

    func testDeferredRechecksCardOnWake() {
        var q = DeferredStreetProposal()
        let p = PublicPreview.create(card(), now: now)
        var minute = now + 14
        XCTAssertTrue(q.offer("a", request: ConnectionConsent(local: card(), preview: p, wall: { minute })))
        minute += 1
        XCTAssertTrue(q.expired)
        XCTAssertNil(q.take("a", current: p, eligible: true))
    }
    func testRejectionAndMismatchCannotApprove() {
        let p = PublicPreview.create(card(), now: now)
        let rejected = ConnectionConsent(local: card(), preview: p, wall: { self.now }); rejected.reject(); XCTAssertFalse(rejected.approve())
        XCTAssertFalse(ConnectionConsent(local: card("tea"), preview: p, wall: { self.now }).approve())
    }
    func testChangedCardClosesSession() throws {
        let s = Session(local: card(), clock: { 0 }, wallClock: { self.now }, expectedRemote: card()) { _ in }
        s.start(); s.receive(try JSONEncoder().encode(Wire(type: "CARD", card: card("tea"))))
        XCTAssertFalse(s.canInvite); XCTAssertNil(s.remote); XCTAssertTrue(s.notice.hasPrefix("Карточка изменилась"))
    }

    func testGameAndDurationConditions() throws {
        func game(_ platform: String, _ mode: String, _ duration: Int, shift: Int64 = 0) -> Card {
            let r = ConfirmedRequest(topicId: "pubg", timeMode: "window", timeStart: now+shift, timeEnd: now+shift+60, budgetMode: "unspecified", details: MatchDetails(feature: platform, mode: mode, minutes: duration))
            return Card(category: "activities", action: "together", topic: r.summary("activities", offset: 180), createdAtMinutes: now, utcOffsetMinutes: 180, confirmed: r)
        }
        let pc = game("ПК","дуэт",45)
        XCTAssertEqual(pc.matching(game("пк","Дуэт",30),nowMinutes: now).status,"match")
        XCTAssertEqual(pc.matching(game("Xbox","дуэт",45),nowMinutes: now).status,"no_match")
        XCTAssertEqual(pc.matching(game("ПК","соло",45),nowMinutes: now).status,"no_match")
        XCTAssertEqual(pc.matching(game("","дуэт",45),nowMinutes: now).status,"clarify")
        XCTAssertEqual(MatchReport.compare(pc,game("ПК","дуэт",45,shift: 20),now: now).time.status,"no_match")
        var data = try PublicPreview.create(pc,now: now).encode(now: now)
        XCTAssertEqual(data[3],57)
        XCTAssertEqual(PublicPreview.decode(data,now: now)?.card,pc)
        XCTAssertNil(PublicPreview.decode(data.dropLast(),now: now))
        data[3] = 56
        XCTAssertNil(PublicPreview.decode(data,now: now))
    }

    func testSecondIntervalSurvivesFirstExpiration() throws {
        func make(_ r: ConfirmedRequest) -> Card {
            Card(category: "social", action: "together", topic: r.summary("social",offset: 180), createdAtMinutes: now, utcOffsetMinutes: 180, confirmed: r)
        }
        let r = ConfirmedRequest(topicId: "coffee", timeMode: "window", timeStart: now, timeEnd: now+5, budgetMode: "unspecified", laterStart: now+30, laterEnd: now+50)
        let local = make(r)
        let remote = make(ConfirmedRequest(topicId: "coffee", timeMode: "window", timeStart: now+32, timeEnd: now+40, budgetMode: "unspecified"))
        let wire = try PublicPreview.create(local,now: now).encode(now: now)
        XCTAssertEqual(PublicPreview.decode(wire, now: now+6)?.card, local)
        XCTAssertTrue(local.matching(remote,nowMinutes: now+6).matched)
        XCTAssertTrue(MatchReport.compare(remote,local,now: now+6).time.matched)
        XCTAssertFalse(local.matching(remote,nowMinutes: now+41).matched)
        var bad = r; bad.laterStart = now+2; XCTAssertFalse(make(bad).valid)
        XCTAssertNil(PublicPreview.decode(wire.dropLast(),now: now))
    }

    func testStructuredRejectionReasons() throws {
        let data = try PublicPreview.create(card(), now: now, nonce: 42).encode(now: now)
        XCTAssertNil(PublicPreview.inspect(data, now: now).problem)
        XCTAssertEqual(PublicPreview.inspect(Data(), now: now).problem, .size)
        XCTAssertEqual(PublicPreview.inspect(data, now: now + 15).problem, .expired)
        XCTAssertEqual(PublicPreview.inspect(data, now: now - 2).problem, .clock)
        var bad = data; bad[0] = 0
        XCTAssertEqual(PublicPreview.inspect(bad, now: now).problem, .format)
        bad = data; bad[4] = 2
        XCTAssertEqual(PublicPreview.inspect(bad, now: now).problem, .version)
        bad = data; bad[5] = 127
        XCTAssertEqual(PublicPreview.inspect(bad, now: now).problem, .fields)
    }
    func testUtf8AndExpiredAvailabilityReasons() throws {
        let r = ConfirmedRequest(topicId: "custom", customTopic: "a", timeMode: "any", budgetMode: "unspecified")
        let c = Card(category: "social", action: "together", topic: "a", createdAtMinutes: now, confirmed: r)
        var data = try PublicPreview.create(c, now: now).encode(now: now)
        data[58] = 255
        XCTAssertEqual(PublicPreview.inspect(data, now: now).problem, .utf8)
        let timed = ConfirmedRequest(topicId: "coffee", timeMode: "window", timeStart: now, timeEnd: now + 1, budgetMode: "unspecified")
        let t = Card(category: "social", action: "together", topic: "кофе", createdAtMinutes: now, confirmed: timed)
        let raw = try PublicPreview.create(t, now: now).encode(now: now)
        XCTAssertEqual(PublicPreview.inspect(raw, now: now + 1).problem, .availability)
    }
}
