import XCTest
@testable import Hunter

final class RequestGuideTests: XCTestCase {
    let now:Int64 = 29_000_000
    private func answer(_ c:String,_ id:String,_ mode:String,_ seller:Bool=false,_ price:Int=0) -> RequestDraft {
        let together=RequestGuide.timeLast(c)
        let a=together ? "together" : seller ? "offer":"need"
        let source=Card(category:c,action:a,topic:"Выбрать тему",createdAtMinutes:now,utcOffsetMinutes:180)
        var d=RequestDraft(source:source)
        d.topicId=id;d.mode=mode;d.allowGeneralMaster=true
        if id=="custom" {d.customTopic="Квант"}
        d.pickTime(together ? "now":"any",now:now)
        d.budgetMode="unspecified"
        let prices=RequestGuide.prices(id,c,a)
        if !together {
            d.pickPrice(prices[price])
            XCTAssertTrue(d.priceSelected(prices[price]))
            XCTAssertFalse(d.priceSelected(prices[1-price]))
        }
        d.reviewed=true
        return d
    }
    func testEveryBranchFitsAndMatches() throws {
        let all=SemanticCatalog.concepts.map{($0.category,$0.id)} + ["social","services","goods","work","activities"].map{($0,"custom")}
        XCTAssertEqual(all.count,32)
        for (c,id) in all {
            let modes=RequestGuide.choices(id,c)
            XCTAssertGreaterThanOrEqual(modes.count,3)
            for mode in modes+[RequestGuide.any] {
                let left=try XCTUnwrap(answer(c,id,mode).confirm(now:now),id)
                let right=try XCTUnwrap(answer(c,id,mode,true).confirm(now:now),id)
                let packet=try PublicPreview.create(left,now:now,nonce:11).encode(now:now)
                XCTAssertLessThanOrEqual(packet.count,131)
                let decoded=try XCTUnwrap(PublicPreview.decode(packet,now:now))
                XCTAssertTrue(PublicPreview.sameCard(left,decoded.card))
                XCTAssertTrue(decoded.card.matching(right,nowMinutes:now).matched,id+" "+mode)
            }
            let left=try XCTUnwrap(answer(c,id,modes[0]).confirm(now:now))
            let other=try XCTUnwrap(answer(c,id,modes[1],true).confirm(now:now))
            XCTAssertEqual(left.matching(other,nowMinutes:now).status,"no_match")
            let any=try XCTUnwrap(answer(c,id,RequestGuide.any,true).confirm(now:now))
            XCTAssertTrue(left.matching(any,nowMinutes:now).matched)
            XCTAssertTrue(any.matching(left,nowMinutes:now).matched)
            if !RequestGuide.timeLast(c) {
                let expensive=try XCTUnwrap(answer(c,id,modes[0],true,1).confirm(now:now))
                XCTAssertEqual(left.matching(expensive,nowMinutes:now).status,"no_match")
                XCTAssertFalse(left.matching(left,nowMinutes:now).matched)
            }
        }
    }
    func testFlexibleChoicePreservesOtherLimits() throws {
        var a=answer("activities","chess",RequestGuide.any)
        var b=answer("activities","chess","Блиц")
        b.pickTime("tomorrow",now:now)
        let later=try XCTUnwrap(b.confirm(now:now))
        XCTAssertFalse(try XCTUnwrap(a.confirm(now:now)).matching(later,nowMinutes:now).matched)
        a.pickTime("tomorrow",now:now);a.feature="Парк";b.feature="Клуб"
        let x=try XCTUnwrap(a.confirm(now:now)), y=try XCTUnwrap(b.confirm(now:now))
        XCTAssertFalse(x.matching(y,nowMinutes:now).matched)
    }
    func testUnitsAndRoles() {
        let d=answer("work","waiter","Банкет")
        XCTAssertEqual(d.unit,"shift")
        XCTAssertEqual(d.selection().maxKopecks,200000)
        XCTAssertEqual(RequestGuide.role("work","offer"),"Ищу работу")
        XCTAssertEqual(answer("work","courier","Пешком",true).unit,"hour")
        XCTAssertEqual(answer("goods","bicycle","Городской").selection().maxKopecks,1500000)
    }
}
