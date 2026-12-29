import XCTest
@testable import Hunter

final class DualSearchTests: XCTestCase {
    let now: Int64 = 29474280
    private func coffee(_ mode: String = "В кафе", delay: Int64 = 0) -> Card {
        let r = ConfirmedRequest(topicId: "coffee", timeMode: "window", timeStart: now+delay,
            timeEnd: now+delay+60, budgetMode: "unspecified", details: MatchDetails(feature: "", mode: mode, minutes: 0))
        return Card(category: "social", action: "together", topic: r.summary("social",offset: 0),
                    createdAtMinutes: now, utcOffsetMinutes: 0, confirmed: r)
    }
    private func person(_ n: Int64, _ c: Card) -> SearchPerson {
        SearchPerson(id: String(n), title: "Участник \(n)", preview: .create(c,now: now,nonce: n))
    }
    func testRadarOrderAndTies() {
        let me = coffee(), loose = coffee(RequestGuide.any)
        let people = [person(1,me), person(2,loose), person(3,loose), person(4,me),
                      person(5,coffee("На прогулке")), person(6,coffee(delay:120))]
        let levels = ["2": -70, "3": -59, "4": -70, "5": -30, "6": -32]
        let data = DashboardSnapshot(people, local: me, now: now, signal: { levels[$0.id] ?? -200 })
        XCTAssertEqual(data.nearby,6)
        XCTAssertEqual(data.matches.map { $0.id },["3","4","2","1"])
        XCTAssertEqual(data.infos["3"]?.percent,85)
        XCTAssertEqual(data.infos["3"]?.distance,"≈ 1 м")
        XCTAssertEqual(data.infos["4"]?.distance,"≈ 3 м")
        XCTAssertEqual(data.infos["1"]?.percent,100)
        XCTAssertEqual(data.infos["1"]?.distance,"Нет замера")
        XCTAssertEqual(data.infos["3"],radarInfo(loose,person(1,me),now,-59))
        XCTAssertEqual(data.infos.count,4)
    }
    func testRadioExpiryDoesNotRemoveFreshMatch() {
        let me = coffee(), s = SearchSignal()
        var p = person(9,me)
        func info(_ t: Double) -> RadarInfo? { radarInfo(me,p,now,s.score(9,t)) }
        for i in 1...2 { s.record(SearchSignal.name(9),-59,Double(i)) }
        XCTAssertEqual(info(2)?.distance,"Нет замера")
        s.record(SearchSignal.name(9),-99,3)
        XCTAssertEqual(info(3)?.distance,"≈ 1 м")
        XCTAssertEqual(info(10)?.distance,"Нет замера")
        XCTAssertEqual(info(10)?.percent,100)
        XCTAssertNil(radarInfo(me,p,now+15,-40))
        p.state = "offline"
        XCTAssertNil(radarInfo(me,p,now,-50))
    }
    func testRadarPriceAndRoleAreHardRequirements() {
        func bike(_ buy: Bool,_ limit: Int64) -> Card {
            let r = ConfirmedRequest(topicId: "bicycle",timeMode: "any",budgetMode: buy ? "max" : "exact",
                minKopecks: buy ? 0 : limit,maxKopecks: limit,details: MatchDetails(feature: "", mode: "Городской",minutes: 0))
            return Card(category: "goods",action: buy ? "need" : "offer",topic: r.summary("goods",offset: 0),
                        createdAtMinutes: now,utcOffsetMinutes: 0,confirmed: r)
        }
        let a = bike(true,1500000), b = bike(false,1350000)
        let m = radarInfo(a,person(1,b),now,-59)
        XCTAssertEqual(m?.percent,100)
        XCTAssertTrue(m?.detail.contains("Цена 25/25") == true)
        XCTAssertEqual(m,radarInfo(b,person(2,a),now,-59))
        XCTAssertNil(radarInfo(a,person(3,bike(false,2000000)),now,-35))
        XCTAssertNil(radarInfo(a,person(4,a),now,-35))
    }
    func preview(_ nonce: Int64, _ topic: String = "coffee") -> PublicPreview {
        let query = ConfirmedRequest(topicId: topic, timeMode: "any", budgetMode: "unspecified")
        let card = Card(category: "social", action: "together", topic: query.summary("social", offset: 0),
                        createdAtMinutes: now, utcOffsetMinutes: 0, confirmed: query)
        return .create(card, now: now, nonce: nonce)
    }
    func started(_ nonce: Int64) -> DualSearch {
        let run = DualSearch(nonce: nonce)
        run.started(.discovery); run.started(.publication)
        return run
    }
    func testHalfStartedOrStoppedRadioCannotConnect() {
        let run = DualSearch(nonce: 5)
        run.started(.publication); run.started(.publication)
        XCTAssertFalse(run.available)
        XCTAssertFalse(run.receive("b", preview(9)))
        run.stop(); run.started(.discovery)
        XCTAssertFalse(run.ready)
        XCTAssertNil(run.reserve("b", preview(9)))
    }
    func testCrossedRequestsAndFreshConsent() throws {
        let a = started(-5), b = started(9)
        let av = preview(-5), bv = preview(9)
        XCTAssertEqual(a.reserve("b", bv), 0)
        XCTAssertEqual(b.reserve("a", av), 1500)
        XCTAssertTrue(a.beginSend("b"))
        XCTAssertFalse(b.receive("other", av))
        XCTAssertFalse(b.receive("a", preview(-5,"tea")))
        XCTAssertTrue(b.receive("a", av))
        XCTAssertFalse(b.beginSend("a"))
        XCTAssertTrue(b.beginVerification("a"))
        XCTAssertFalse(b.beginVerification("a"))
        XCTAssertTrue(a.beginVerification("b"))
        let consent = ConnectionConsent(local: av.card, preview: bv, wall: { self.now })
        XCTAssertFalse(consent.canEstablish())
        XCTAssertTrue(consent.approve())
        consent.reject()
        XCTAssertFalse(consent.canEstablish())
    }
    func testSoleHigherNonceCallerAndStopDuringDelay() {
        let a = started(9)
        XCTAssertNil(a.reserve("self", preview(9)))
        XCTAssertNotNil(a.reserve("b", preview(-5)))
        XCTAssertTrue(a.beginSend("b"))
        XCTAssertFalse(a.beginSend("b"))
        let b = started(9)
        XCTAssertNotNil(b.reserve("c", preview(3)))
        b.stop()
        XCTAssertFalse(b.beginSend("c"))
    }
    func testDashboardCountsFreshUniqueVisibleCards() throws {
        let r = SearchResults(), me = preview(1).card
        for (id, v) in [("b",preview(2)), ("dup",preview(2)), ("c",preview(3,"tea"))] {
            XCTAssertTrue(r.advertised(id, data: try v.encode(now: now), now: now))
        }
        let first = DashboardSnapshot(r.people, local: me, now: now)
        XCTAssertEqual(first.nearby, 2); XCTAssertEqual(first.matches.count, 1)
        XCTAssertTrue(r.hide("b", now: now))
        XCTAssertEqual(DashboardSnapshot(r.people, local: me, now: now).matches.count, 0)
        XCTAssertEqual(DashboardSnapshot(r.people, local: me, now: now+15).nearby, 0)
        r.lost("c")
        XCTAssertEqual(DashboardSnapshot(r.people, local: me, now: now).nearby, 0)
    }
}
