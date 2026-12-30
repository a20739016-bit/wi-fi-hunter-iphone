import Foundation
import XCTest
@testable import Hunter

final class ContactBookTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    // ContactBook has an unowned archive reference. Keep both stores alive
    // until the end of each test, including while simulating a relaunch.
    private lazy var one = ChatArchive(directory: folder.appendingPathComponent("one"))
    private lazy var two = ChatArchive(directory: folder.appendingPathComponent("two"))
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)
    private let secret = Data(repeating: 3, count: 32).base64EncodedString()
    private var link: BookLink { BookLink(selfId: alice, name: "Борис", secret: secret) }
    private var coffee: Card {
        let value = ConfirmedRequest(topicId: "coffee", timeMode: "unspecified", budgetMode: "unspecified")
        return Card(category: "social", action: "together", topic: "кофе", confirmed: value)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    func testEncountersDeduplicateOnePublicationAndNeverGuessAPerson() throws {
        let t = bookNow()
        let book = ContactBook(one, now: { t })
        let card = coffee
        let first = PublicPreview.create(card, now: t / 60, nonce: 31)
        let test = Card.bluetoothPairCheck(now: t / 60)
        try book.record(PublicPreview.create(test, now: t / 60, nonce: 33))
        try book.record(PublicPreview.create(card, now: t / 60 - 15, nonce: 34))
        XCTAssertTrue(try book.encounters().isEmpty)
        try book.record(first)
        try book.record(first)
        let reopened = ContactBook(one, now: { t })
        try reopened.record(first)
        XCTAssertEqual(try reopened.encounters().count, 1)
        try reopened.record(PublicPreview.create(card, now: t / 60, nonce: 32))
        let rows = try reopened.encounters()
        XCTAssertEqual(rows.map(\.topic), ["кофе", "кофе"])
        XCTAssertNotEqual(rows.first?.id, rows.last?.id)
        XCTAssertTrue(try reopened.contacts().isEmpty)
        let data = try JSONEncoder().encode(rows)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        for item in encoded { XCTAssertEqual(Set(item.keys), Set(["at", "category", "id", "topic"])) }
    }

    func testEncountersExpireAtThirtyDaysAndClearLeavesContacts() throws {
        let t = bookNow()
        let preview = PublicPreview.create(coffee, now: t / 60, nonce: 42)
        try ContactBook(one, now: { t }).record(preview)
        XCTAssertEqual(try ContactBook(one, now: { t + 30 * 86400 - 1 }).encounters().count, 1)
        XCTAssertTrue(try ContactBook(one, now: { t + 30 * 86400 }).encounters().isEmpty)
        let book = ContactBook(one, now: { t })
        try book.remember(bob, link: link, topic: "кофе")
        try book.record(preview)
        try book.clearEncounters()
        XCTAssertTrue(try book.encounters().isEmpty)
        XCTAssertNotNil(try book.find(bob))
    }

    // The test replaces only the platform proof boundary. The production
    // Session still has to exchange both cards, invite, accept and open.
    private func memory(_ storage: ChatArchive, own: String, other: String, name: String) -> RememberPeer {
        let offer = PeerOffer(key: own, signature: "fixture", bookName: name,
                              bookKey: "fixture", bookProof: "fixture")
        var m = RememberPeer(storage: storage, offer: offer, identify: { $0.key == other ? other : nil })
        let shared = secret
        m.bookLink = { offer, verified in
            guard verified == other, offer.key == other, let nickname = offer.bookName else {
                throw BookFailure.invalid
            }
            return BookLink(selfId: own, name: nickname, secret: shared)
        }
        return m
    }

    private func pair(_ bothOptedIn: Bool, accept: Bool) throws {
        var ab: [Data] = [], ba: [Data] = []
        let left = memory(one, own: alice, other: bob, name: "Алиса")
        let right = bothOptedIn ? memory(two, own: bob, other: alice, name: "Борис") : nil
        let a = Session(local: coffee, memory: left) { ab.append($0) }
        let b = Session(local: coffee, memory: right) { ba.append($0) }
        func exchange() {
            for _ in 0..<50 {
                if ab.isEmpty && ba.isEmpty { return }
                if !ab.isEmpty { b.receive(ab.removeFirst()) }
                if !ba.isEmpty { a.receive(ba.removeFirst()) }
            }
            XCTFail("Unbounded packet exchange")
        }
        a.start()
        b.start()
        exchange()
        XCTAssertTrue(try one.book.contacts().isEmpty)
        XCTAssertTrue(try two.book.contacts().isEmpty)
        a.invite()
        exchange()
        XCTAssertNotNil(b.incoming)
        XCTAssertTrue(try one.book.contacts().isEmpty)
        XCTAssertTrue(try two.book.contacts().isEmpty)
        b.respond(accept)
        exchange()
        XCTAssertEqual(a.chatId != nil, accept)
        XCTAssertEqual(a.chatId, b.chatId)
        XCTAssertNil(a.fatal)
        XCTAssertNil(b.fatal)
    }

    func testBothOptInButInvitationDeclinedSavesNothing() throws {
        try pair(true, accept: false)
        XCTAssertTrue(try one.book.contacts().isEmpty)
        XCTAssertTrue(try two.book.contacts().isEmpty)
    }

    func testOneSidedOptInDoesNotCreateContactEvenAfterChat() throws {
        try pair(false, accept: true)
        XCTAssertTrue(try one.book.contacts().isEmpty)
        XCTAssertTrue(try two.book.contacts().isEmpty)
    }

    func testMutualOptInCreatesBothContactsOnlyAfterChat() throws {
        try pair(true, accept: true)
        XCTAssertEqual(try one.book.find(bob)?.name, "Борис")
        XCTAssertEqual(try two.book.find(alice)?.name, "Алиса")
        XCTAssertEqual(try one.book.contacts().count, 1)
        XCTAssertEqual(try two.book.contacts().count, 1)
    }

    func testDeletePreservesLocalHistoryAndDoesNotResurrectOnLateResponse() throws {
        try pair(true, accept: true)
        let message = try BookEvent.create(kind: "text", text: "Увидимся завтра")
        try one.book.merge(bob, events: [message])
        try one.book.delete(bob)
        XCTAssertNil(try one.book.find(bob))
        XCTAssertNotNil(try one.load(bob))
        XCTAssertThrowsError(try one.book.merge(bob, events: [message]))
        XCTAssertNotNil(try two.book.find(alice))
        XCTAssertFalse(one.blocked(bob))
    }

    func testBlockingRemovesContactAndUnblockingDoesNotRestoreIt() throws {
        try one.book.remember(bob, link: link, topic: "кофе")
        try one.block(bob)
        XCTAssertTrue(one.blocked(bob))
        XCTAssertTrue(one.ids("book").isEmpty)
        XCTAssertThrowsError(try one.book.remember(bob, link: link, topic: "кофе"))
        XCTAssertThrowsError(try one.book.merge(bob, events: []))
        try one.remove(bob, blocked: true)
        XCTAssertFalse(one.blocked(bob))
        XCTAssertTrue(try one.book.contacts().isEmpty)
    }

    func testLocalNameAndMessageSurviveRepeatContactButNotChangedSecret() throws {
        try one.book.remember(bob, link: link, topic: "кофе")
        try one.book.rename(bob, name: "  Борис из кафе  ")
        let text = try BookEvent.create(kind: "text", text: "Добрый день")
        try one.book.merge(bob, events: [text, text])
        try one.book.remember(bob, link: link, topic: "Шахматы")
        let current = try XCTUnwrap(one.book.find(bob))
        XCTAssertEqual(current.name, "Борис из кафе")
        XCTAssertEqual(current.topic, "Шахматы")
        XCTAssertEqual(current.events, [text])
        let changed = BookLink(selfId: alice, name: "Борис",
                               secret: Data(repeating: 6, count: 32).base64EncodedString())
        try one.book.remember(bob, link: changed, topic: "Чай")
        XCTAssertEqual(try one.book.find(bob)?.events, [])
        XCTAssertEqual(try one.book.find(bob)?.name, "Борис")
    }

    func testRevocationSurvivesReplayedPlaceAndIsIsolatedByDirection() throws {
        let t = bookNow()
        let book = ContactBook(one, now: { t })
        try book.remember(bob, link: link, topic: "кофе")
        let sent = try BookEvent.create(kind: "place", text: "Казань")
        let remote = BookEvent(id: UUID().uuidString.lowercased(), kind: "place", text: "Парк",
                               at: t - 10, until: t + 3590, outgoing: false)
        let clear = BookEvent(id: UUID().uuidString.lowercased(), kind: "clear", text: "",
                              at: t - 10, until: 0, outgoing: false)
        try book.merge(bob, events: [remote, sent])
        XCTAssertEqual(try book.find(bob)?.place(outgoing: false), remote)
        try book.merge(bob, events: [clear])
        try book.merge(bob, events: [remote, clear, remote])
        let current = try XCTUnwrap(ContactBook(one, now: { t }).find(bob))
        XCTAssertNil(current.place(outgoing: false))
        XCTAssertEqual(current.place(outgoing: true), sent)
        XCTAssertFalse(current.events.contains { $0.text == "Парк" })
    }

    func testExpiredPlaceCannotReappearInRepeatedPoll() throws {
        let t = bookNow()
        let book = ContactBook(one, now: { t })
        try book.remember(bob, link: link, topic: "кофе")
        let place = try BookEvent.create(kind: "place", text: "Музей")
        XCTAssertEqual(place.until - place.at, 3600)
        try book.merge(bob, events: [place])
        let later = ContactBook(one, now: { place.until })
        try later.merge(bob, events: [place])
        let saved = try XCTUnwrap(later.find(bob))
        XCTAssertNil(saved.place(outgoing: true))
        XCTAssertFalse(saved.events.contains { $0.text == "Музей" })
    }

    func testPendingSurvivesRestartDirectionCollisionAndRepeatedAcknowledgement() throws {
        try one.book.remember(bob, link: link, topic: "кофе")
        let sent = try BookEvent.create(kind: "text", text: "Важная строка")
        let remote = BookEvent(id: sent.id, kind: "text", text: "Ответ", at: sent.at, until: 0, outgoing: false)
        try one.book.queue(bob, event: sent)
        try one.book.queue(bob, event: sent)
        XCTAssertThrowsError(try one.book.queue(bob, event: remote))
        try one.book.merge(bob, events: [remote,remote])
        try one.book.rename(bob, name: "Борис")
        try one.book.remember(bob, link: link, topic: "Другая встреча")
        let reopened = ChatArchive(directory: one.directory)
        try reopened.book.acknowledge(bob, id: UUID().uuidString.lowercased())
        let waiting = try XCTUnwrap(reopened.book.find(bob))
        XCTAssertEqual(waiting.pending, [sent.id])
        XCTAssertEqual(waiting.events.filter { $0.outgoing }, [sent])
        XCTAssertEqual(waiting.events.filter { !$0.outgoing }, [remote])
        try reopened.book.acknowledge(bob, id: sent.id)
        try reopened.book.acknowledge(bob, id: sent.id)
        try reopened.book.queue(bob, event: sent)
        let done = try XCTUnwrap(one.book.find(bob))
        XCTAssertTrue(done.pending.isEmpty)
        XCTAssertEqual(done.events.count,2)
    }

    func testPendingTextSurvivesMoreThanFiveHundredNewerMessages() throws {
        let t = bookNow()
        let book = ContactBook(one, now: { t })
        try book.remember(bob, link: link, topic: "кофе")
        let sent = try BookEvent.create(kind: "text", text: "Жду")
        try book.queue(bob, event: sent)
        let incoming = (0..<510).map { i in
            BookEvent(id: UUID().uuidString.lowercased(), kind: "text", text: String(i),
                      at: sent.at + 1, until: 0, outgoing: false)
        }
        try book.merge(bob, events: incoming)
        let reopened = ContactBook(one, now: { t })
        let saved = try XCTUnwrap(reopened.find(bob))
        XCTAssertEqual(saved.events.count,501)
        XCTAssertEqual(saved.pending,[sent.id])
        XCTAssertTrue(saved.events.contains(sent))
        try reopened.acknowledge(bob,id: sent.id)
        let done = try XCTUnwrap(book.find(bob))
        XCTAssertTrue(done.pending.isEmpty)
        XCTAssertEqual(done.events.count,500)
        let late = BookEvent(id:UUID().uuidString.lowercased(),kind:"text",text:"Late",
                             at:t-30,until:0,outgoing:false)
        try book.merge(bob,events:[late])
        try reopened.merge(bob,events:[late])
        let after = try XCTUnwrap(book.find(bob))
        XCTAssertEqual(after.events.count,500)
        XCTAssertEqual(after.events.last,late)
        XCTAssertEqual(after.events.filter { $0.id == late.id }.count,1)
    }

    func testPendingPlaceExpiresOrIsSupersededAndNewKeyDoesNotInheritQueue() throws {
        var t = bookNow()
        let book = ContactBook(one, now: { t })
        try book.remember(bob, link: link, topic: "кофе")
        func make(_ kind: String, _ text: String) -> BookEvent {
            BookEvent(id: UUID().uuidString.lowercased(), kind: kind, text: text,
                      at: t, until: kind == "place" ? t+3600 : 0, outgoing: true)
        }
        let place = make("place","Парк")
        let clear = make("clear","")
        try book.queue(bob, event: place)
        try book.queue(bob, event: clear)
        try book.acknowledge(bob, id: place.id)
        let cleared = try XCTUnwrap(book.find(bob))
        XCTAssertEqual(cleared.pending,[clear.id])
        XCTAssertEqual(cleared.events,[clear])
        t += 1
        try book.queue(bob, event: make("place","Парк"))
        t += 3600
        let expired = try XCTUnwrap(book.find(bob))
        XCTAssertTrue(expired.pending.isEmpty)
        XCTAssertEqual(expired.events.first?.kind,"clear")
        try book.queue(bob, event: make("text","Только для старой пары"))
        let inbox = one.directory.appendingPathComponent(bob + ".book-inbox")
        try one.write(Data([1]), to: inbox)
        let replacement = BookLink(selfId: alice, name: "Борис",
                                   secret: Data(repeating: 7,count: 32).base64EncodedString())
        try book.remember(bob,link: replacement,topic: "Чай")
        let fresh = try XCTUnwrap(book.find(bob))
        XCTAssertTrue(fresh.events.isEmpty && fresh.pending.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.path))
        try one.write(Data([2]), to: inbox)
        try book.queue(bob, event: make("text","Стирается при блокировке"))
        try one.block(bob)
        try book.acknowledge(bob, id: place.id)
        XCTAssertNil(try book.find(bob))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.path))
    }

    func testValidationAndLifetimeBoundaries() throws {
        XCTAssertEqual(try bookName("  "), "Участник")
        XCTAssertThrowsError(try bookName(String(repeating: "🙂", count: 17)))
        XCTAssertThrowsError(try BookEvent.create(kind: "place", text: String(repeating: "я", count: 81)))
        XCTAssertThrowsError(try BookEvent.create(kind: "text", text: String(repeating: "я", count: 513)))
        XCTAssertThrowsError(try BookEvent.create(kind: "clear", text: "Место"))
        XCTAssertThrowsError(try BookEvent.create(kind: "text", text: "  "))
        XCTAssertThrowsError(try BookEvent.create(kind: "other", text: "кофе"))
    }
}
