import XCTest
@testable import Hunter

final class StreetNotificationGateTests: XCTestCase {
    func testReadinessBeforeDeadlineCannotReplayAcceptedFrame() {
        var timers: [() -> Void] = []
        let gate = StreetNotificationGate { delay, fire in
            XCTAssertEqual(delay, 2)
            timers.append(fire)
        }
        var attempts = 0
        gate.wait { attempts += 1 }
        gate.wait { XCTFail("Already waiting") }
        XCTAssertTrue(gate.blocked)
        XCTAssertEqual(timers.count, 1)
        gate.ready()
        XCTAssertFalse(gate.blocked)
        XCTAssertEqual(attempts, 1)
        timers.removeFirst()()
        gate.ready()
        XCTAssertEqual(attempts, 1)
    }

    func testLostReadinessRetriesHeadUntilItIsAcceptedOnce() {
        var timers: [() -> Void] = []
        let gate = StreetNotificationGate { _, fire in timers.append(fire) }
        var queue = [1, 2]
        var attempts: [Int] = []
        func drain() {
            while let first = queue.first {
                attempts.append(first)
                if attempts.count <= 2 {
                    gate.wait { drain() }
                    return
                }
                queue.removeFirst()
            }
        }
        drain()
        XCTAssertEqual(attempts, [1])
        timers.removeFirst()()
        XCTAssertEqual(attempts, [1, 1])
        XCTAssertTrue(gate.blocked)
        timers.removeFirst()()
        XCTAssertEqual(attempts, [1, 1, 1, 2])
        XCTAssertTrue(queue.isEmpty)
        XCTAssertFalse(gate.blocked)
        gate.ready()
        XCTAssertEqual(attempts.count, 4)
    }

    func testStopOrLastUnsubscribeInvalidatesOldDeadline() {
        var timers: [() -> Void] = []
        let gate = StreetNotificationGate { _, fire in timers.append(fire) }
        gate.wait { XCTFail("Stopped subscription") }
        gate.cancel()
        XCTAssertFalse(gate.blocked)
        var attempts = 0
        gate.wait { attempts += 1 }
        timers.removeFirst()()
        XCTAssertEqual(attempts, 0)
        XCTAssertTrue(gate.blocked)
        timers.removeFirst()()
        XCTAssertEqual(attempts, 1)
        XCTAssertFalse(gate.blocked)
    }
}
