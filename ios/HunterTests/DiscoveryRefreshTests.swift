import XCTest
@testable import Hunter

final class DiscoveryRefreshTests: XCTestCase {
    func testWaitsForBothStopsAndBothStarts() throws {
        for first in [DualSearch.Channel.publication, .discovery] {
            let other: DualSearch.Channel = first == .discovery ? .publication : .discovery
            var refresh = DiscoveryRefresh()
            let id = try XCTUnwrap(refresh.begin())
            XCTAssertNil(refresh.begin())
            refresh.acknowledge(.stopping, first, id)
            refresh.acknowledge(.stopping, first, id)
            XCTAssertFalse(refresh.accepts(.stopping, first, id))
            XCTAssertNil(refresh.resume(foreground: true, canScan: true))
            refresh.acknowledge(.stopping, other, id)
            XCTAssertEqual(refresh.phase, .pendingStart)
            XCTAssertNil(refresh.resume(foreground: false, canScan: true))
            XCTAssertNil(refresh.resume(foreground: true, canScan: false))
            XCTAssertEqual(refresh.resume(foreground: true, canScan: true), id)
            refresh.acknowledge(.starting, other, id)
            refresh.acknowledge(.starting, other, id)
            XCTAssertEqual(refresh.phase, .starting)
            refresh.acknowledge(.starting, first, id)
            XCTAssertEqual(refresh.phase, .idle)
        }
    }

    func testCancelInvalidatesQueuedCallbacksIncludingTheNextRun() throws {
        var refresh = DiscoveryRefresh()
        let old = try XCTUnwrap(refresh.begin())
        refresh.cancel()
        XCTAssertFalse(refresh.accepts(.stopping, .publication, old))
        let next = try XCTUnwrap(refresh.begin())
        XCTAssertNotEqual(old, next)
        refresh.acknowledge(.stopping, .publication, old)
        refresh.acknowledge(.stopping, .discovery, next)
        XCTAssertEqual(refresh.phase, .stopping)
        refresh.cancel()
        XCTAssertNil(refresh.resume(foreground: true, canScan: true))
    }
}
