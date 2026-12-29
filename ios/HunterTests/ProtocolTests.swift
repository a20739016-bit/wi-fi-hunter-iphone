import XCTest
@testable import Hunter

final class ProtocolTests: XCTestCase {
    final class PairSession {
        var now: TimeInterval = 1
        var searchLive = true
        var ab: [Data] = []; var ba: [Data] = []
        lazy var a = fixtureSession(local: Card(category: "social", action: "together", topic: "кофе"), clock: { self.now }, searchIsLive: { self.searchLive }, output: { self.ab.append($0) })
        lazy var b = fixtureSession(local: Card(category: "social", action: "together", topic: "кофе"), clock: { self.now }, searchIsLive: { self.searchLive }, output: { self.ba.append($0) })
        init() { a.start(); b.start(); pump() }
        func pump() {
            var n = 0
            while !ab.isEmpty || !ba.isEmpty {
                n += 1; precondition(n < 100)
                while !ab.isEmpty { b.receive(ab.removeFirst()) }
                while !ba.isEmpty { a.receive(ba.removeFirst()) }
            }
        }
        func open() { a.invite(); pump(); b.respond(true); pump() }
        func direct(_ writes: StreetWriteProgress) {
            a.captureBLECompletion = { writes.capture() }
            a.bleWriteProgress = { writes.completed }
        }
    }
    func testResumeAfterLostAckRetainsChatDraftAndOriginalMessageID() throws {
        let p = PairSession()
        p.open(); p.direct(StreetWriteProgress())
        let chat = try XCTUnwrap(p.a.chatId)
        XCTAssertTrue(p.a.send("Доставить один раз"))
        p.b.receive(p.ab.removeFirst())
        let oldAck = p.ba.removeFirst()
        let id = try XCTUnwrap(p.a.lines.first?.id)
        p.a.draft = "Черновик"
        p.a.pauseBle(); p.a.pauseBle(); p.b.pauseBle()
        p.a.receive(oldAck)
        XCTAssertFalse(p.a.canSend)
        XCTAssertFalse(p.a.canRetry(id))
        XCTAssertFalse(p.a.send("Рано"))
        p.now += 35; p.a.tick(); p.b.tick()
        XCTAssertTrue(p.ab.isEmpty && p.ba.isEmpty)
        p.a.resumeBle(); p.b.resumeBle(); p.a.resumeBle()
        XCTAssertEqual(p.ab.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(Wire.self, from: XCTUnwrap(p.ab.first)).id, id)
        p.pump()
        XCTAssertEqual(p.a.chatId, chat)
        XCTAssertEqual(p.b.chatId, chat)
        XCTAssertEqual(p.a.draft, "Черновик")
        XCTAssertEqual(p.b.lines.map(\.id), [id])
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
        XCTAssertEqual(p.a.lines.first?.attempts, 2)
    }

    func testResumeReplacesOldWriteFenceAndMaintainsOrder() throws {
        let p = PairSession(), old = StreetWriteProgress(), new = StreetWriteProgress()
        p.open(); p.direct(old)
        old.enqueue()
        XCTAssertTrue(p.a.send("Один"))
        XCTAssertTrue(p.a.send("Два"))
        p.ab.removeAll()
        p.a.pauseBle()
        new.enqueue()
        p.direct(new)
        p.a.resumeBle()
        let ids = try p.ab.map { try JSONDecoder().decode(Wire.self, from: $0).id }
        XCTAssertEqual(ids, p.a.lines.map(\.id))
        old.advance(); p.now += 15; p.a.tick()
        p.now += 15; p.a.tick()
        XCTAssertEqual(p.ab.count, 2)
        new.advance(); p.a.tick()
        p.pump()
        XCTAssertEqual(p.b.lines.map(\.id), ids)
        XCTAssertEqual(p.a.lines.map(\.status), ["Доставлено","Доставлено"])
    }

