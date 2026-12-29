import Foundation

/// One instance per mutually approved WHI2 session. M2 is enclosed in WHD2,
/// never in public advertisements. Neither GPS fixes nor sensor streams are sent.
final class AutoMotion {
    private struct Sample { let t:Double, x:Double, y:Double }
    private var ranges=[String:[Sample]]()
    private var steps=[Sample]()
    private let fit=AutoSector()
    private var x=0.0, y=0.0, heading=0.0
    private var last = -100.0, steady = -100.0, lastStep = -100.0
    private var valid=false, armed=false
    private var serial=0, peerSerial=0, epoch=1, peerEpoch=0
    private var heard = -100.0, paired = -100.0, lastSent = -100.0
    private var peerReady=false, peerWalking=false
    private var sent=[Int:Double]()
    private var previous=Sample(t:-100,x:0,y:0)

    // A previous bearing can be carried only while *both* phones continue
    // reporting compatible displacements. A constant RSSI alone is insufficient.
    private struct Anchor { let az:Double, x:Double, y:Double, meters:Double, at:Double, kind:String }
    private var anchor:Anchor?
    private var pairedAt = -100.0
    private func forget() { anchor=nil; pairedAt = -100; fit.reset() }
    func course(_ t:Double)->Double? { compass(t) ? heading : nil }
    func remember(_ angle:Double,_ kind:String,_ meters:Double,_ t:Double) {
        guard angle.isFinite,compass(t),measured(t),t-pairedAt<1, (0.7...40).contains(meters),
              fit.source==kind else { return }
        anchor=Anchor(az:AutoSector.wrap(heading+angle),x:previous.x-x,y:previous.y-y,meters:meters,at:t,kind:kind)
    }
    func retained(_ kind:String,_ t:Double)->Double? {
        guard let a=anchor,kind==a.kind,compass(t),measured(t),t-pairedAt<=1.05,
              (0...12).contains(t-a.at),hypot(previous.x-x-a.x,previous.y-y-a.y)<0.94 else { return nil }
        return AutoSector.wrap(a.az-heading)
    }
    private func refreshAnchor(_ kind:String,_ dx:Double,_ dy:Double,_ d:Double,_ t:Double) {
        if let a=anchor {
            let mismatch=abs(d-a.meters)>max(0.65,a.meters*(kind=="B" ? 0.32 : 0.16))
            if kind != a.kind || t-pairedAt>1.1 || mismatch || hypot(dx-a.x,dy-a.y)>=0.94 || t-a.at>12 {
                anchor=nil
            }
        }
        pairedAt=t
        if let az=fit.current(t),d>=0.7 {
            anchor=Anchor(az:az,x:dx,y:dy,meters:d,at:t,kind:kind)
        }
    }
    func clear() {
        valid=false; armed=false; lastStep = -100; paired = -100; last = -100
        x=0; y=0; steps=[]; ranges=[:]; epoch+=1; forget()
        peerWalking=false; peerReady=false; sent=[:]; lastSent = -100
    }
    func resetRange() { ranges=[:]; forget() }
    func compass(_ t:Double)->Bool { valid && t-last<=0.48 && t-steady>=0.32 }
    func linked(_ t:Double)->Bool { peerReady && t-heard<=1.65 }
    func moving(_ t:Double)->Bool { compass(t) && t-lastStep<1.6 }
    func otherMoving(_ t:Double)->Bool { linked(t) && t-paired<1.35 && peerWalking }
    func measured(_ t:Double)->Bool { linked(t) && t-paired<1.35 }
    var samples:Int { fit.count }

