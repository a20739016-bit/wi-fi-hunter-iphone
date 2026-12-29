import XCTest
@testable import Hunter

final class WalkDirectionTests:XCTestCase {
    // 10 Hz samples with separate walking, turning and stopped phases.
    private func survey(_ kind:String="B",_ side:Double=1,_ a:Double = -76,_ b:Double = -74,_ c:Double = -69,
                        noSteps:Bool=false, jump:Bool=false, noisy:Bool=false, initial:Double=0) -> WalkDirection {
        let w=WalkDirection()
        w.start(kind,0)
        for i in 1...130 {
            let t=Double(i)/10
            let yaw=initial+side*90*min(1,max(0,(t-5.8)/1.2))
            let step = !noSteps && [22,29,36,90,97,104].contains(i)
            w.motion(yaw,step ? 2.4 : 0.1,true,t)
            let value=i<30 ? a : i<98 ? (jump && i>=68 ? b-12 : b) : c
            let meters=kind=="B" ? pow(10.0,(-59-value)/23.0) : value
            w.range(kind,noisy && i%2==0 ? meters*2 : meters,t)
        }
        return w
    }
    func testBluetoothSectorRotatesAndExpires() throws {
        let w=survey()
        let s=try XCTUnwrap(w.sector(13))
        XCTAssertEqual(s,-34,accuracy:4)
        w.motion(42,0.12,true,13.2)
        XCTAssertEqual(try XCTUnwrap(w.sector(13.2)),s+48,accuracy:0.01)
        XCTAssertNil(w.sector(14))
        for i in 131...260 {
            let t=Double(i)/10
            w.motion(42,0.1,true,t); w.range("B",2.7,t)
        }
        XCTAssertFalse(w.active)
        XCTAssertNil(w.sector(26))
    }
    func testEitherTurnAndNorthWrap() throws {
        XCTAssertEqual(try XCTUnwrap(survey("B",-1,initial:8).sector(13)),34,accuracy:4)
        XCTAssertEqual(try XCTUnwrap(survey(initial:345).sector(13)),-34,accuracy:4)
    }
    func testMetricRanging() throws {
        for kind in ["W","C"] {
            let a=hypot(4.0,4.1),b=hypot(4.0,2.0),c=hypot(1.9,2.0)
            let s=try XCTUnwrap(survey(kind,1,a,b,c).sector(13))
            XCTAssertEqual(s,atan2(-2.0,1.9)*180/Double.pi,accuracy:0.01)
        }
    }
    func testRejectsRotationOnlyFlatSignalAndUnstableRanges() {
        for w in [survey(noSteps:true),survey("B",1,-71,-71,-71),survey(jump:true),
                  survey(noisy:true),survey("W",1,15,2,1),survey("U")] {
            XCTAssertNil(w.sector(13))
        }
    }
    func testRejectsMovementTiltSignalLossAndCancellation() {
        let w=survey(); w.motion(90,2.5,true,13.1); XCTAssertNil(w.sector(13.1))
        let tilted=survey(); tilted.motion(90,0,false,13.1); XCTAssertNil(tilted.sector(13.1))
        let missing=survey(); missing.tick(16.2); XCTAssertFalse(missing.active)
        let reset=survey(); reset.cancel(); XCTAssertNil(reset.sector(13))
        let away=survey()
        for i in 131...143 {
            let t=Double(i)/10
            away.motion(90,0.1,true,t); away.range("B",8.0,t)
        }
        XCTAssertFalse(away.active)
    }
    func testSourceLockAndDescription() {
        let w=WalkDirection(); w.start("W",0)
        for i in 1...34 {
            let t=Double(i)/10
            w.motion(45,0,true,t); w.range("B",3,t)
        }
        XCTAssertFalse(w.active)
        let r=RadarReading(source:"B",meters:2.7,angle:nil,at:1,sector:-34)
        XCTAssertTrue(r.summary.contains("впереди слева"))
        XCTAssertFalse(r.summary.contains("°"))
    }
}
