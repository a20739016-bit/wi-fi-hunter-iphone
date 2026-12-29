import XCTest
@testable import Hunter

final class RecoveryTests: XCTestCase {
    let aID = String(repeating: "a", count: 64)
    let bID = String(repeating: "b", count: 64)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }
    final class Pairing {
        var time: TimeInterval = 1
        var ab: [Data] = [], ba: [Data] = []
        var a: Session!, b: Session!
        let one: ChatArchive, two: ChatArchive
        init(_ fixture: RecoveryTests) {
            let av = fixture.aID, bv = fixture.bID
            one = ChatArchive(directory: fixture.root.appendingPathComponent("a"))
            two = ChatArchive(directory: fixture.root.appendingPathComponent("b"))
            let value = ConfirmedRequest(topicId: "coffee", timeMode: "unspecified", budgetMode: "unspecified")
            let card = Card(category: "social", action: "together", topic: "кофе", confirmed: value)
            // Signed-profile verification is a platform boundary, simulated only in these storage tests.
            let am = RememberPeer(storage: one, offer: PeerOffer(key: av, signature: "test"), identify: { $0.key == bv ? bv : nil })
            let bm = RememberPeer(storage: two, offer: PeerOffer(key: bv, signature: "test"), identify: { $0.key == av ? av : nil })
            a = Session(local: card, clock: { [unowned self] in self.time }, memory: am) { [unowned self] in self.ab.append($0) }
            b = Session(local: card, clock: { [unowned self] in self.time }, memory: bm) { [unowned self] in self.ba.append($0) }
            a.start(); b.start(); pump()
        }
        func pump() {
            var budget = 100
            while !ab.isEmpty || !ba.isEmpty {
                budget -= 1; precondition(budget > 0)
                while !ab.isEmpty { b.receive(ab.removeFirst()) }
                while !ba.isEmpty { a.receive(ba.removeFirst()) }
            }
        }
        func open() {
            a.invite(); pump(); b.respond(true); pump()
            XCTAssertNotNil(a.chatId); XCTAssertEqual(a.chatId, b.chatId)
        }
    }

    func testLostAckRestartFreshConsentOneCopy() throws {
        let p = Pairing(self); p.open(); XCTAssertTrue(p.a.send("Привет"))
        p.b.receive(try XCTUnwrap(p.ab.first)); p.a.draft = "черновик"
        p.a.close(); p.b.close()
        let id = try XCTUnwrap(p.a.lines.first?.id)
        let q = Pairing(self)
        XCTAssertFalse(q.a.retryMessage(id)); XCTAssertTrue(q.a.lines.isEmpty)
        q.open(); XCTAssertTrue(q.ab.isEmpty); XCTAssertEqual(q.a.draft, "черновик")
        q.a.receive(try JSONEncoder().encode(Wire(type: "ACK", inviteId: q.a.chatId, replyTo: id)))
        XCTAssertTrue(q.a.retryMessage(id)); q.pump()
        XCTAssertEqual(q.b.lines.count, 1)
        XCTAssertEqual(try q.one.load(bID)?.lines.first?.status, "Доставлено")
        let r = Pairing(self); r.open(); XCTAssertFalse(r.a.canRetry(id))
    }
    func testBlockAndRemove() throws {
        let p = Pairing(self); p.open()
        try p.one.block(bID)
        let q = Pairing(self); XCTAssertNotNil(q.a.fatal); XCTAssertFalse(q.a.canInvite)
        try p.one.remove(bID, blocked: true); try p.one.remove(bID)
        XCTAssertTrue(p.one.ids("json").isEmpty)
        Pairing(self).open()
    }
    func testRetriesExhaustAndLateAck() throws {
        let p = Pairing(self); p.open(); XCTAssertTrue(p.a.send("Тест"))
        for _ in 1...3 { p.time += 3; p.a.tick() }
        XCTAssertEqual(p.ab.count, 3)
        let ids = try p.ab.map { try JSONDecoder().decode(Wire.self, from: $0).id }
        XCTAssertEqual(Set(ids).count, 1)
        let id = try XCTUnwrap(ids.first)
        XCTAssertTrue(p.a.canRetry(id)); p.pump()
        XCTAssertFalse(p.a.canRetry(id)); XCTAssertEqual(p.b.lines.count, 1)
        XCTAssertEqual(p.a.lines.first?.status, "Доставлено")
    }
    func testNoAckWhenWriteFails() throws {
        let p = Pairing(self); p.open(); try p.two.block(aID)
        p.a.send("X")
        let wire = try XCTUnwrap(p.ab.first)
        p.b.receive(wire); XCTAssertTrue(p.ba.isEmpty); XCTAssertTrue(p.b.lines.isEmpty)
        try p.two.remove(aID, blocked: true)
        p.b.receive(wire); XCTAssertEqual(p.ba.count, 1); XCTAssertEqual(p.b.lines.count, 1)
    }
    func testLostInvitationAndAnswer() {
        let p = Pairing(self); p.a.invite(); p.ab.removeAll()
        p.time += 3; p.a.tick(); p.pump(); XCTAssertNotNil(p.b.incoming)
        p.b.respond(true); p.ba.removeAll(); p.time += 3; p.a.tick(); p.pump()
        XCTAssertNotNil(p.a.chatId); XCTAssertEqual(p.a.chatId, p.b.chatId)
    }
    func testGate() {
        var time: TimeInterval = 0
        let gate = InviteGate { time }
        for _ in 1...3 { XCTAssertTrue(gate.allow("one")) }
        XCTAssertFalse(gate.allow("one"))
        for j in 1...9 { XCTAssertTrue(gate.allow(String(j))) }
        XCTAssertFalse(gate.allow("more")); time = 60; XCTAssertTrue(gate.allow("one"))
    }

    func testDelayedAcceptanceHasOwnRetryWindow() {
        let p = Pairing(self); p.a.invite(); p.pump()
        p.time += 45; p.b.respond(true); p.ba.removeAll()
        p.time += 4; p.b.tick(); p.pump()
        XCTAssertNotNil(p.a.chatId); XCTAssertEqual(p.b.chatId, p.a.chatId)
    }
}
