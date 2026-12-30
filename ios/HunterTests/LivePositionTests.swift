import Foundation
import XCTest
@testable import Hunter

final class LivePositionTests: XCTestCase {
    let ms: Int64 = 1_800_000_000_000
    let up: Int64 = 123_000
    private func received(_ text: String, _ at: Int64 = 1_800_000_000) -> BookEvent {
        BookEvent(id: UUID().uuidString.lowercased(), kind: "text", text: text,
                  at: at, until: 0, outgoing: false)
    }

    func testConsentRejectsEarlierFixAndBothClocksExpireIndependently() {
        let lease = LiveLease(start: ms, uptime: up)
        let old = MapFix(latitude: 1, longitude: 2, accuracy: 3, measured: ms - 1)
        XCTAssertTrue(old.usable(ms))
        XCTAssertNil(LivePosition.location(old, ms, lease, up))
        XCTAssertTrue(lease.active(ms, up))
        XCTAssertFalse(lease.active(ms - 1, up))
        XCTAssertFalse(lease.active(ms, up - 1))
        XCTAssertTrue(lease.active(ms + 899999, up + 899999))
        XCTAssertFalse(lease.active(ms + 900000, up))
        XCTAssertFalse(lease.active(ms, up + 900000))
    }

    func testPolesAndDateLineRoundTrip() throws {
        for lat in [-90.0, 90.0] {
            for lon in [-180.0, 180.0] {
                let fix = MapFix(latitude: lat, longitude: lon, accuracy: 2.2, measured: ms)
                let lease = LiveLease(start: ms, uptime: up)
                let event = try XCTUnwrap(LivePosition.location(fix, ms, lease, up))
                var track = LiveTrack()
                XCTAssertFalse(track.accept(event, ms, up))
                XCTAssertTrue(track.accept(received(event.text), ms, up))
                XCTAssertEqual(track.spot(ms, up), LiveSpot(latitude: lat, longitude: lon, accuracy: 3, at: ms/1000))
            }
        }
    }

    func testReorderedRevocationWinsAtEqualTimeAndOnlyForOnePeer() {
        let old = received("L1|\(ms)|1|2|3|\(ms)|1800000900")
        let latest = received("L1|\(ms+1)|3|4|5|\(ms+1)|1800000900")
        var a = LiveTrack(), b = LiveTrack()
        XCTAssertTrue(a.accept(latest, ms+1, up))
        XCTAssertTrue(b.accept(old, ms+1, up))
        XCTAssertFalse(a.accept(old, ms+1, up))
        XCTAssertFalse(a.accept(received(LivePosition.stop(ms).text), ms+1, up))
        XCTAssertTrue(a.accept(received(LivePosition.stop(ms+1).text), ms+1, up))
        XCTAssertFalse(a.accept(latest, ms+1, up))
        XCTAssertNil(a.spot(ms+1, up))
        XCTAssertNotNil(b.spot(ms+1, up))
    }

    func testPointExpiryAndClockRollbackNeverResurrectAnOldPoint() {
        let event = received("L1|\(ms)|1|2|3|\(ms)|1800000900")
        for (wall, elapsed) in [(ms+50000, up), (ms, up+50000), (ms-5001, up)] {
            var track = LiveTrack()
            XCTAssertTrue(track.accept(event, ms, up))
            XCTAssertNotNil(track.spot(ms+49999, up+49999))
            XCTAssertNil(track.spot(wall, elapsed))
            XCTAssertNil(track.spot(ms, up))
        }
        var nearEnd = LiveTrack()
        XCTAssertTrue(nearEnd.accept(received("L1|\(ms)|1|2|3|\(ms)|1800000001"), ms, up))
        XCTAssertNil(nearEnd.spot(ms+1000, up+1000))
    }

    func testInvalidCoordinatesFixAgeAndMalformedBodies() {
        for value in [Double.nan, .infinity, -90.001, 90.001] {
            XCTAssertFalse(MapFix(latitude: value, longitude: 0, accuracy: 1, measured: ms).usable(ms))
        }
        var track = LiveTrack()
        for bad in ["L1|\(ms)|90000001|0|1|\(ms)|1800000900", "L1|\(ms)|0|-180000001|1|\(ms)|1800000900",
                    "L1|\(ms)|0|0|0|\(ms)|1800000900", "L1|\(ms)|0|0|1|\(ms-25001)|1800000900",
                    "L1|\(ms)|0|0|1|\(ms+5001)|1800000900", "L1|\(ms)|0|0|1|\(ms)|1800000901",
                    "S1|\(ms)|other", "S1|overflow", "S1|0"] {
            XCTAssertFalse(track.accept(received(bad), ms, up))
        }
        XCTAssertFalse(track.accept(received("S1|\(ms)", ms/1000 + 1), ms, up))
        XCTAssertFalse(track.accept(received("S1|\(ms)"), ms+50000, up))
        XCTAssertFalse(track.accept(received("S1|\(ms)"), ms-5001, up))
        XCTAssertNil(track.spot(ms, up))
    }
}
