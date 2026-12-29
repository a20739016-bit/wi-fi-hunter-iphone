import XCTest
@testable import Hunter

final class VenueTrackTests:XCTestCase {
    let ids=(0...3).map{VenueTrack.uuid("ABC123",$0,120,0,-59)!}
    func feed(_ v:VenueTrack,_ x:Double,_ y:Double,_ t:Double,_ list:[String],_ limit:Int=4,_ gain:Int=0) {
        for i in 0..<limit {
            let d=hypot((i==1 || i==2 ? 12.0:0)-x,(i<2 ? 12.0:0)-y)
            let db = -59+gain-Int((23*log10(d)).rounded())
            v.sample(list[i].uppercased(),db,t)
        }
    }
    func pair(_ move:Bool=false,_ room:[String]?=nil,_ separation:Double=6)->(VenueTrack,VenueTrack) {
        let a=VenueTrack(),b=VenueTrack()
        for i in 0...45 {
            let t=10+Double(i)/10, y=move ? 3+Double(i)*0.1 : 6
            feed(a,3,y,t,ids)
            feed(b,3+separation,y,t+213,room ?? ids,4,3)
            let l=a.frame(t),r=b.frame(t+213)
            if let l { b.receive(l,t+213) }
            if let r { a.receive(r,t) }
        }
        return (a,b)
    }
    func testStillAndParallelWithoutAnyMotionBaseline() throws {
        for move in [false,true] {
            let (a,b)=pair(move)
            XCTAssertEqual(try XCTUnwrap(a.angle(14.5,0,6)),90,accuracy:13)
            XCTAssertEqual(try XCTUnwrap(b.angle(227.5,0,6)),-90,accuracy:13)
            XCTAssertEqual(try XCTUnwrap(a.angle(14.5,90,6)),0,accuracy:13)
            XCTAssertNil(a.angle(14.5,nil,6))
            XCTAssertNil(a.angle(14.5,0,0.2))
            XCTAssertNil(a.angle(16,0,6))
        }
    }
    func testInvalidLayoutsAndMissingCorners() {
        XCTAssertEqual(ids[0],"86dc5020-52db-4b54-abc1-2300780003ba")
        XCTAssertNil(VenueTrack.uuid("000000",0,120,0,-59))
        XCTAssertNil(VenueTrack.uuid("123ABC",4,120,0,-59))
        XCTAssertNil(VenueTrack.uuid("123ABC",1,120,360,-59))
        let v=VenueTrack()
        for i in 0...50 {
            let t=Double(i)/10
            feed(v,3,6,t,ids,3)
            XCTAssertNil(v.frame(t))
        }
        XCTAssertEqual(v.count(5),3)
        v.sample("invalid",-50,5)
        v.receive("1,abc123078000,0,0,0,0",5)
        XCTAssertNil(v.angle(5,0,6))
        v.sample(VenueTrack.uuid("ABC124",3,120,0,-59)!,-72,5)
        XCTAssertEqual(v.count(5),0)
    }
    func testRejectsWrongRoomClosePairStaleAndReset() {
        let rooms=(0...3).map{VenueTrack.uuid("abc124",$0,120,0,-59)!}
        XCTAssertNil(pair(false,rooms).0.angle(14.5,0,6))
        XCTAssertNil(pair(false,nil,0.4).0.angle(14.5,0,1.9))
        let a=pair().0
        a.receive("999,abc123078000,1,700,400,0",14.5)
        XCTAssertNil(a.angle(14.5,0,6))
        let b=pair().0
        b.reset()
        XCTAssertNil(b.angle(14.5,0,6))
        XCTAssertEqual(b.count(14.5),0)
    }
}