    func motion(_ direction:Double,_ acceleration:Double,_ quality:Bool,_ t:Double) {
        guard t.isFinite,t>last else { return }
        guard direction.isFinite,acceleration.isFinite,quality,acceleration>=0,acceleration<18 else {
            if valid { clear() }
            last=t; return
        }
        if valid && t-last>0.6 { clear() }
        if !valid {
            steady=t; valid=true
            steps=[Sample(t:t,x:0,y:0)]
        }
        last=t; heading=AutoSector.wrap(direction)
        if acceleration<0.72 { armed=true }
        guard armed,acceleration>=1.35,t-lastStep>=0.39,t-steady>=0.32 else { return }
        armed=false; lastStep=t
        // Short-term pedestrian dead reckoning, with the top of the phone
        // assumed to face the direction of walking. No prescribed route.
        x+=0.70*sin(heading * .pi / 180); y+=0.70*cos(heading * .pi / 180)
        steps.append(Sample(t:t,x:x,y:y))
        if steps.count>12 { steps.removeFirst() }
    }
    func range(_ kind:String,_ meters:Double,_ t:Double) {
        guard ["B","C","W"].contains(kind),(0.1...150).contains(meters),t.isFinite else { return }
        var a=ranges[kind] ?? []
        if let end=a.last,t-end.t<0.075 { return }
        a=a.filter { t-$0.t<=2 }; a.append(Sample(t:t,x:meters,y:0)); ranges[kind]=a
    }
    func sector(_ kind:String,_ t:Double)->Double? {
        guard compass(t),measured(t),kind==fit.source,let az=fit.current(t),let end=ranges[kind]?.last,
              t-end.t<=0.9 else { return nil }
        return AutoSector.wrap(az-heading)
    }

    /// seq, echo, echo delay (ms), local track epoch, status, east/north (dm), recent step
    /// status 0 paused, 1 capability only, 2 paired displacement.
    func frame(_ t:Double,_ paused:Bool=false)->String? {
        guard t.isFinite,paused || t-lastSent>=0.38 else { return nil }
        if !paused && !linked(t) && t-lastSent<0.95 { return nil }
        lastSent=t; serial+=1
        sent=sent.filter { t-$0.value<2.5 }
        if !paused { sent[serial]=t }
        let status=paused ? 0 : (linked(t) && compass(t) ? 2 : 1)
        let east=status==2 ? Int((x*10).rounded()) : 0
        let north=status==2 ? Int((y*10).rounded()) : 0
        let delay=Int(min(3000,max(0,(t-heard)*1000)).rounded())
        let walk=status==2 && moving(t) ? 1 : 0
        return [serial,peerSerial,delay,epoch,status,east,north,walk].map { String($0) }.joined(separator:",")
    }

    func receive(_ line:String,_ kind:String,_ t:Double) {
        guard line.utf8.count<=75,t.isFinite else { return }
        let parts=line.split(separator:",",omittingEmptySubsequences:false)
        let f=parts.compactMap { Int($0) }
        guard parts.count==8, f.count==8, (1...1000000).contains(f[0]), f[0]>peerSerial,
              (0...serial).contains(f[1]),(0...3000).contains(f[2]),(1...1000000).contains(f[3]),
              f[3]>=peerEpoch,(0...2).contains(f[4]),(-3000...3000).contains(f[5]),(-3000...3000).contains(f[6]),
              (0...1).contains(f[7]), f[4]==2 || (f[5]==0 && f[6]==0 && f[7]==0) else { return }
        if f[3] != peerEpoch || t-heard>1.65 || f[4] != 2 {
            forget(); paired = -100; peerWalking=false
        }
        heard=t; peerSerial=f[0]; peerEpoch=f[3]; peerReady=f[4]>0
        guard f[4]==2,compass(t),let echo=sent[f[1]] else { return }
        let rtt=t-echo-Double(f[2])/1000
        guard (-0.015...1.0).contains(rtt),t-echo<=2.1 else { forget();return }
        let at=t-max(0,rtt)*0.5
        let peer=Sample(t:at,x:Double(f[5])/10,y:Double(f[6])/10)
        if paired>0 {
            let dt=at-previous.t
            if dt<0.18 { return }
            if hypot(peer.x-previous.x,peer.y-previous.y)>0.88+dt*2.35 {
                forget(); paired = -100; return
            }
        }
        previous=peer; paired=t; peerWalking=f[7]==1
        guard let local=steps.last(where: { $0.t<=at }),let levels=ranges[kind] else { return }
        let near=levels.filter { abs($0.t-at)<(kind=="B" ? 0.48 : 0.5) }
        guard near.count >= (kind=="B" ? 2 : 1),let recent=near.last,
              recent.t>at-0.42 else { return }
        let values=near.map{$0.x}.sorted()
        let cut=values.count/5, d=values[values.count/2]
        guard values[values.count-1-cut]-values[cut]<=max(0.65,d*(kind=="B" ? 0.7 : 0.25)) else {
            forget();return
        }
        fit.observe(kind,peer.x-local.x,peer.y-local.y,d,at)
        refreshAnchor(kind,peer.x-local.x,peer.y-local.y,d,at)
    }
}
