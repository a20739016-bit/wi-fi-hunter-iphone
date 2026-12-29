import XCTest
@testable import Hunter

final class OpticalTrackTests:XCTestCase {
    func testStationaryPairWithAndWithoutCompass() throws {
        let marker=OpticalTrack(),camera=OpticalTrack()
        marker.select(1);camera.select(2)
        let code=try XCTUnwrap(marker.code)
        camera.receive(try XCTUnwrap(marker.frame(500)),10)
        XCTAssertEqual(camera.expected(10),code)
        camera.observe(code,11,10.05,10.06,nil)
        XCTAssertNil(camera.angle(10.06,nil))
        camera.observe(code,11,10.22,10.23,nil)
        XCTAssertEqual(camera.angle(10.25,nil),11)
        marker.receive(try XCTUnwrap(camera.frame(10.25)),500.25)
        XCTAssertNil(marker.angle(500.3,25))
        camera.observe(code,11,10.47,10.49,350)
        marker.receive(try XCTUnwrap(camera.frame(10.5)),500.5)
        XCTAssertEqual(try XCTUnwrap(marker.angle(500.51,25)),156,accuracy:0.01)
        XCTAssertNil(marker.angle(500.51,nil))
        XCTAssertNil(camera.angle(11.5,350))
        XCTAssertNil(marker.angle(501.5,25))
    }
    func testWrongCodeReplaysAndWithdrawal() throws {
        let a=OpticalTrack(),b=OpticalTrack()
        a.select(1);b.select(2)
        let code=try XCTUnwrap(a.code), offer=try XCTUnwrap(a.frame(0))
        b.receive(offer,0)
        b.observe("WH19-0000000000000000",5,0.1,0.1,0)
        b.observe(code,5,0.2,0.2,0)
        b.observe(code,5,0.2,0.3,0)
        XCTAssertNil(b.angle(0.3,0))
        b.observe(code,5,0.4,0.4,0)
        XCTAssertEqual(b.angle(0.4,0),5)
        let sight=try XCTUnwrap(b.frame(0.4))
        a.receive(sight,0.4); XCTAssertNotNil(a.angle(0.4,0))
        a.select(0); b.receive(try XCTUnwrap(a.frame(0.5)),0.5)
        b.receive(offer,0.6)
        XCTAssertNil(b.expected(0.6));XCTAssertNil(b.angle(0.6,nil))
        a.select(1);XCTAssertNotEqual(a.code,code)
        a.receive(sight,0.7);XCTAssertNil(a.angle(0.7,0))
    }
    func testRejectsStaleAndInconsistentDetections() throws {
        let a=OpticalTrack(),b=OpticalTrack()
        a.select(1);b.select(2)
        let code=try XCTUnwrap(a.code)
        b.receive(try XCTUnwrap(a.frame(1)),1)
        b.observe(code,15,1,1.8,nil);b.observe(code,15,1.8,1.81,nil)
        b.observe(code,-25,2,2,nil)
        XCTAssertNil(b.angle(2,nil))
        b.observe(code,-25,2.1,2.11,nil)
        XCTAssertEqual(b.angle(2.2,nil),-25)
        XCTAssertNil(b.expected(4))
        XCTAssertNil(b.angle(4,nil))
    }
    private func track(_ parallel:Bool,diverge:Bool=false)->[Int:Double] {
        let a=AutoMotion(),b=AutoMotion()
        var values=[Int:Double]()
        for i in 0...160 {
            let t=Double(i)/10
            let step=parallel && i>0 && i%6==0
            a.motion(90,step ? 2 : 0.1,true,t)
            b.motion(diverge && i>32 ? 270 : 90,step ? 2 : 0.1,true,t+50)
            a.range("B",3,t); b.range("B",3,t+50)
            let one=a.frame(t),two=b.frame(t+50)
            if let one { b.receive(one,"B",t+50) }
            if let two { a.receive(two,"B",t) }
            if i==30 { a.remember(10,"B",3,t) }
            if let h=a.retained("B",t) { values[i]=h }
        }
        return values
    }
    func testStationaryAndParallelHoldRequiresAnAnchor() throws {
        for parallel in [false,true] {
            let data=track(parallel)
            XCTAssertNil(data[22])
            XCTAssertEqual(try XCTUnwrap(data[100]),10,accuracy:0.01)
            XCTAssertNil(data[155])
        }
        XCTAssertNil(track(true,diverge:true)[58])
    }
    func testOpticalEnvelopeRequiresLivePair() throws {
        let a=RadarLink(),b=RadarLink(),v=OpticalTrack()
        v.select(1)
        let data=Data(try XCTUnwrap(v.frame(1)).utf8)
        a.begin(1,"I");b.receive(a.frame(1),1)
        XCTAssertNil(a.packet("V3",data,1))
        b.begin(2,"A");a.receive(b.frame(2),2);b.receive(a.frame(2),2)
        let wire=String(decoding:try XCTUnwrap(a.packet("V3",data,2)),as:UTF8.self)
        XCTAssertEqual(b.decode(wire,2)?.1,data)
        XCTAssertNil(a.decode(wire,2))
        a.disable();b.receive(a.frame(3),3)
        XCTAssertNil(b.decode(wire,3))
    }
}
