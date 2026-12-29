import XCTest
@testable import Hunter

final class SearchResultsTests: XCTestCase {
    private let now: Int64 = 29474280
    func testSameRoleHintRequiresFreshCardsWithTheSameIntent() throws {
        for (category, topic) in [("services", "photo"), ("goods", "bicycle"), ("work", "developer")] {
            func request(_ action: String) -> Card {
                let fields = ConfirmedRequest(topicId: topic, timeMode: "any", budgetMode: "unspecified")
                return Card(category: category, action: action, topic: fields.summary(category, offset: 0),
                            createdAtMinutes: now, utcOffsetMinutes: 0, confirmed: fields)
            }
            for role in ["need", "offer"] {
                let me = request(role), other = request(role == "need" ? "offer" : "need")
                let entries = SearchResults()
                let same = try PublicPreview.create(me, now: now, nonce: 1).encode(now: now)
                XCTAssertTrue(entries.advertised("a", data: same, now: now, local: me))
                let only = DashboardSnapshot(entries.people, local: me, now: now)
                XCTAssertEqual(only.nearby, 1)
                XCTAssertTrue(only.matches.isEmpty)
                XCTAssertTrue(only.sameRoleHint?.contains(RequestGuide.role(category, other.action)) == true)
                XCTAssertNil(DashboardSnapshot(entries.people, local: me, now: now+15).sameRoleHint)
                let different = try PublicPreview.create(other, now: now, nonce: 2).encode(now: now)
                XCTAssertTrue(entries.advertised("b", data: different, now: now, local: me))
                XCTAssertNil(DashboardSnapshot(entries.people, local: me, now: now).sameRoleHint)
                XCTAssertEqual(entries.ordered(local: me, now: now, all: true).map { $0.id }, ["b", "a"])
                XCTAssertFalse(entries.canRequest("a", local: me, now: now))
            }
        }
        let check = Card.bluetoothPairCheck(now: now)
        XCTAssertNil(MatchReport.sameRoleHint(check, check))
    }
    private func card(_ text: String, _ category: String = "services", _ action: String = "need") -> Card {
        var d = RequestDraft.prepare(Card(category: category, action: action, topic: text, createdAtMinutes: now, utcOffsetMinutes: 180))
        if d.timeMode == "unresolved" { d.timeMode = "unspecified" }
        if d.budgetMode == "unresolved" { d.budgetMode = "unspecified" }
        d.reviewed = true; d.allowGeneralMaster = true; return d.confirm(now: now)!
    }
    func testCompatibleAndMultipleFailures() {
        let a = card("мастер сегодня до 1000 рублей")
        let ok = MatchReport.compare(a, card("мастер сегодня 800 рублей", "services", "offer"), now: now)
        XCTAssertTrue(ok.overall.matched); XCTAssertTrue(ok.topic.matched); XCTAssertTrue(ok.time.matched); XCTAssertTrue(ok.budget.matched)
        let bad = MatchReport.compare(a, card("мастер завтра 1200 рублей", "services", "offer"), now: now)
        XCTAssertTrue(bad.topic.matched); XCTAssertEqual(bad.time.status, "no_match"); XCTAssertEqual(bad.budget.status, "no_match")
        let all = MatchReport.compare(card("ремонт ноутбука сегодня до 1000 рублей"), card("убираю квартиру завтра 1200 рублей", "services", "offer"), now: now)
        XCTAssertEqual(all.topic.status, "no_match"); XCTAssertEqual(all.time.status, "no_match"); XCTAssertEqual(all.budget.status, "no_match")
    }
    func testMissingAndUnspecified() {
        let missing = MatchReport.compare(card("мастер сегодня до 1000 рублей"), card("мастер", "services", "offer"), now: now)
        XCTAssertEqual(missing.time.status, "clarify"); XCTAssertEqual(missing.budget.status, "clarify")
        let neutral = MatchReport.compare(card("кофе", "social", "together"), card("кафе", "social", "together"), now: now)
        XCTAssertTrue(neutral.overall.matched); XCTAssertEqual(neutral.time.status, "unspecified"); XCTAssertEqual(neutral.budget.status, "unspecified")
    }
    func testUnitsAndPartialRange() {
        let units = MatchReport.compare(card("мастер до 1000 рублей за час"), card("мастер 800 рублей за задачу", "services", "offer"), now: now)
        XCTAssertEqual(units.budget.status, "clarify")
        let partial = MatchReport.compare(card("мастер до 1000 рублей"), card("мастер от 800 до 1200 рублей", "services", "offer"), now: now)
        XCTAssertEqual(partial.budget.status, "clarify"); XCTAssertTrue(partial.budget.reason.contains("окончательная"))
    }
    func testExpiredTimeAndExclusions() {
        let a = card("кофе сегодня в 09:00", "social", "together")
        XCTAssertTrue(MatchReport.compare(a, a, now: now).time.matched)
        XCTAssertEqual(MatchReport.compare(a, a, now: now + 1).time.status, "no_match")
        let r = MatchReport.compare(card("хочу чай, не хочу кофе", "social", "together"), card("кофе", "social", "together"), now: now)
        XCTAssertEqual(r.topic.status, "no_match"); XCTAssertTrue(r.topic.reason.contains("исключена"))
    }
    func testWrongRolesAndUnconfirmed() {
        let a = card("мастер 800 рублей")
        let r = MatchReport.compare(a, a, now: now)
        XCTAssertFalse(r.overall.matched); XCTAssertFalse(r.topic.matched); XCTAssertEqual(r.budget.status, "clarify")
        let raw = Card(category: "services", action: "offer", topic: "мастер", createdAtMinutes: now, utcOffsetMinutes: 180)
        XCTAssertEqual(MatchReport.compare(a, raw, now: now).overall.status, "clarify")
        let old = Card(category: "services", action: "offer", topic: a.topic, matcherVersion: 2, createdAtMinutes: now, utcOffsetMinutes: 180, confirmed: a.confirmed)
        XCTAssertEqual(MatchReport.compare(a, old, now: now).topic.status, "clarify")
    }
    func testReportPreservesInputsAndMatchesAcrossCategories() {
        for (category, left, right) in [("social", "кофе", "кафе"), ("services", "сломался ноутбук", "ремонтирую компьютеры"), ("goods", "куплю пауэрбанк", "продам внешний аккумулятор"), ("work", "нужен курьер", "развожу посылки"), ("activities", "хочу побегать", "пробежка")] {
            let joint = ["social", "activities"].contains(category)
            let a = card(left, category, joint ? "together" : "need"), b = card(right, category, joint ? "together" : "offer")
            let original = a
            let r = MatchReport.compare(a, b, now: now)
            XCTAssertEqual(r.overall.status, a.matching(b, nowMinutes: now).status); XCTAssertTrue(r.overall.matched); XCTAssertEqual(a, original)
        }
    }
    func testListDeduplicationCapAndClear() {
        let s = SearchResults(); for i in 0..<60 { s.found("\(i)") }; XCTAssertEqual(s.people.count, 50)
        s.found("0"); XCTAssertEqual(s.people.count, 50); s.clear(); XCTAssertTrue(s.people.isEmpty)
        s.found("b"); XCTAssertEqual(s.people.first?.title, "Участник 1")
    }
    func testTransportStateAndHistoricalResults() {
        let s = SearchResults(); s.found("a"); s.received("a", card: card("мастер"), now: now); XCTAssertNil(s.people.first?.card)
        s.lost("a"); XCTAssertEqual(s.people.first?.state, "offline")
        s.connecting("a"); s.lost("a"); XCTAssertEqual(s.people.first?.state, "connecting")
        s.connected("a"); s.lost("a"); XCTAssertEqual(s.people.first?.state, "connected")
        s.received("a", card: card("мастер"), now: now); s.found("b"); s.stop()
        XCTAssertEqual(s.people.count, 2); XCTAssertTrue(s.people.allSatisfy { $0.state == "offline" }); XCTAssertNotNil(s.people.first?.card)
        s.found("a"); XCTAssertEqual(s.people.first?.state, "discovered"); s.connecting("a"); XCTAssertNil(s.people.first?.card); XCTAssertNil(s.people.first?.receivedAt)
    }
    func testInvitationButtonState() throws {
        var elapsed: TimeInterval = 0
        let c = card("кофе", "social", "together")
        let s = Session(local: c, clock: { elapsed }, wallClock: { self.now }, output: { _ in })
        s.start(); XCTAssertFalse(s.canInvite)
        s.receive(try JSONEncoder().encode(Wire(type: "CARD", card: c))); XCTAssertTrue(s.canInvite)
        s.invite(); XCTAssertFalse(s.canInvite); XCTAssertTrue(s.invitationBlockReason.contains("отправлено"))
        elapsed = 121; s.tick(); XCTAssertTrue(s.canInvite); elapsed = 901; s.tick(); XCTAssertFalse(s.canInvite)
        s.close(); XCTAssertFalse(s.canInvite)
    }

