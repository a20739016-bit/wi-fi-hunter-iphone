import Foundation

/// A QR identifies a single showing, never a public profile or device.
/// Only V3 messages inside the mutually acknowledged WHD2 channel reach this class.
final class OpticalTrack {
    private(set) var mode=0
    private(set) var code:String?
    private var theirCode:String?
    private var serial=0, last=0, sent=[Int:Double]()
    private var advertised = -100.0, transmitted = -100.0
    private var first:Double?, direction:Double?, north:Double?
    private var frameAt = -100.0
    private(set) var fixedAt = -100.0
    private var dirty=false
    private static func valid(_ text:String)->Bool {
        text.utf8.count==21 && text.hasPrefix("WH19-") && text.utf8.dropFirst(5).allSatisfy{ (48...57).contains($0) || (65...70).contains($0) }
    }
    private func lose() {
        first=nil; direction=nil; north=nil; frameAt = -100; fixedAt = -100
    }
    func select(_ value:Int) {
        guard (0...2).contains(value) else { return }
        mode=value; lose(); sent=[:]; dirty=true; transmitted = -100
        let random=UUID().uuidString.replacingOccurrences(of:"-",with:"")
        code=value==1 ? "WH19-"+String(random.suffix(16)) : nil
    }
    func expected(_ t:Double)->String? {
        guard mode==2,(0...2.6).contains(t-advertised) else { return nil }
        return theirCode
    }
    // Require two distinct, recent and consistent detections before acquisition.
    func observe(_ text:String,_ degrees:Double,_ stamp:Double,_ t:Double,_ course:Double?) {
        guard mode==2,let target=expected(t),text==target,
              (-55.0...55.0).contains(degrees),(-0.02...0.42).contains(t-stamp),stamp-frameAt>=0.035 else { return }
        if let prior=first,stamp-frameAt<=0.65,abs(prior-degrees)<=10 {
            let value=(degrees*2+prior)/3
            direction=value; fixedAt=stamp
            north=course.flatMap { $0.isFinite ? AutoSector.wrap($0+value+180) : nil }
        } else { direction=nil; north=nil }
        first=degrees;frameAt=stamp
    }
    func angle(_ t:Double,_ course:Double?)->Double? {
        guard (0...0.8).contains(t-fixedAt) else { return nil }
        if mode==2, expected(t) != nil { return direction }
        if mode==1,let n=north,let h=course,h.isFinite { return AutoSector.wrap(n-h) }
        return nil
    }
    /// Offer, sight (a reciprocal magnetic bearing), or close. Peer timestamps
    /// are never trusted. A sight echoes one of our recent marker offers.
    func frame(_ t:Double)->String? {
        guard t.isFinite else { return nil }
        let cadence=mode==1 ? 0.48 : 0.23
        guard dirty || (mode != 0 && t-transmitted>=cadence) else { return nil }
        dirty=false; transmitted=t; serial+=1
        if mode==1,let value=code {
            sent=sent.filter{ t-$0.value<2 }
            sent[serial]=t
            return "\(serial),P,\(value),0,0"
        }
        if mode==2,let value=expected(t),let n=north,direction != nil,
           (0...0.45).contains(t-fixedAt),t-advertised<=1.5 {
            return "\(serial),S,\(value),\(last),\(Int((n*10).rounded()))"
        }
        return "\(serial),X,-,0,0"
    }
    func receive(_ line:String,_ t:Double) {
        guard t.isFinite,line.utf8.count<=58 else { return }
        let p=line.components(separatedBy:",")
        guard p.count==5,let seq=Int(p[0]),seq>last,seq<=1000000,
              let echo=Int(p[3]),let angle=Int(p[4]) else { return }
        switch p[1] {
        case "P":
            guard Self.valid(p[2]),echo==0,angle==0 else { return }
            if theirCode != p[2] || t-advertised>2.6 || mode==1 { lose() }
            theirCode=p[2];advertised=t
        case "S":
            guard mode==1,p[2]==code,let issued=sent[echo],(0...1.65).contains(t-issued),
                  (-1800...1800).contains(angle) else { return }
            north=Double(angle)/10;fixedAt=t
        case "X":
            guard p[2]=="-",echo==0,angle==0 else { return }
            theirCode=nil;lose()
        default: return
        }
        last=seq
    }
}