    func testRepeatedLossCannotResetAttemptsOrReplayExhaustedMessages() throws {
        let p = PairSession()
        p.open(); p.direct(StreetWriteProgress())
        XCTAssertTrue(p.a.send("Без ответа"))
        let id = try XCTUnwrap(p.a.lines.first?.id)
        for _ in 1...4 { p.a.pauseBle(); p.a.resumeBle() }
        XCTAssertEqual(p.ab.count, 3)
        XCTAssertEqual(p.a.lines.first?.status, "Нет подтверждения")
        XCTAssertTrue(p.a.retryMessage(id))
        XCTAssertEqual(p.a.lines.first?.attempts, 4)
        p.pump()
        XCTAssertEqual(p.b.lines.map(\.id), [id])
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
    }

    func testResumedInviteHonorsRemainingTimeWithoutOpeningChat() throws {
        let p = PairSession()
        p.a.invite()
        let original = try XCTUnwrap(p.a.outgoing)
        p.ab.removeAll()
        p.a.pauseBle(); p.b.pauseBle()
        p.now += 119
        XCTAssertFalse(p.b.canInvite)
        p.b.invite()
        XCTAssertNil(p.b.outgoing)
        p.a.resumeBle(); p.b.resumeBle()
        let packets = try p.ab.map { try JSONDecoder().decode(Wire.self, from: $0) }
        XCTAssertEqual(packets.first { $0.type == "INVITE" }?.remainingMs, 1000)
        p.pump()
        XCTAssertEqual(p.b.incoming, original)
        XCTAssertNil(p.a.chatId)
        XCTAssertNil(p.b.chatId)
        p.now += 1
        p.b.respond(true); p.a.tick(); p.pump()
        XCTAssertNil(p.a.outgoing)
        XCTAssertNil(p.b.incoming)
        XCTAssertNil(p.a.chatId)
        XCTAssertNil(p.b.chatId)
    }

    func testResumePreservesOnlyExplicitAnswersAndLiveInvitations() {
        for accept in [false, true] {
            let p = PairSession()
            p.a.invite(); p.pump()
            p.b.pauseBle(); p.b.respond(true)
            XCTAssertNotNil(p.b.incoming)
            XCTAssertNil(p.b.chatId)
            p.b.resumeBle(); p.pump()
            p.b.respond(accept)
            p.ba.removeAll()
            p.a.pauseBle(); p.b.pauseBle()
            p.now += 8
            p.a.resumeBle(); p.b.resumeBle(); p.pump()
            XCTAssertNil(p.a.outgoing)
            XCTAssertEqual(p.a.canSend, accept)
            XCTAssertEqual(p.b.chatId, p.a.chatId)
        }
        let p = PairSession()
        p.a.invite(); p.pump()
        p.a.pauseBle(); p.b.pauseBle(); p.searchLive = false
        p.a.resumeBle(); p.b.resumeBle(); p.b.respond(true)
        XCTAssertTrue(p.ab.isEmpty && p.ba.isEmpty)
        XCTAssertNil(p.a.chatId)
        XCTAssertNil(p.b.chatId)
    }

    func testResumeCannotRestartClosedSession() {
        let p = PairSession()
        p.open()
        XCTAssertTrue(p.a.send("До закрытия"))
        p.ab.removeAll()
        p.a.pauseBle(); p.a.close(); p.a.resumeBle()
        p.now += 15; p.a.tick()
        XCTAssertTrue(p.ab.isEmpty)
        XCTAssertFalse(p.a.recovering)
        XCTAssertFalse(p.a.canSend)
        XCTAssertNil(p.a.chatId)
        XCTAssertTrue(p.a.lines.first?.status.contains("связь закрыта") == true)
    }

    func testAckAtDeadlineWinsOverRetryForBothTransports() throws {
        for direct in [true, false] {
            let p = PairSession()
            p.open()
            if direct { p.direct(StreetWriteProgress()) }
            XCTAssertTrue(p.a.send("точно в срок"))
            p.b.receive(try XCTUnwrap(p.ab.first))
            p.ab.removeAll()
            p.now += direct ? 12 : 3
            p.a.receive(try XCTUnwrap(p.ba.first))
            XCTAssertTrue(p.ab.isEmpty)
            XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
            XCTAssertEqual(p.a.lines.first?.attempts, 1)
        }
    }

