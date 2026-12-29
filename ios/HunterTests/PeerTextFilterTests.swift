import XCTest
@testable import Hunter

final class PeerTextFilterTests: XCTestCase {
    func testEmptyCaseTrimAndNull() {
        XCTAssertTrue(PeerTextFilter.matches("  ", nil)); XCTAssertFalse(PeerTextFilter.matches("кофе", nil))
        XCTAssertTrue(PeerTextFilter.matches(" КОФЕ ", "Встреча за кофе"))
        XCTAssertTrue(PeerTextFilter.matches("еЛКа", "Ёлка")); XCTAssertTrue(PeerTextFilter.matches("Ёлка", "елка"))
    }
    func testResultCardsAndStableOrder() {
        let fields = ConfirmedRequest(topicId: "coffee", timeMode: "unspecified", budgetMode: "max", minKopecks: 0, maxKopecks: 100000)
        let a = SearchPerson(id: "a", title: "Участник 1", card: Card(category: "social", action: "together", topic: "исходный текст", confirmed: fields))
        let b = SearchPerson(id: "b", title: "Участник 2")
        let rows = [a, b]
        XCTAssertEqual(PeerTextFilter.filter(rows, query: "").map { $0.id }, ["a", "b"])
        XCTAssertEqual(PeerTextFilter.filter(rows, query: "УЧАСТНИК 2").map { $0.id }, ["b"])
        XCTAssertEqual(PeerTextFilter.filter(rows, query: "кофе").map { $0.id }, ["a"])
        XCTAssertEqual(PeerTextFilter.filter(rows, query: "1000").map { $0.id }, ["a"])
        XCTAssertTrue(PeerTextFilter.filter(rows, query: "исходный").isEmpty)
        XCTAssertTrue(PeerTextFilter.filter(rows, query: "волейбол").isEmpty)
        XCTAssertEqual(rows.map { $0.id }, ["a", "b"])
    }
    func testFilterIsNotSemanticMatching() { XCTAssertFalse(PeerTextFilter.matches("кафе", "Встреча за кофе")) }
}
