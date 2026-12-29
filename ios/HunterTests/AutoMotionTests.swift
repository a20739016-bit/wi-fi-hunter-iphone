import XCTest
@testable import Hunter

final class AutoMotionTests:XCTestCase {
    // Two straight paths, different cadences and unrelated boot clocks.
    // Stationary and parallel cases must not produce an arbitrary direction.
    private func pair(_ kind:String="B",parallel:Bool=false)->(AutoMotion,AutoMotion,Int,Int) {
        let a=AutoMotion(), b=AutoMotion()
        var hits=0,accurate=0
        for i in 0...160 {
            let t=Double(i)/10, other=t+213
            let sa=i>0 && i%6==0, sb=i>0 && (parallel ? sa : i%8==4)
            let east=6.0-(parallel ? 0 : Double(i/6)*0.7)
            let north = -3.0+(parallel ? 0 : Double((i+4)/8)*0.7)
            let distance=hypot(east,north)
            let meters=kind=="B" ? pow(10.0,round(23*log10(distance))/23) : distance
            a.motion(90,sa ? 2 : 0.2,true,t)
            b.motion(parallel ? 90 : 0,sb ? 2 : 0.2,true,other)
            a.range(kind,meters,t); b.range(kind,meters,other)
            let aa=a.frame(t),bb=b.frame(other)
            if let aa { b.receive(aa,kind,other) }
            if let bb { a.receive(bb,kind,t) }
            if let s=a.sector(kind,t) {
                hits+=1
                let expected=atan2(east,north)*180/Double.pi-90
                if abs(AutoSector.wrap(s-expected))<=45 { accurate+=1 }
            }
        }
        return (a,b,hits,accurate)
    }
    func testMovingPairAndRadioSources() {
        for k in ["B","W","C"] {
            let (a,b,hits,accurate)=pair(k)
            XCTAssertTrue(a.moving(16) && a.otherMoving(16) && b.otherMoving(229))
            XCTAssertGreaterThan(hits,10,k)
            XCTAssertEqual(hits,accurate,k)
            XCTAssertNotNil(a.sector(k,16))
            XCTAssertNotNil(b.sector(k,229))
            XCTAssertNil(a.sector(k,17.7))
        }
    }
    func testNoDirectionWithParallelTravelOrRotation() {
        XCTAssertEqual(pair(parallel:true).2,0)
        let f=AutoSector()
        for i in 0...30 {
            let t=Double(i)/2
            f.observe("B",0,0,i%2==0 ? 2 : 6,t)
            XCTAssertNil(f.current(t))
        }
    }
    func testAmbiguousMirrorRejectsEvenPreciseRanges() {
        let f=AutoSector()
        for i in 0...25 {
            let t=Double(i)/2
            f.observe("W",t,0,hypot(t-6,5),t)
            XCTAssertNil(f.current(t))
        }
    }
    func testCompassPauseAndStaleSamples() {
        let (a,b,_,_)=pair()
        XCTAssertNotNil(a.sector("B",16))
        XCTAssertNil(a.sector("W",16))
        if let stop=b.frame(229.01,true) { a.receive(stop,"B",16.01) }
        XCTAssertFalse(a.linked(16.02)); XCTAssertNil(a.sector("B",16.02))
        b.motion(0,0,false,229.02)
        XCTAssertNil(b.sector("B",229.02))
        b.clear(); XCTAssertEqual(b.samples,0)
        let (lost,_,_,_)=pair()
        lost.motion(0,1,false,16.01)
        XCTAssertNil(lost.sector("B",16.01)); XCTAssertFalse(lost.compass(16.01))
    }
    func testNoDisplacementWithoutPeerAndBadFrames() {
        let a=AutoMotion()
        for i in 0...40 {
            let t=Double(i)/10
            a.motion(90,i%5==0 ? 2 : 0.1,true,t)
            if let line=a.frame(t) { XCTAssertTrue(line.hasSuffix(",1,0,0,0")) }
        }
        for line in ["x","70,0,0,1,1,1,1,1","1,0,0,1,2,-3001,0,1","2,1,-1,1,1,0,0,0","7,80,0,1,1,0,0,0"] {
            a.receive(line,"B",4)
        }
        XCTAssertFalse(a.linked(4))
        a.receive("3,0,0,1,1,0,0,0","B",4)
        a.receive("2,0,0,1,0,0,0,0","B",4.1)
        XCTAssertTrue(a.linked(4.1))
        a.receive("4,1,0,1,2,0,0,1","B",4.3)
        XCTAssertFalse(a.measured(4.3))
    }
    func testMutualRadarRequiredForMotionPackets() throws {
        let a=RadarLink(),b=RadarLink()
        let raw=Data("1,0,0,1,1,0,0,0".utf8)
        a.begin(0,"I");b.receive(a.frame(0),0)
        XCTAssertNil(a.packet("M2",raw,0))
        b.begin(1,"A");a.receive(b.frame(1),1);b.receive(a.frame(1),1)
        let packet=String(decoding:try XCTUnwrap(a.packet("M2",raw,1.1)),as:UTF8.self)
        XCTAssertEqual(b.decode(packet,1.1)?.1,raw)
        XCTAssertNil(a.decode(packet,1.1))
        a.disable();b.receive(a.frame(2),2)
        XCTAssertNil(b.decode(packet,2))
    }
}