    func testTurnoverAndDuplicate() throws {
        let s = SearchResults(), c = card("кофе", "social", "together")
        let bytes = try PublicPreview.create(c, now: now).encode(now: now)
        for n in 1...50 { XCTAssertTrue(s.advertised("p\(n)", data: bytes, now: now)); s.lost("p\(n)") }
        for _ in 1...2 { XCTAssertTrue(s.advertised("p51", data: bytes, now: now, local: c)) }
        XCTAssertEqual(s.people.last?.title, "Участник 51")
        XCTAssertEqual(Set(s.people.map { $0.title }).count, 50)
        XCTAssertEqual(s.ordered(local: c, now: now).count, 1)
    }
    func testPinnedAndFullList() throws {
        let s = SearchResults(), c = card("кофе", "social", "together")
        let bytes = try PublicPreview.create(c, now: now).encode(now: now)
        let other = try PublicPreview.create(card("чай","social","together"), now: now).encode(now: now)
        for n in 1...50 { s.advertised("p\(n)", data: n <= 3 ? other : bytes, now: now) }
        s.connecting("p1"); s.connecting("p2"); s.connected("p2")
        XCTAssertFalse(s.advertised("bad", data: other, now: now, local: c))
        XCTAssertTrue(s.advertised("yes", data: bytes, now: now, local: c))
        XCTAssertFalse(s.advertised("full", data: bytes, now: now, local: c))
        let fresh = try PublicPreview.create(c, now: now+15).encode(now: now+15)
        XCTAssertTrue(s.advertised("later", data: fresh, now: now+15, local: c))
        XCTAssertEqual(s.people.prefix(2).map { $0.state }, ["connecting","connected"])
        XCTAssertFalse(s.people.contains { $0.id == "p3" })
    }

    func testHideByPublication() throws {
        let s = SearchResults(), c = card("кофе", "social", "together")
        let bytes = try PublicPreview.create(c, now: now, nonce: 1).encode(now: now)
        s.advertised("a", data: bytes, now: now); XCTAssertTrue(s.hide("a", now: now))
        s.clear(); XCTAssertFalse(s.advertised("b", data: bytes, now: now))
        let replacement = try PublicPreview.create(c, now: now, nonce: 2).encode(now: now)
        XCTAssertTrue(s.advertised("b", data: replacement, now: now))
        s.connecting("b"); XCTAssertFalse(s.hide("b", now: now))
        XCTAssertFalse(s.hidden(1, now: now + 15))
    }
}
