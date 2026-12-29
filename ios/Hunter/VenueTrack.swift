import Foundation

/// Four calibrated service UUIDs, clockwise from the top left. The square's
/// vertical axis points at the configured clockwise magnetic bearing.
final class VenueTrack {
    static let prefix="86dc5020-52db-4b54-"
    static func uuid(_ room:String,_ corner:Int,_ sideDm:Int,_ bearing:Int,_ reference:Int)->String? {
        guard room.utf8.count==6,room.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              room != "000000",(0...3).contains(corner),(40...400).contains(sideDm),
              (0...359).contains(bearing),(-95 ... -36).contains(reference) else { return nil }
        let tail=room.lowercased()+String(format:"%x%03x%03x%02xa",corner,sideDm,bearing,-reference)
        return prefix+String(tail.prefix(4))+"-"+String(tail.dropFirst(4))
    }
    private struct Sample { let t:Double; let db:Double }
    private struct Point { let x:Int; let y:Int; let error:Int }
    private struct Sent { let time:Double; let point:Point? }
    private var data=Array(repeating:[Sample](),count:4)
    private var refs=Array(repeating:0,count:4)
    private var room="",remote="",side=0.0,rotation=0.0
    private var serial=0,last=0,echo=0
    private var sent=[Int:Sent]()
    private var lastSend = -100.0, lastPeer = -100.0, conflict = -100.0
    private var result:Double?,candidate:Double?
    private var whenFixed = -100.0, whenCandidate = -100.0
    private var distance=0.0
    private func lose() { result=nil;candidate=nil }
    func reset() {
        // Preserve counters across tab changes to reject delayed messages.
        data=Array(repeating:[],count:4);refs=Array(repeating:0,count:4)
        room="";remote="";echo=0;sent.removeAll();lose()
        lastSend = -100;lastPeer = -100;conflict = -100
    }
    func count(_ t:Double)->Int {
        guard t.isFinite,t-conflict>2 else {return 0}
        return data.filter { $0.last.map{ (-0.1...1.4).contains(t-$0.t) } ?? false }.count
    }
    func sample(_ uuid:String,_ db:Int,_ t:Double) {
        guard t.isFinite,(-102 ... -25).contains(db),uuid.utf8.count==36 else {return}
        let id=uuid.lowercased()
        guard id.hasPrefix(Self.prefix) else {return}
        let tail=Array(id.dropFirst(19).filter{$0 != "-"})
        guard tail.count==16 else {return}
        let name=String(tail[0..<6])
        guard let i=Int(String(tail[6]),radix:16),let dm=Int(String(tail[7..<10]),radix:16),
              let b=Int(String(tail[10..<13]),radix:16),let ref=Int(String(tail[13..<15]),radix:16),
              Self.uuid(name,i,dm,b,-ref)==id else {return}
        let key=name+String(tail[7..<13])
        if !room.isEmpty && room != key {
            if data.contains(where:{ t-($0.last?.t ?? -100)<1.5 }) { conflict=t;lose();return }
            reset()
        }
        if refs[i] != 0 && refs[i] != ref { reset();conflict=t;return }
        room=key;side=Double(dm)/10;rotation=Double(b);refs[i]=ref
        if let prev=data[i].last, t-prev.t<0.045 {return}
        data[i].removeAll{ t-$0.t>2.4 }
        data[i].append(Sample(t:t,db:Double(db+ref)))
        if data[i].count>13 {data[i].removeFirst()}
    }
    // Fit a single receiver gain offset rather than assuming equal antenna
    // sensitivity on an iPhone and an Android. Reject ill-fitting observations.
    private func solve(_ t:Double)->Point? {
        guard count(t)==4 else {return nil}
        var levels=[Double]()
        for samples in data {
            let recent=samples.filter{ t-$0.t<=2.4 }
            guard recent.count>=4,let first=recent.first,let last=recent.last,last.t-first.t>=0.36 else {return nil}
            let values=recent.map{$0.db}.sorted()
            let v=values[values.count/2]
            guard values.map({abs($0-v)}).sorted()[values.count/2]<=3 else {return nil}
            levels.append(v)
        }
        var best=Double.infinity,x=0,y=0
        func probe(_ a:Int,_ b:Int) {
            var sum=0.0,sq=0.0
            for i in 0..<4 {
                let dx=Double(i==1 || i==2 ? 1000-a : a)*side/1000
                let dy=Double(i<2 ? 1000-b : b)*side/1000
                let bias=levels[i]+11.5*log10(max(0.25,dx*dx+dy*dy))
                sum+=bias;sq+=bias*bias
            }
            let rms=sqrt(max(0,sq/4-sum*sum/16))
            if abs(sum/4)<=7 && rms<best {best=rms;x=a;y=b}
        }
        for a in stride(from:0,through:1000,by:50) {
            for b in stride(from:0,through:1000,by:50){probe(a,b)}
        }
        let cx=x,cy=y
        for a in stride(from:max(0,cx-40),through:min(1000,cx+40),by:10){
            for b in stride(from:max(0,cy-40),through:min(1000,cy+40),by:10){probe(a,b)}
        }
        guard best<=2.4 else {return nil}
        return Point(x:x,y:y,error:Int((best*10).rounded()))
    }
    // Only the matched pair may exchange local, quantised positions. First
    // establish a common layout. A fresh echo removes dependence on clock sync.
    func frame(_ t:Double)->String? {
        guard t.isFinite,!room.isEmpty,t-lastSend>=0.42 else {return nil}
        let point=solve(t)
        if point==nil { lose() }
        if point==nil && sent.isEmpty && echo==0 {return nil}
        lastSend=t;serial+=1
        sent=sent.filter{ t-$0.value.time<2.0 }
        sent[serial]=Sent(time:t,point:point)
        let ready=point != nil && remote==room && t-lastPeer<1.6
        let p=ready ? point : nil
        let key=point==nil ? "-" : room
        return [serial.description,key,echo.description,(p?.x ?? -1).description,(p?.y ?? -1).description,(p?.error ?? -1).description].joined(separator:",")
    }
    func receive(_ line:String,_ t:Double) {
        guard t.isFinite,line.utf8.count<=52,line.utf8.allSatisfy({$0<128}) else {return}
        let f=line.components(separatedBy:",")
        guard f.count==6,let seq=Int(f[0]),seq>last,seq<=1000000,let ack=Int(f[2]),(0...1000000).contains(ack),
              let x=Int(f[3]),let y=Int(f[4]),let err=Int(f[5]) else {return}
        let pending=x == -1 && y == -1 && err == -1
        guard pending || ((0...1000).contains(x) && (0...1000).contains(y) && (0...24).contains(err)) else {return}
        last=seq
        guard !room.isEmpty,f[1]==room else {remote="";echo=0;lose();return}
        remote=room;echo=seq;lastPeer=t
        guard !pending,count(t)==4,let issued=sent[ack],(0...1.45).contains(t-issued.time),
              let local=issued.point else {lose();return}
        let dx=Double(x-local.x)*side/1000,dy=Double(y-local.y)*side/1000
        let d=hypot(dx,dy)
        guard d>=max(1.6,side*(0.16+Double(err+local.error)*0.004)) else {lose();return}
        let angle=AutoSector.wrap(rotation+atan2(dx,dy)*180/Double.pi)
        if let prev=candidate,t-whenCandidate<=1.35,t-whenCandidate>=0.18,
           abs(AutoSector.wrap(angle-prev))<=26 {
            result=AutoSector.wrap(prev+AutoSector.wrap(angle-prev)*0.6)
            whenFixed=t;distance=d
        } else {result=nil}
        candidate=angle;whenCandidate=t
    }
    func angle(_ t:Double,_ heading:Double?,_ measured:Double)->Double? {
        guard let h=heading,h.isFinite,let result,(0...1.3).contains(t-whenFixed),count(t)==4,
              measured.isFinite,measured>0,abs(distance-measured)<=max(1.5,0.58*distance) else {return nil}
        return AutoSector.wrap(result-h)
    }
}

