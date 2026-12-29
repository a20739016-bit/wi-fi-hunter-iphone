import XCTest
@testable import Hunter

final class RequestReviewTests: XCTestCase {
    private let now: Int64 = 29474280
    private func source(_ text: String = "кофе", _ category: String = "social", _ action: String = "together") -> Card { Card(category: category, action: action, topic: text, createdAtMinutes: now, utcOffsetMinutes: 180) }
    private func draft(_ card: Card) -> RequestDraft {
        var d = RequestDraft.prepare(card)
        if d.timeMode == "unresolved" { d.timeMode = "unspecified" }
        if d.budgetMode == "unresolved" { d.budgetMode = "unspecified" }
        d.reviewed = true; d.allowGeneralMaster = true; return d
    }
    private func approved(_ card: Card) -> Card { draft(card).confirm(now: now)! }
    func testUnsupportedConditionsAndIntentShownInReview() {
        let rental = draft(source("аренда велосипеда", "goods", "need")); XCTAssertTrue(rental.recognitionNote.contains("Аренда")); XCTAssertNil(rental.confirm(now: now))
        let intent = draft(source("куплю пауэрбанк", "goods", "offer")); XCTAssertTrue(intent.recognitionNote.contains("намерению")); XCTAssertNil(intent.confirm(now: now))
    }
    func testRecognizedMaster() {
        var d = RequestDraft.prepare(source("нужен мастер сегодня до 1000 рублей", "services", "need"))
        XCTAssertEqual(d.topicId, "master"); XCTAssertEqual(d.startText, "2026-01-15 09:00"); XCTAssertEqual(d.endText, "2026-01-16 00:00")
        XCTAssertEqual(d.budgetMode, "max"); XCTAssertEqual(d.maximum, "1000"); XCTAssertNil(d.confirm(now: now))
        XCTAssertTrue(d.questions(now: now).contains { $0.contains("специальность") })
        d.reviewed = true; d.allowGeneralMaster = true; XCTAssertNotNil(d.confirm(now: now))
    }
    func testMissingFieldsAndAcknowledgement() {
        var d = RequestDraft.prepare(source()); XCTAssertNil(d.confirm(now: now))
        d.reviewed = true; XCTAssertNil(d.confirm(now: now))
        XCTAssertTrue(d.questions(now: now).contains { $0.contains("Когда") }); XCTAssertTrue(d.questions(now: now).contains { $0.contains("бюджет") })
        d.timeMode = "unspecified"; d.budgetMode = "unspecified"; XCTAssertNotNil(d.confirm(now: now))
        d.reviewed = false; XCTAssertNil(d.confirm(now: now))
    }
    func testNegativeOnlyAndContradiction() {
        var d = draft(source("не хочу кофе")); XCTAssertEqual(d.topicId, ""); XCTAssertTrue(d.exclusions.contains("coffee")); XCTAssertNil(d.confirm(now: now))
        d.topicId = "coffee"; XCTAssertNil(d.confirm(now: now))
        d.topicId = "tea"; XCTAssertEqual(d.confirm(now: now)!.matching(approved(source("кафе"))).status, "no_match")
    }
    func testBadDatesAndExpiredReview() {
        for (start, end) in [("2026-02-30 10:00", "2026-03-01 11:00"), ("2026-01-15 15:00", "2026-01-15 14:00"), ("2026-01-15 14:00", "2026-01-15 14:00")] {
            var d = draft(source()); d.timeMode = "window"; d.startText = start; d.endText = end; XCTAssertNil(d.confirm(now: now))
        }
        let d = draft(source("кофе сегодня в 09:00")); XCTAssertNotNil(d.confirm(now: now)); XCTAssertNil(d.confirm(now: now + 1))
    }
    func testDecimalAmounts() {
        XCTAssertEqual(RequestDraft.amount("1 000,01"), 100001); XCTAssertEqual(RequestDraft.amount("1\u{00a0}000,01"), 100001)
        for value in ["-1", "1.001", "NaN", "1e3", "1000000000", ""] { XCTAssertNil(RequestDraft.amount(value)) }
    }
    func testBudgetModesAndInvalidRange() {
        var d = draft(source()); d.minimum = "800"; d.maximum = "1000"
        let cases: [(String, Int64, Int64)] = [("free", 0, 0), ("exact", 80000, 80000), ("max", 0, 100000), ("min", 80000, ConfirmedRequest.inf), ("range", 80000, 100000)]
        for (mode, lo, hi) in cases { d.budgetMode = mode; let v = d.confirm(now: now)!.confirmed!; XCTAssertEqual(v.minKopecks, lo); XCTAssertEqual(v.maxKopecks, hi) }
        d.budgetMode = "range"; d.minimum = "1500"; XCTAssertNil(d.confirm(now: now))
    }
    func testManualBudgetSurvivesWire() throws {
        var d = draft(source("мастер сегодня до 1000 рублей", "services", "need")); d.maximum = "1500"
        let a = try JSONDecoder().decode(Card.self, from: JSONEncoder().encode(d.confirm(now: now)!))
        let b = approved(source("мастер сегодня 1200 рублей", "services", "offer"))
        XCTAssertEqual(a.confirmed?.maxKopecks, 150000); XCTAssertTrue(a.matches(b))
        d.maximum = "1000"; XCTAssertFalse(d.confirm(now: now)!.matches(b))
    }
    func testManualTopicAndTime() {
        var d = draft(source("кофе сегодня")); d.startText = "2026-01-16 14:00"; d.endText = "2026-01-16 16:00"
        XCTAssertTrue(d.confirm(now: now)!.matches(approved(source("кафе завтра с 14 до 16"))))
        XCTAssertFalse(d.confirm(now: now)!.matches(approved(source("кафе сегодня"))))
        d.topicId = "tea"; d.timeMode = "unspecified"; XCTAssertTrue(d.confirm(now: now)!.matches(approved(source("чай"))))
    }
    func testUnspecifiedAndAny() {
        var d = draft(source()); let b = approved(source("кафе сегодня"))
        XCTAssertEqual(d.confirm(now: now)!.matching(b).status, "clarify")
        d.timeMode = "any"; XCTAssertTrue(d.confirm(now: now)!.matches(b))
        d.timeMode = "unspecified"; d.startText = "garbage"; d.minimum = "garbage"
        XCTAssertNil(d.confirm(now: now)!.confirmed?.timeStart); XCTAssertNil(d.confirm(now: now)!.confirmed?.minKopecks)
    }
    func testCustomTopicsAndExclusionBypass() {
        var d = draft(source("оригами")); d.topicId = "custom"; d.customTopic = "оригами"
        let a = d.confirm(now: now)!; XCTAssertTrue(a.matches(a))
        d.customTopic = "керамика"; XCTAssertFalse(a.matches(d.confirm(now: now)!))
        d.customTopic = "кофе"; XCTAssertNil(d.confirm(now: now))
    }
    func testInvalidRemoteAndFractionalTimestamp() throws {
        let good = approved(source()).confirmed!
        var bad = good; bad.currency = "USD"; XCTAssertFalse(bad.issues("social").isEmpty)
        bad = good; bad.exclusions = ["tea", "tea"]; XCTAssertFalse(bad.issues("social").isEmpty)
        bad = good; bad.exclusions = ["master"]; XCTAssertFalse(bad.issues("social").isEmpty)
        bad = good; bad.timeStart = now; XCTAssertFalse(bad.issues("social").isEmpty)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as! [String: Any]
        object["timeStart"] = 123.5
        XCTAssertThrowsError(try JSONDecoder().decode(ConfirmedRequest.self, from: JSONSerialization.data(withJSONObject: object)))
    }
    func testUnconfirmedAndExpiredCannotPublish() {
        var packets: [Data] = []
        let a = Session(local: source(), clock: { 0 }, wallClock: { self.now }, output: { packets.append($0) }); a.start(); XCTAssertTrue(packets.isEmpty)
        let b = Session(local: approved(source("кофе сегодня в 09:00")), clock: { 0 }, wallClock: { self.now + 1 }, output: { packets.append($0) }); b.start(); XCTAssertTrue(packets.isEmpty)
    }
    func testRemoteUnconfirmedAndLegacyCannotInvite() throws {
        var packets: [Data] = []
        let a = Session(local: approved(source()), clock: { 0 }, wallClock: { self.now }, output: { packets.append($0) }); a.start(); packets.removeAll()
        a.receive(try JSONEncoder().encode(Wire(type: "CARD", card: source()))); a.invite()
        XCTAssertFalse(a.matches); XCTAssertTrue(packets.isEmpty); XCTAssertTrue(a.matchExplanation.contains("подтвердить"))
        let old = Card(category: "social", action: "together", topic: "кофе", matcherVersion: 2, createdAtMinutes: now, utcOffsetMinutes: 180)
        XCTAssertEqual(approved(source()).matching(old).status, "clarify")
    }
    func testEditedFieldsAcrossAllCategoriesRequireConsent() throws {
        for (category, id, action) in [("social", "tea", "together"), ("services", "computer_repair", "need"), ("goods", "powerbank", "need"), ("work", "courier", "need"), ("activities", "running", "together")] {
            var d = draft(source("свободный запрос", category, action)); d.topicId = id; d.timeMode = "any"; d.budgetMode = "free"
            let ac = try JSONDecoder().decode(Card.self, from: JSONEncoder().encode(d.confirm(now: now)!))
            let bc = Card(category: category, action: action == "need" ? "offer" : action, topic: ac.topic, createdAtMinutes: now, utcOffsetMinutes: 180, confirmed: ac.confirmed)
            var ab: [Data] = []; var ba: [Data] = []
            let a = Session(local: ac, clock: { 0 }, wallClock: { self.now }, output: { ab.append($0) })
            let b = Session(local: bc, clock: { 0 }, wallClock: { self.now }, output: { ba.append($0) })
            func pump() { var n = 0; while !ab.isEmpty || !ba.isEmpty { n += 1; precondition(n < 100); while !ab.isEmpty { b.receive(ab.removeFirst()) }; while !ba.isEmpty { a.receive(ba.removeFirst()) } } }
            a.start(); b.start(); pump(); XCTAssertTrue(a.matches); XCTAssertNil(a.chatId)
            a.invite(); pump(); XCTAssertNil(a.chatId); b.respond(true); pump(); a.send("Проверка"); pump(); XCTAssertEqual(a.lines.first?.status, "Доставлено")
        }
    }

    func testCustomPublicationByteLimitBeforeConfirmation() {
        var d = draft(source("астрономия"))
        d.topicId = "custom"; d.timeMode = "any"
        d.customTopic = String(repeating: "я", count: 37)
        XCTAssertNil(d.confirm(now: now))
        XCTAssertTrue(d.questions(now: now).contains { $0.contains("73 байта") })
        d.customTopic = String(repeating: "я", count: 36) + "a"
        XCTAssertNotNil(d.confirm(now: now))
        d.customTopic = String(repeating: "a", count: 73)
        XCTAssertNotNil(d.confirm(now: now))
        d.customTopic += "a"
        XCTAssertNil(d.confirm(now: now))
    }
}
