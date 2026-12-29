import Foundation
import XCTest
@testable import Hunter

final class StreetInboundFramesTests: XCTestCase {
    func testNewSubscriptionDoesNotInheritOldRouteOrQueue() throws {
        let central = UUID()
        var peers = StreetSubscriptions<StreetInboundFrames>()
        var old = StreetInboundFrames()
        XCTAssertTrue(old.enqueue([Data([1])]))
        let first = try XCTUnwrap(peers.add(central, old))
        XCTAssertNotEqual(first, central.uuidString)
        XCTAssertNil(peers.add(central, StreetInboundFrames()))
        XCTAssertEqual(peers.id(for: central), first)
        XCTAssertEqual(peers.ids, [first])
        XCTAssertNotNil(peers.remove(first))
        XCTAssertNil(peers.id(for: central))
        let next = try XCTUnwrap(peers.add(central, StreetInboundFrames()))
        XCTAssertNotEqual(next, first)
        XCTAssertNil(peers.remove(first))
        XCTAssertNil(peers[first])
        XCTAssertEqual(peers.id(for: central), next)
        var fresh = try XCTUnwrap(peers[next])
        XCTAssertTrue(fresh.beginOpen())
        XCTAssertNil(fresh.next())
    }

    func testSubscriptionLimitAndKeepingOnlyTheChosenRoute() throws {
        var peers = StreetSubscriptions<Int>()
        let devices = (0..<9).map { _ in UUID() }
        for (index, central) in devices.prefix(8).enumerated() {
            XCTAssertNotNil(peers.add(central, index))
        }
        XCTAssertNil(peers.add(devices[8], 8))
        let winner = try XCTUnwrap(peers.id(for: devices[4]))
        for id in peers.ids where id != winner { XCTAssertNotNil(peers.remove(id)) }
        XCTAssertEqual(peers.ids, [winner])
        XCTAssertEqual(peers[winner], 4)
        XCTAssertNil(peers.id(for: devices[0]))
        XCTAssertNotNil(peers.add(devices[8], 8))
        XCTAssertEqual(peers.remove(winner), 4)
        XCTAssertFalse(peers.isEmpty)
    }

    func testNotificationsDuringSubscriptionAndOpenStayAheadOfLiveFrames() throws {
        var queue = StreetInboundFrames()
        let hello = Data([2, 4]) + Data(repeating: 12, count: 195)
        let chunks = StreetFrames.split(hello)
        XCTAssertTrue(queue.enqueue([chunks[0]]))
        XCTAssertFalse(queue.beginDelivery())
        XCTAssertTrue(queue.beginOpen())
        XCTAssertTrue(queue.enqueue([chunks[1]]))
        XCTAssertFalse(queue.beginDelivery())
        let decoder = StreetFrames()
        XCTAssertNil(try decoder.accept(XCTUnwrap(queue.next())))
        for frame in chunks.dropFirst(2) {
            XCTAssertTrue(queue.enqueue([frame]))
            XCTAssertFalse(queue.beginDelivery())
        }
        var messages: [Data] = []
        while let frame = queue.next() {
            if let message = try decoder.accept(frame) { messages.append(message) }
        }
        XCTAssertEqual(messages, [hello])
    }

    func testCachedSubscriptionWaitsForOpenThenDeliversCommitmentInOrder() throws {
        let commitment = Data([9]) + Data(repeating: 42, count: 32)
        let chunks = StreetFrames.split(commitment)
        var queue = StreetInboundFrames()
        XCTAssertTrue(queue.enqueue(Array(chunks.prefix(2))))
        XCTAssertFalse(queue.opened)
        XCTAssertFalse(queue.beginDelivery())
        XCTAssertNil(queue.next())

        XCTAssertTrue(queue.beginOpen())
        XCTAssertTrue(queue.opened)
        XCTAssertFalse(queue.beginOpen())
        // A write received inside onOpen must follow the first two frames.
        XCTAssertTrue(queue.enqueue(Array(chunks.suffix(1))))
        XCTAssertFalse(queue.beginDelivery())
        let decoder = StreetFrames()
        XCTAssertNil(try decoder.accept(XCTUnwrap(queue.next())))
        XCTAssertNil(try decoder.accept(XCTUnwrap(queue.next())))
        XCTAssertEqual(try decoder.accept(XCTUnwrap(queue.next())), commitment)
        XCTAssertNil(queue.next())
    }

    func testReadyWritesCannotReenterDeliveryOrOvertakeAnEarlierBatch() {
        var queue = StreetInboundFrames()
        XCTAssertTrue(queue.beginOpen())
        XCTAssertNil(queue.next())
        XCTAssertTrue(queue.enqueue([Data([1]), Data([2])]))
        XCTAssertTrue(queue.beginDelivery())
        XCTAssertEqual(queue.next(), Data([1]))
        XCTAssertTrue(queue.enqueue([Data([3])]))
        XCTAssertFalse(queue.beginDelivery())
        XCTAssertEqual(queue.next(), Data([2]))
        XCTAssertEqual(queue.next(), Data([3]))
        XCTAssertNil(queue.next())
        XCTAssertFalse(queue.beginDelivery())
        XCTAssertTrue(queue.enqueue([Data([4])]))
        XCTAssertTrue(queue.beginDelivery())
        XCTAssertEqual(queue.next(), Data([4]))
        XCTAssertNil(queue.next())
    }

    func testCapacityIsPerSubscriptionAndRejectsWholeBatch() {
        var first = StreetInboundFrames()
        var second = StreetInboundFrames()
        XCTAssertFalse(first.enqueue([]))
        XCTAssertFalse(first.canAccept(Int.max))
        XCTAssertTrue(first.enqueue(Array(repeating: Data([1]), count: 63)))
        XCTAssertFalse(first.enqueue([Data([2]), Data([3])]))
        XCTAssertTrue(first.enqueue([Data([4])]))
        XCTAssertFalse(first.enqueue([Data([5])]))
        XCTAssertTrue(second.enqueue([Data([6])]))
        XCTAssertTrue(second.beginOpen())
        XCTAssertEqual(second.next(), Data([6]))
        XCTAssertNil(second.next())
        XCTAssertTrue(first.beginOpen())
        for _ in 0..<63 { XCTAssertEqual(first.next(), Data([1])) }
        XCTAssertEqual(first.next(), Data([4]))
        XCTAssertNil(first.next())
        XCTAssertTrue(first.canAccept(64))
    }

    func testCloseBeforeOpenOrDuringDeliveryDiscardsPendingFrames() {
        for started in [false, true] {
            var old = StreetInboundFrames()
            XCTAssertTrue(old.enqueue([Data([1]), Data([2])]))
            if started {
                XCTAssertTrue(old.beginOpen())
                XCTAssertEqual(old.next(), Data([1]))
            }
            old.close()
            XCTAssertFalse(old.opened)
            XCTAssertNil(old.next())
            XCTAssertFalse(old.beginDelivery())
            XCTAssertFalse(old.enqueue([Data([3])]))
            XCTAssertFalse(old.beginOpen())
            var replacement = StreetInboundFrames()
            XCTAssertTrue(replacement.beginOpen())
            XCTAssertNil(replacement.next())
        }
    }
}
