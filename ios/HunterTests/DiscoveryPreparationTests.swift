import XCTest
@testable import Hunter

final class DiscoveryPreparationTests: XCTestCase {
    func testBluetoothPrecedesBonjourAndDuplicatesDoNotRestartTimers() {
        var s = DiscoveryPreparation()
        XCTAssertEqual(s.begin(active: true, at: 0), .checkBluetooth)
        XCTAssertNil(s.begin(active: true, at: 0))
        XCTAssertNil(s.network(.ready, at: 0))
        XCTAssertNil(s.radio(.poweredOn, at: 0.1))
        XCTAssertNil(s.radio(.poweredOn, at: 0.3))
        XCTAssertEqual(s.tick(at: 0.5), .browse)
        XCTAssertNil(s.radio(.denied, at: 0.6))
        XCTAssertNil(s.network(.ready, at: 0.7))
        XCTAssertNil(s.network(.ready, at: 1.7))
        guard case .complete(let report)? = s.tick(at: 2) else { return XCTFail("No completion") }
        XCTAssertTrue(report.contains("включён"))
        XCTAssertTrue(report.contains("доступ не подтверждён"))
        XCTAssertNil(s.network(.ready, at: 3))
        XCTAssertNil(s.tick(at: 22))
    }

    func testPolicyWaitSurvivesDialogAndReadyIsProvisional() {
        var s = DiscoveryPreparation()
        XCTAssertEqual(s.begin(active: true, at: 10), .checkBluetooth)
        XCTAssertNil(s.radio(.denied, at: 10.1))
        XCTAssertEqual(s.tick(at: 10.5), .browse)
        XCTAssertNil(s.network(.ready, at: 10.6))
        XCTAssertNil(s.network(.policy, at: 11))
        XCTAssertNil(s.setActive(false, at: 11.1))
        XCTAssertNil(s.tick(at: 54))
        XCTAssertNil(s.network(.ready, at: 55))
        XCTAssertNil(s.setActive(true, at: 56))
        XCTAssertNil(s.tick(at: 56.9))
        guard case .complete(let report)? = s.tick(at: 57.3) else { return XCTFail("No completion") }
        XCTAssertTrue(report.contains("доступ ограничен"))
        XCTAssertTrue(report.contains("обзор запущен"))
    }

    func testNoResponsesStillYieldOneCompletionInEightActiveSeconds() {
        var s = DiscoveryPreparation()
        XCTAssertNil(s.begin(active: false, at: 100))
        XCTAssertNil(s.tick(at: 180))
        XCTAssertEqual(s.setActive(true, at: 210), .checkBluetooth)
        XCTAssertEqual(s.tick(at: 212.5), .browse)
        XCTAssertNil(s.tick(at: 217.9))
        guard case .complete(let report)? = s.tick(at: 218) else { return XCTFail("Timed out") }
        XCTAssertTrue(report.contains("нет ответа"))
        XCTAssertNil(s.tick(at: 240))
    }

    func testDenialsDoNotBlockTheMainSearch() {
        var s = DiscoveryPreparation()
        _ = s.begin(active: true, at: 0)
        XCTAssertNil(s.radio(.denied, at: 0))
        XCTAssertEqual(s.tick(at: 0.5), .browse)
        XCTAssertNil(s.network(.policy, at: 1))
        XCTAssertNil(s.setActive(false, at: 2))
        XCTAssertNil(s.tick(at: 30))
        XCTAssertNil(s.setActive(true, at: 32))
        XCTAssertNil(s.network(.policy, at: 37.9))
        guard case .complete(let report)? = s.tick(at: 38) else { return XCTFail("No completion") }
        XCTAssertTrue(report.contains("проверьте доступ к локальной сети"))
    }

    func testCancelDiscardsLateEventsInEveryPhase() {
        for phase in 0...2 {
            var s = DiscoveryPreparation()
            _ = s.begin(active: phase != 0, at: 0)
            if phase == 2 { XCTAssertEqual(s.tick(at: 3), .browse) }
            s.cancel()
            s.cancel()
            XCTAssertNil(s.setActive(true, at: 20))
            XCTAssertNil(s.radio(.poweredOn, at: 21))
            XCTAssertNil(s.network(.ready, at: 22))
            XCTAssertNil(s.tick(at: 99))
        }
    }
}
