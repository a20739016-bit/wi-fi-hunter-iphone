import XCTest
import Foundation
@testable import Hunter

final class GeoTrackTests: XCTestCase {
    let a = GeoTrack(), b = GeoTrack()
    private func swap(_ t: Double) {
        let x = a.frame(t)!, y = b.frame(t + 213)!
        a.receive(y,t)
        b.receive(x,t+213)
    }
    private func start() {
        swap(0)
        XCTAssertFalse(a.paired(0))
        swap(1)
        XCTAssertTrue(a.paired(1))
    }
    func testHandshakeOnlyUntilReciprocalEchoAndNoReplayAfterClose() {
        a.position(51, 10, 1, 0)
        XCTAssertEqual(a.frame(0),"1,0,C")
        XCTAssertNil(a.frame(0.5))
        a.receive("1,0,C",0)
        XCTAssertEqual(a.frame(1),"2,1,C")
        a.receive("2,1,C",1)
        XCTAssertTrue(a.paired(1))
        XCTAssertEqual(a.frame(2),"3,2,P,0,0,10,2000")
        a.receive("3,0,X",2)
        XCTAssertFalse(a.paired(2))
        a.receive("2,1,C",2)
        a.receive("4,3,C",2)
        XCTAssertFalse(a.paired(2))
        XCTAssertTrue(a.frame(3)!.hasSuffix(",C"))
    }
    func testAllHeadingsAndEastAcrossAntimeridian() {
        start()
        a.position(0,179.9999,2,2)
        b.position(0,-179.9999,2,215)
        b.course(0,4,215)
        swap(2)
        XCTAssertEqual(b.fix(215)!.angle,-90,accuracy:0.01)
        for i in 0..<360 {
            a.course(Double(i),5,2)
            let x = a.fix(2)!
            XCTAssertEqual(x.distance,22.239,accuracy:0.01)
            XCTAssertEqual(x.angle,Double((630-i)%360-180),accuracy:0.01)
        }
        XCTAssertNil(a.fix(5))
        XCTAssertTrue(a.frame(5)!.hasSuffix(",C"))
    }
    func testDoNotInventAngles() {
        start()
        a.position(51,10,2,2)
        b.position(51.0002,10,3,215)
        swap(2)
        XCTAssertNil(a.fix(2))
        a.course(0,21,2)
        XCTAssertNil(a.fix(2))
        a.course(359,4,2)
        XCTAssertEqual(a.fix(2)?.angle,1)
        a.course(1,4,2)
        XCTAssertEqual(a.fix(2)?.angle,-1)
        a.position(51,10,15,2)
        XCTAssertNil(a.fix(2))
        a.position(51.00019,10,1,2)
        XCTAssertNil(a.fix(2))
        a.position(51,10,1,2)
        XCTAssertNotNil(a.fix(2))
        a.position(.nan,10,1,2)
        XCTAssertNil(a.fix(2))
        a.position(51,10,1,2)
        b.position(0,0,-1,216)
        swap(3)
        XCTAssertNil(a.fix(3))
    }
    func testMalformedInputStaleAndSeparatedPoints() {
        start()
        a.position(0,0,2,2)
        a.course(0,3,2)
        for payload in ["", "3,2,P,0,100,10", "4,2,P,1000000,100,10,0", "5,2,P,0,100,0,0",
                        "6,2,P,0,100,10,-1", "7,2,P,0,100,10,3001", "8,0,P,0,100,10,0", "9999999999999999,2,C"] {
            a.receive(payload,2)
            XCTAssertNil(a.fix(2))
        }
        a.receive("3,2,P,0,90000,10,0",2)
        XCTAssertNil(a.fix(2))
        a.receive("4,2,P,0,100,10,0",2)
        XCTAssertNotNil(a.fix(2))
        a.receive("5,2,P,0,100,10,3000",3)
        XCTAssertNil(a.fix(3))
        _ = a.close()
        XCTAssertFalse(a.paired(3))
    }
}

