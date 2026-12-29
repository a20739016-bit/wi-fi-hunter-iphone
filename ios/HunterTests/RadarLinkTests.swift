import XCTest
@testable import Hunter

final class RadarLinkTests: XCTestCase {
    func testRadarSlotsFollowPublicationNotRank() {
        let s=RadarSlots()
        let p=s.assign(["u:1","v:2","w:3","x:4"])
        XCTAssertEqual(Set(p.values).count,4)
        XCTAssertEqual(s.assign(["x:4","w:3","v:2","u:1","y:5"]),p)
        let after=s.assign(["u:6","w:3","v:2","x:4"])
        XCTAssertEqual(after["u:6"],p["u:1"]);XCTAssertNil(after["u:1"])
        XCTAssertTrue(s.assign([]).isEmpty)
    }
    func testApproachAndRetreatWithoutFalseBearing() {
        for w in [272.0,378.0,698.0] {
            for i in 0...3 {
                let near=radarPoint(i,0.2,nil,w,260,false)
                let far=radarPoint(i,23,nil,w,260,false)
                XCTAssertEqual(far.0,radarPoint(i,23,67,w,260,false).0)
                XCTAssertLessThan(hypot(near.0,near.1),hypot(far.0,far.1))
                XCTAssertTrue(abs(far.0)+54<=w/2 && abs(far.1)+38<=130)
                XCTAssertTrue(abs(near.0)>54 && abs(near.1)>52)
            }
        }
        XCTAssertEqual(radarPoint(0,4,nil,360,260,true).0,0)
        XCTAssertGreaterThan(radarPoint(0,4,90,360,260,true).0,60)
        XCTAssertLessThan(radarPoint(0,4,-90,360,260,true).0,-60)
        XCTAssertEqual(radarPoint(0,nil,90,360,260,true).0,0)
    }
    func testDirectionExpiresBeforeDistance() {
        let f=RadioFilter()
        f.measure("U",4,179,1.0);f.measure("U",4,-179,1.1)
        XCTAssertTrue(f.best(1.2)!.summary.contains("позади"))
        XCTAssertNil(f.best(2.2)!.angle)
        f.measure("U",4,25,2.4);f.measure("U",4,25,2.5)
        f.measure("U",4,25,2.6);XCTAssertNotNil(f.best(2.6)?.angle)
        f.measure("U",4,nil,2.7);f.measure("U",4,25,2.8)
        XCTAssertNil(f.best(2.8)!.angle)
        f.measure("U",4,25,2.9);XCTAssertNotNil(f.best(2.9)?.angle)
        f.measure("U",4,55,1.2);XCTAssertEqual(f.best(2.9)!.angle!,25,accuracy:0.01)
        XCTAssertNil(f.best(6.0))
    }
    func testBluetoothTrendAndLoss() {
        let s=SearchSignal()
        for i in 0...6 {
            s.record(SearchSignal.name(1),i<3 ? -79 : -61,Double(i)*0.2)
            s.record(SearchSignal.name(2),i<3 ? -61 : -79,Double(i)*0.2)
            s.record(SearchSignal.name(3),i==5 ? -100 : -61,Double(i)*0.2)
        }
        XCTAssertEqual(s.trend(1,1.3),"Ближе");XCTAssertEqual(s.trend(2,1.3),"Дальше")
        XCTAssertEqual(s.trend(3,1.3),"");XCTAssertEqual(s.trend(1,3.8),"")
        XCTAssertNil(roughMeters(s.score(1,10)))
        XCTAssertEqual(roughLabel(nil),"Нет замера")
    }
    func testRadioConsent() {
        let a=RadarLink(),b=RadarLink()
        a.begin(0,"IU"); b.receive(a.frame(0),0)
        XCTAssertFalse(b.live(0));XCTAssertNil(a.packet("NI",Data([1]),0))
        b.begin(1,"AUR");a.receive(b.frame(1),1)
        b.receive(a.frame(1),1);XCTAssertTrue(b.live(1))
        a.filter.measure("U",4.25,22,1);a.filter.measure("U",4.25,24,1.1)
        b.receive(a.frame(1.2),1.2)
        XCTAssertEqual(b.reading(1.2)?.meters,4.25)
        XCTAssertNil(b.reading(1.2)?.angle)
        let token=String(data:a.packet("NI",Data([9]),2)!,encoding:.utf8)!
        XCTAssertEqual(b.decode(token,2)?.1,Data([9]))
        XCTAssertNil(a.decode(token,2))
        a.disable();b.receive(a.frame(2),2)
        XCTAssertFalse(b.enabled);XCTAssertNil(b.decode(token,2))
        b.begin(3,"A");b.expire(123);XCTAssertFalse(b.enabled)
    }
    func testNoise() {
        let f=RadioFilter()
        for i in 0...6 {f.signal(i==3 ? -89 : -62,Double(i)*0.2)}
        XCTAssertTrue(f.calibrate(1.3));f.signal(-62,1.5)
        XCTAssertEqual(f.best(1.5)?.meters,1)
        f.measure("U",3,16,2);f.measure("U",90,14,2.1);f.measure("U",3,15,2.2)
        XCTAssertEqual(f.best(2.2)?.meters,3);XCTAssertEqual(f.best(2.2)!.angle!,15,accuracy:0.1)
        f.measure("U",4,nil,2.3);XCTAssertNil(f.best(2.3)?.angle)
        f.measure("U",Double.nan,45,2.4);XCTAssertNil(f.best(9))
    }
    func testHighSignal() {
        let f=RadioFilter(),s=SearchSignal()
        for i in 0...4 { f.signal(-8,Double(i)*0.2);s.record(SearchSignal.name(3),-8,Double(i)*0.2) }
        XCTAssertTrue(f.best(1)!.summary.contains("очень сильный сигнал"))
        XCTAssertNil(f.best(1)?.angle);XCTAssertFalse(f.calibrate(1))
        XCTAssertEqual(s.score(3,1),-8)
        f.signal(127,10);XCTAssertNil(f.best(10))
    }
    func testProximity() {
        let s=SearchSignal()
        XCTAssertEqual(SearchSignal.name(-1),"eddb985c-da2e-40be-ffff-ffffffffffff")
        for i in 0...4 {s.record(SearchSignal.name(1),i==1 ? -93 : -49,Double(i));s.record(SearchSignal.name(2),-77,Double(i))}
        XCTAssertGreaterThan(s.score(1,5),s.score(2,5));XCTAssertEqual(s.score(1,12),-200)
    }
    func testThreeAnswers() {
        let now:Int64=29000000
        var d=RequestDraft.prepare(Card(category:"social",action:"together",topic:"Хочу выпить кофе",createdAtMinutes:now,utcOffsetMinutes:180))
        d.pickTime("now",now:now);d.budgetMode="unspecified";d.reviewed=true
        XCTAssertEqual(d.confirm(now:now)?.confirmed?.timeEnd,now+60)
        d.pickTime("tomorrow",now:now)
        XCTAssertEqual(d.selection().timeEnd! - d.selection().timeStart!,1440)
    }
}