    func testSlowBleQueueTracksEachTailAndProgressIndependently() throws {
        let p = PairSession(), writes = StreetWriteProgress()
        p.open(); p.direct(writes)
        writes.enqueue(); writes.enqueue()
        XCTAssertTrue(p.a.send("первое"))
        writes.enqueue()
        XCTAssertTrue(p.a.send("второе"))
        writes.enqueue() // Later RSSI or heartbeat must not extend either tail.
        p.now += 80; writes.advance(); p.a.tick()
        p.now += 80; writes.advance(); p.a.tick()
        XCTAssertEqual(p.ab.count, 2)
        XCTAssertEqual(p.a.lines.map(\.status), ["Ожидает подтверждения", "Ожидает подтверждения"])
        p.now += 11; p.a.tick()
        XCTAssertEqual(p.ab.count, 2)
        p.now += 1; p.a.tick()
        XCTAssertEqual(p.a.lines.map(\.attempts), [2, 1])
        let ids = try p.ab.map { try JSONDecoder().decode(Wire.self, from: $0).id }
        XCTAssertEqual(ids, [p.a.lines[0].id, p.a.lines[1].id, p.a.lines[0].id])
    }

    func testBleQueueStallRequiresDrainAndManualRetryWithNewTail() throws {
        let p = PairSession(), writes = StreetWriteProgress()
        p.open(); p.direct(writes)
        writes.enqueue()
        XCTAssertTrue(p.a.send("задержка"))
        let id = try XCTUnwrap(p.a.lines.first?.id)
        p.now += 90; p.a.tick()
        XCTAssertTrue(p.a.lines.first?.status.contains("Bluetooth") == true)
        XCTAssertFalse(p.a.retryMessage(id))
        writes.advance(); p.a.tick()
        p.now += 50; p.a.tick()
        XCTAssertEqual(p.ab.count, 1)
        XCTAssertTrue(p.a.canRetry(id))
        writes.enqueue()
        XCTAssertTrue(p.a.retryMessage(id))
        p.now += 25; p.a.tick()
        XCTAssertEqual(p.ab.count, 2)
        XCTAssertFalse(p.a.canRetry(id))
        writes.advance(); p.a.tick()
        p.pump()
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
        XCTAssertEqual(p.b.lines.count, 1)
    }

    func testLostBleAckRepeatsSameIdOnlyAfterWaitAndDeliversOneCopy() throws {
        let p = PairSession()
        p.open(); p.direct(StreetWriteProgress())
        XCTAssertTrue(p.a.send("одна копия"))
        p.b.receive(try XCTUnwrap(p.ab.first))
        p.ab.removeAll(); p.ba.removeAll()
        p.now += 11; p.a.tick()
        XCTAssertTrue(p.ab.isEmpty)
        p.now += 1; p.a.tick()
        XCTAssertEqual(p.ab.count, 1)
        p.pump()
        XCTAssertEqual(p.a.lines.first?.attempts, 2)
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
        XCTAssertEqual(p.b.lines.count, 1)
    }

    func testBleAckWindowAdaptsToLastUnambiguousRoundTrip() throws {
        let p = PairSession()
        p.open(); p.direct(StreetWriteProgress())
        func deliverAfter(_ seconds: TimeInterval) throws {
            XCTAssertTrue(p.a.send("измерение"))
            p.b.receive(try XCTUnwrap(p.ab.first))
            p.ab.removeAll()
            p.now += seconds; p.a.tick()
            XCTAssertTrue(p.ab.isEmpty)
            p.a.receive(try XCTUnwrap(p.ba.first))
            p.ba.removeAll()
        }
        try deliverAfter(8) // 2 × 8 + 1 = 17
        try deliverAfter(16) // clamped at 24
        XCTAssertTrue(p.a.send("потеря ACK"))
        p.now += 23; p.a.tick()
        XCTAssertEqual(p.ab.count, 1)
        p.now += 1; p.a.tick()
        XCTAssertEqual(p.ab.count, 2)
        p.pump()
        try deliverAfter(20) // ACK after retransmission could not shrink 24.
        try deliverAfter(1) // lower bound is 12
        XCTAssertTrue(p.a.send("минимум"))
        p.now += 11; p.a.tick()
        XCTAssertEqual(p.ab.count, 1)
        p.now += 1; p.a.tick()
        XCTAssertEqual(p.ab.count, 2)
    }

    func testBleRetryLimitLateAckAndCloseClearQueuedWork() {
        let p = PairSession(), writes = StreetWriteProgress()
        p.open(); p.direct(writes)
        XCTAssertTrue(p.a.send("без ответа"))
        for _ in 1...4 { p.now += 12; p.a.tick() }
        XCTAssertEqual(p.ab.count, 3)
        XCTAssertEqual(p.a.lines.first?.status, "Нет подтверждения")
        p.pump()
        XCTAssertEqual(p.b.lines.count, 1)
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
        writes.enqueue()
        XCTAssertTrue(p.a.send("перед закрытием"))
        p.a.close()
        writes.advance(); p.now += 120; p.a.tick()
        XCTAssertNil(p.a.captureBLECompletion)
        XCTAssertNil(p.a.bleWriteProgress)
        XCTAssertEqual(p.ab.count, 1)
        XCTAssertEqual(p.a.lines.last?.status, "Нет подтверждения — связь закрыта")
    }

    func testBleAckBeforeObservedDrainCancelsQueueWatch() {
        let p = PairSession(), writes = StreetWriteProgress()
        p.open(); p.direct(writes)
        writes.enqueue()
        XCTAssertTrue(p.a.send("быстрый ответ"))
        p.pump()
        p.now += 100; p.a.tick()
        writes.advance(); p.now += 20; p.a.tick()
        XCTAssertEqual(p.a.lines.first?.attempts, 1)
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
        XCTAssertTrue(p.ab.isEmpty)
    }
    func testInviteBeforeCardNeedsVerifiedMatchAndExplicitAcceptance() {
        var ab: [Data] = [], ba: [Data] = []
        let card = Card(category: "social", action: "together", topic: "кофе")
        let a = fixtureSession(local: card, clock: { 1 }) { ab.append($0) }
        let b = fixtureSession(local: card, clock: { 1 }) { ba.append($0) }
        a.start(); b.start(); a.receive(ba.removeFirst()); a.invite()
        let early = ab.removeLast()
        b.receive(early); b.respond(true)
        XCTAssertNil(b.incoming); XCTAssertNil(b.chatId); XCTAssertTrue(ba.isEmpty)
        b.receive(ab.removeFirst()); b.receive(early)
        XCTAssertEqual(b.incoming, a.outgoing); XCTAssertNil(b.chatId); XCTAssertTrue(ba.isEmpty)
        b.respond(true); a.receive(ba.removeFirst())
        XCTAssertNotNil(a.chatId); XCTAssertEqual(a.chatId, b.chatId)
    }
    func testEarlyInvitationKeepsOriginalDeadline() throws {
        var time: TimeInterval = 1
        let card = Card(category: "social", action: "together", topic: "кофе")
        let s = fixtureSession(local: card, clock: { time }) { _ in }
        s.start()
        let early = try JSONEncoder().encode(Wire(type: "INVITE", inviteId: "test"))
        s.receive(early)
        time += 119
        s.receive(try JSONEncoder().encode(Wire(type: "CARD", card: s.local)))
        XCTAssertEqual(s.incoming, "test")
        time += 1.1; s.respond(true); s.receive(early)
        XCTAssertNil(s.incoming); XCTAssertNil(s.chatId)
    }
    func testMismatchedCardDropsEarlyInvitation() throws {
        var packets: [Data] = []
        let s = fixtureSession(local: Card(category: "social", action: "together", topic: "кофе"), clock: { 1 }) { packets.append($0) }
        let other = fixtureSession(local: Card(category: "social", action: "together", topic: "чай"), clock: { 1 }) { s.receive($0) }
        s.start()
        s.receive(try JSONEncoder().encode(Wire(type: "INVITE", inviteId: "pending")))
        other.start(); s.respond(true)
        XCTAssertEqual(try JSONDecoder().decode(Wire.self, from: XCTUnwrap(packets.last)).type, "REJECT")
        XCTAssertNil(s.incoming); XCTAssertNil(s.chatId)
    }
    func testAcknowledgementMustBelongToOpenChat() throws {
        let p = PairSession()
        p.open()
        XCTAssertTrue(p.a.send("Привет ☕"))
        let id = try XCTUnwrap(p.a.lines.first?.id)
        for key in [nil, "old-session"] as [String?] {
            p.a.receive(try JSONEncoder().encode(Wire(type: "ACK", inviteId: key, replyTo: id)))
            XCTAssertEqual(p.a.lines.first?.status, "Ожидает подтверждения")
        }
        p.pump()
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
        XCTAssertEqual(p.b.lines.count, 1)
    }
    func testCrossedChatAndLateReceiptAfterDisconnect() throws {
        let p = PairSession()
        p.open()
        XCTAssertTrue(p.a.send("A ☕"))
        XCTAssertTrue(p.b.send("B 📱"))
        p.pump()
        for side in [p.a, p.b] {
            XCTAssertEqual(side.lines.map(\.status), ["Доставлено", "Получено"])
        }
        XCTAssertTrue(p.a.send("последнее"))
        p.b.receive(p.ab.removeFirst())
        p.a.close()
        p.pump()
        XCTAssertFalse(p.a.canSend)
        XCTAssertEqual(p.a.lines.last?.status, "Нет подтверждения — связь закрыта")
    }
    func testMatching() {
        for c in ["social", "activities", "goods", "services", "work"] {
            let joint = ["social", "activities"].contains(c)
            let a = Card(category: c, action: joint ? "together" : "need", topic: " КОФЕ ")
            let b = Card(category: c, action: joint ? "together" : "offer", topic: "кофе")
            XCTAssertTrue(a.matches(b)); XCTAssertTrue(b.matches(a))
        }
        XCTAssertFalse(Card(category: "goods", action: "need", topic: "кабель").matches(Card(category: "goods", action: "need", topic: "кабель")))
    }
    func testConsentRequired() {
        let p = PairSession(); p.a.send("forbidden"); XCTAssertTrue(p.ab.isEmpty)
        p.a.invite(); p.pump(); XCTAssertNil(p.a.chatId); XCTAssertNil(p.b.chatId)
        p.b.respond(true); p.pump(); XCTAssertNotNil(p.a.chatId); XCTAssertEqual(p.a.chatId, p.b.chatId)
    }
    func testReject() { let p = PairSession(); p.a.invite(); p.pump(); p.b.respond(false); p.pump(); XCTAssertNil(p.a.chatId); XCTAssertNil(p.b.chatId) }
    func testDeliveryAndDuplicate() {
        let p = PairSession(); p.open(); p.a.send("Привет 👋"); let wire = p.ab[0]
        XCTAssertEqual(p.a.lines[0].status, "Ожидает подтверждения")
        p.pump(); p.b.receive(wire); p.pump()
        XCTAssertEqual(p.b.lines.count, 1); XCTAssertEqual(p.a.lines[0].status, "Доставлено")
    }
    func testUnsolicitedMessages() {
        let p = PairSession()
        p.a.receive(Data(#"{"v":1,"id":"a","type":"ACCEPT","inviteId":"fake"}"#.utf8))
        p.a.receive(Data(#"{"v":1,"id":"b","type":"CHAT","inviteId":"fake","text":"bad"}"#.utf8))
        XCTAssertNil(p.a.chatId); XCTAssertTrue(p.a.lines.isEmpty)
    }
    func testInvitationExpiry() { let p = PairSession(); p.a.invite(); p.pump(); p.now += 121; p.b.respond(true); p.a.tick(); XCTAssertNil(p.a.chatId); XCTAssertNil(p.b.chatId) }
    func testSearchExpiry() { let p = PairSession(); p.now += 901; p.a.invite(); XCTAssertTrue(p.ab.isEmpty) }
    func testExpiredOriginalSearchRejectsPendingInviteWithoutTimerTick() {
        let p = PairSession()
        p.a.invite(); p.pump()
        XCTAssertNotNil(p.b.incoming)
        // The app uptime did not advance, but the original wall deadline passed.
        p.searchLive = false
        p.b.respond(true)
        XCTAssertNil(p.b.chatId)
        XCTAssertNil(p.b.incoming)
        XCTAssertFalse(p.a.canInvite)
        XCTAssertTrue(p.ba.isEmpty)
    }

    func testLateAcceptanceCannotOpenChatAfterOriginalSearchExpires() {
        let p = PairSession()
        p.a.invite(); p.pump()
        p.b.respond(true)
        XCTAssertFalse(p.ba.isEmpty)
        p.searchLive = false
        p.pump()
        XCTAssertNil(p.a.chatId)
        XCTAssertNil(p.a.outgoing)
        XCTAssertFalse(p.a.send("слишком поздно"))
    }

    func testOpenChatDeliveryAndRetrySurviveEndOfSearch() {
        let p = PairSession()
        p.open()
        p.searchLive = false
        XCTAssertTrue(p.a.send("После завершения поиска"))
        p.ab.removeAll()
        p.now += 4
        p.a.tick(); p.pump()
        XCTAssertEqual(p.b.lines.count, 1)
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
        XCTAssertTrue(p.b.send("Ответ"))
        p.pump()
        XCTAssertEqual(p.b.lines.last?.status, "Доставлено")
    }
    func testDisconnect() { let p = PairSession(); p.open(); p.a.send("test"); let wire = p.ab[0]; p.b.close(); p.b.receive(wire); XCTAssertTrue(p.b.lines.isEmpty); XCTAssertNil(p.b.chatId) }
    func testCrossedInvites() { let p = PairSession(); p.a.invite(); p.b.invite(); p.pump(); XCTAssertNil(p.a.chatId); XCTAssertNil(p.b.chatId); p.open(); XCTAssertNotNil(p.a.chatId) }
    func testInvalidData() { let p = PairSession(); p.a.receive(Data("{".utf8)); p.a.receive(Data(repeating: 65, count: 17000)); XCTAssertNil(p.a.chatId) }
    func testChatSize() { let p = PairSession(); p.open(); p.a.send(String(repeating: "a", count: 2001)); XCTAssertTrue(p.ab.isEmpty) }
    func testInvalidReplayNeverAcknowledged() throws {
        let p = PairSession(); p.open()
        let wire = Wire(id: "invalid", type: "CHAT", inviteId: p.a.chatId, text: "")
        let data = try JSONEncoder().encode(wire)
        p.b.receive(data); p.b.receive(data)
        XCTAssertTrue(p.ba.isEmpty); XCTAssertTrue(p.b.lines.isEmpty)
    }

    func testSemanticConversationForAllCategories() {
        let examples = [
            ("social", "хочу выпить кофе", "ищу компанию в кафе"),
            ("services", "сломался ноутбук", "ремонтирую компьютеры"),
            ("goods", "куплю пауэрбанк", "продам внешний аккумулятор"),
            ("work", "нужен курьер", "развожу посылки"),
            ("activities", "хочу побегать", "ищу компанию на пробежку")]
        for (category, left, right) in examples {
            let joint = ["social", "activities"].contains(category)
            var ab: [Data] = [], ba: [Data] = []
            let a = fixtureSession(local: Card(category: category, action: joint ? "together" : "need", topic: left), output: { ab.append($0) })
            let b = fixtureSession(local: Card(category: category, action: joint ? "together" : "offer", topic: right), output: { ba.append($0) })
            func pump() {
                var n = 0
                while !ab.isEmpty || !ba.isEmpty {
                    n += 1; precondition(n < 100)
                    while !ab.isEmpty { b.receive(ab.removeFirst()) }
                    while !ba.isEmpty { a.receive(ba.removeFirst()) }
                }
            }
            a.start(); b.start(); pump(); XCTAssertTrue(a.matches, category); XCTAssertTrue(b.matches)
            a.invite(); pump(); XCTAssertNil(a.chatId); XCTAssertNil(b.chatId)
            b.respond(true); pump(); a.send("Привет"); pump()
            XCTAssertEqual(a.lines.first?.status, "Доставлено"); XCTAssertEqual(b.lines.count, 1)
        }
    }
    func testLegacyMatcherCannotInvite() {
        var packets: [Data] = []
        let a = fixtureSession(local: Card(category: "social", action: "together", topic: "кофе"), output: { packets.append($0) })
        a.start(); packets.removeAll()
        a.receive(Data(#"{"v":1,"id":"legacy","type":"CARD","card":{"category":"social","action":"together","topic":"кофе"}}"#.utf8))
        XCTAssertFalse(a.matches); XCTAssertTrue(a.matchExplanation.contains("Обновите"))
        a.invite(); XCTAssertTrue(packets.isEmpty)
    }

    func testConstraintsSurviveWireAndGateChat() {
        let base: Int64 = 29474280
        for (offer, expected) in [("мастер сегодня 800 рублей",true),("мастер завтра 800 рублей",false),("мастер сегодня 1200 рублей",false)] {
            var ab: [Data] = [], ba: [Data] = []
            let a = fixtureSession(local: Card(category: "services",action: "need",topic: "нужен мастер сегодня до 1000 рублей",createdAtMinutes: base,utcOffsetMinutes: 180),wallClock: { base },output: { ab.append($0) })
            let b = fixtureSession(local: Card(category: "services",action: "offer",topic: offer,createdAtMinutes: base,utcOffsetMinutes: 180),wallClock: { base },output: { ba.append($0) })
            func pump() { var n = 0; while !ab.isEmpty || !ba.isEmpty { n += 1; precondition(n < 100); while !ab.isEmpty { b.receive(ab.removeFirst()) }; while !ba.isEmpty { a.receive(ba.removeFirst()) } } }
            a.start(); b.start(); pump(); XCTAssertEqual(expected,a.matches); XCTAssertEqual(expected,b.matches)
            a.invite(); pump(); XCTAssertNil(a.chatId)
            if expected { b.respond(true); pump(); a.send("Договорились"); pump(); XCTAssertEqual(a.lines.first?.status,"Доставлено") }
            else { XCTAssertNil(b.incoming); XCTAssertNil(b.chatId) }
        }
    }
    func testDelayedAcceptanceDoesNotOpenExpiredTimeSlot() {
        let base: Int64 = 29474280; var wall = base
        var ab: [Data] = [], ba: [Data] = []
        let a = fixtureSession(local: Card(category: "social",action: "together",topic: "кофе сегодня в 09:00",createdAtMinutes: base,utcOffsetMinutes: 180),wallClock: { wall },output: { ab.append($0) })
        let b = fixtureSession(local: Card(category: "social",action: "together",topic: "кафе сегодня в 09:00",createdAtMinutes: base,utcOffsetMinutes: 180),wallClock: { wall },output: { ba.append($0) })
        a.start(); b.start(); b.receive(ab.removeFirst()); a.receive(ba.removeFirst())
        a.invite(); b.receive(ab.removeFirst()); b.respond(true)
        wall = base + 1; a.receive(ba.removeFirst()); XCTAssertNil(a.chatId); XCTAssertFalse(a.matches)
    }
    func testCardClockRoundTrip() throws {
        let c = Card(category: "services",action: "need",topic: "мастер завтра до 1000 рублей",createdAtMinutes: 29474280,utcOffsetMinutes: 180)
        XCTAssertEqual(c,try JSONDecoder().decode(Card.self,from: JSONEncoder().encode(c)))
    }
}

private func fixtureSession(local: Card, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, wallClock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 / 60) }, searchIsLive: @escaping () -> Bool = { true }, output: @escaping (Data) -> Void) -> Session {
    var d = RequestDraft.prepare(local)
    if d.timeMode == "unresolved" { d.timeMode = "unspecified" }
    if d.budgetMode == "unresolved" { d.budgetMode = "unspecified" }
    if d.topicId.isEmpty { d.topicId = "custom"; d.customTopic = local.topic }
    d.reviewed = true; d.allowGeneralMaster = true
    return Session(local: d.confirm(now: local.createdAtMinutes)!, clock: clock, wallClock: wallClock, searchIsLive: searchIsLive, output: output)
}
