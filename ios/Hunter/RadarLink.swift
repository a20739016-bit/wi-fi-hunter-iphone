import Foundation

final class RadarSlots {
    private var slots = [String:Int]()
    func assign(_ keys:[String]) -> [String:Int] {
        let visible = Array(keys.prefix(4))
        slots = slots.filter { visible.contains($0.key) }
        for key in visible where slots[key] == nil {
            if let index = (0...3).first(where: { !slots.values.contains($0) }) { slots[key] = index }
        }
        return slots
    }
}

// Marker centre in points. Schematic sectors are independent of rank and bearing.
// The UI distinguishes a local UWB angle from an approximate walking sector.
func radarPoint(_ slot:Int, _ meters:Double?, _ angle:Double?, _ width:Double, _ height:Double, _ connected:Bool) -> (Double,Double) {
    guard width.isFinite, height.isFinite, width > 0, height > 0 else { return (0,0) }
    let m = meters.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    let level = m.map { $0 / ($0+4.0) } ?? 1.0
    if connected {
        let maxR = min(135.0,max(0.0,min(width,height)/2-26))
        let r = min(42.0,maxR) + max(0.0,maxR-42.0)*level
        guard m != nil, let angle, (-180.0...180.0).contains(angle) else { return (0,-r) }
        let a = angle*Double.pi/180
        return (sin(a)*r, -cos(a)*r)
    }
    let halfBadge = min(54.0,max(0.0,(width-22)/4))
    let maxX = min(160.0,max(0.0,width/2-halfBadge-4))
    let maxY = max(0.0,height/2-41)
    let minX = min(maxX,halfBadge+4), minY = min(maxY,54.0)
    let x = minX+(maxX-minX)*level, y = minY+(maxY-minY)*level
    return (slot == 0 || slot == 3 ? -x : x,slot == 0 || slot == 2 ? -y : y)
}

func roughMeters(_ db:Int) -> Double? {
    guard (-103 ... -1).contains(db) else { return nil }
    return min(150, max(0.1,pow(10.0, Double(-59-db)/23.0)))
}
func roughLabel(_ m:Double?) -> String {
    guard let m, m.isFinite, m>0 else { return "Нет замера" }
    if m<0.75 { return "< 1 м" }
    if m>30 { return "> 30 м" }
    return "≈ \(Int(m.rounded())) м"
}


// The WHI2 range frame never carries an angle. A visible marker uses a separate V3 exchange.
struct RadarReading {
    let source: String
    let meters: Double
    let angle: Double?
    let at: Double
    var trend = ""
    var relayed = false
    var sector: Double? = nil
    var optical: Double? = nil
    var fromPeer = false
    var held = false
    var acoustic = false
    var soundCount = 0
    var radius: Double { min(79,43+meters*3) }
    var summary: String {
        if source == "G" {
            guard !relayed, meters.isFinite, meters > 0, meters < 50_000_000,
                  let angle, (-180.0...180.0).contains(angle) else { return "360° · направление неизвестно" }
            let degrees = (Int(angle.rounded()) + 360) % 360
            let side = ["впереди","впереди справа","справа","сзади справа","позади","сзади слева","слева","впереди слева"]
            return "360° · ≈ \(Int(meters.rounded())) м\n\(degrees)° · " + side[((degrees + 22) / 45) % 8]
        }
        let name = ["U":"UWB","C":"Bluetooth CS","W":"Wi-Fi RTT","B":"Bluetooth"][source] ?? "Радар"
        let label = name + (relayed ? " · от собеседника" : "")
        if let value=optical,angle==nil,(-180...180).contains(value) {
            let d=meters>0 ? roughLabel(meters) : "Дальность неизвестна"
            let sides=["впереди","впереди справа","справа","сзади справа","позади","сзади слева","слева","впереди слева"]
            let target=fromPeer ? sides[(Int((value/45).rounded())+8)%8] :
                (abs(value)<4 ? "по центру" : (value<0 ? "слева" : "справа"))
            return (fromPeer ? "По метке" : "Камера")+" · "+d+"\nМетка · "+target
        }
        if let s=sector, (!relayed || acoustic), angle==nil, (-180...180).contains(s) {
            let side = ["впереди","впереди справа","справа","сзади справа","позади","сзади слева","слева","впереди слева"]
            return (acoustic ? "Стереозвук" : (held ? "Прошлый замер" : name))+" · "+roughLabel(meters)+"\nПримерно "+side[(Int((s/45).rounded())+8)%8]
        }
        if source=="B" {
            let hint = meters<=0.11 ? "очень сильный сигнал" : (trend.isEmpty ? "Оценка по сигналу" : trend)
            return label+" · "+roughLabel(meters)+"\n"+hint+" · без угла"
        }
        let distance=String(format:"%.1f",meters).replacingOccurrences(of:".",with:",")
        guard source=="U", !relayed, let a=angle, abs(a)<=180 else { return label+" · ≈ "+distance+" м\nУгол недоступен" }
        let turn = abs(a)<6 ? "прямо" : abs(a)>174 ? "позади" : "\(Int(abs(a).rounded()))° "+(a>0 ? "вправо" : "влево")
        return label+" · ≈ "+distance+" м\n"+turn
    }
}

final class RadioFilter {
    private var recent = [String:[RadarReading]]()
    func clearUwb() { recent["U"]=nil }
    private var strengths = [(Double,Double)]()
    private var reference = -59.0
    func rawRange(_ db:Int)->Double? {
        guard (-103 ... -1).contains(db) else { return nil }
        return min(150,max(0.1,pow(10.0,(reference-Double(db))/23.0)))
    }
    private(set) var calibrated=false
    private var prior: (Double,Double)?
    private var trend = ""
    private func median(_ xs:[Double]) -> Double { xs.sorted()[xs.count/2] }
    func calibrate(_ t:Double) -> Bool {
        let values = strengths.filter { t-$0.0<4 }.map{$0.1}.sorted()
        guard values.count>=5, values[values.count-2]-values[1]<=8, (-83 ... -30).contains(median(values)) else { return false }
        reference=median(values); calibrated=true; prior=nil; trend=""; recent["B"]=nil
        return true
    }
    func signal(_ db:Int, _ t:Double) {
        guard (-103 ... -1).contains(db) else { return }
        if let prev=strengths.last, t-prev.0<0.09 { return }
        strengths=Array(strengths.filter{t-$0.0<4}.suffix(8))
        strengths.append((t,Double(db)))
        guard strengths.count>=3 else { return }
        let level=median(strengths.map{$0.1})
        if let (at,old)=prior, t-at>=2.4 {
            trend=t-at>5 || abs(level-old)<5 ? "" : level>old ? "Сигнал усиливается" : "Сигнал слабеет"
            prior=(t,level)
        } else if prior==nil { prior=(t,level) }
        let m=min(150,max(0.1,pow(10.0,(reference-level)/23.0)))
        recent["B"]=[RadarReading(source:"B",meters:m,angle:nil,at:t,trend:trend)]
    }
    func measure(_ kind:String, _ m:Double, _ az:Double?, _ t:Double) {
        guard ["U","W","C"].contains(kind), (0.01...150).contains(m), t.isFinite else { return }
        if let latest = recent[kind]?.last, latest.at>=t { return }
        var a=Array((recent[kind] ?? []).filter{ t-$0.at<1.4 }.suffix(4))
        let angle=kind=="U" && abs(az ?? 999)<=180 ? az : nil
        a.append(RadarReading(source:kind,meters:m,angle:angle,at:t))
        recent[kind]=a
    }
    func best(_ t:Double) -> RadarReading? {
        for k in ["U","C","W","B"] {
            guard let samples=recent[k], let end=samples.last, t-end.at<(k=="B" ? 5.0 : 3.0) else { continue }
            if k=="B" { return end }
            let ds=samples.map{$0.meters}
            let angles=samples.suffix(3).reversed().prefix(while: { $0.angle != nil && t-$0.at<=1.4 }).compactMap{$0.angle}
            var angle: Double?
            if k=="U", t-end.at<=0.9, angles.count>=2 {
                let x=angles.map{cos($0*Double.pi/180)}.reduce(0,+)
                let y=angles.map{sin($0*Double.pi/180)}.reduce(0,+)
                if hypot(x,y)>0.92*Double(angles.count) { angle=atan2(y,x)*180/Double.pi }
            }
            return RadarReading(source:k,meters:median(ds),angle:angle,at:end.at)
        }
        return nil
    }
}

// One instance per verified connection. WHI2 never accepts the earlier coordinate protocol.
final class RadarLink {
    private var serial=0, last=0
    private var until=0.0, seen = -100.0, acknowledged = -100.0
    private var sent=[Int:Double]()
    private var relay: RadarReading?
    private(set) var mine="", peer="", beacon="", remoteBeacon="", caps="", remoteCaps="", ended=""
    private(set) var filter=RadioFilter()
    static func uuid()->String { UUID().uuidString.lowercased() }
    static func valid(_ x:String)->Bool { x.utf8.count==36 && UUID(uuidString:x)?.uuidString.lowercased()==x }
    var enabled:Bool { !mine.isEmpty }
    func offered(_ t:Double)->Bool { !peer.isEmpty && t-seen<9 }
    func live(_ t:Double)->Bool { enabled && t<until && offered(t) && t-acknowledged<9 }
    func seconds(_ t:Double)->Int { max(0,Int(ceil(until-t))) }
    func begin(_ t:Double, _ capabilities:String) {
        guard !enabled else { return }
        expire(t); mine=Self.uuid(); beacon=Self.uuid(); caps=capabilities; ended=""
        until=t+120; sent.removeAll(); acknowledged = -100; filter=RadioFilter()
    }
    func disable(_ reason:String="") {
        mine=""; peer=""; beacon=""; remoteBeacon=""; caps=""; remoteCaps=""
        until=0; seen = -100; acknowledged = -100; sent.removeAll(); relay=nil; filter=RadioFilter(); ended=reason
    }
    func expire(_ t:Double) {
        if enabled && t>=until { disable("Две минуты истекли") }
        if !peer.isEmpty && (!offered(t) || (acknowledged>=0 && t-acknowledged>=9)) { disable("Измерение прервано") }
    }
    func reading(_ t:Double)->RadarReading? {
        guard live(t) else { return nil }
        let local=filter.best(t)
        if let r=relay,t-r.at<5, (local==nil || (local?.source=="B" && r.source != "B") || (local?.source != "U" && r.source=="U")) { return r }
        return local
    }
    func frame(_ t:Double)->String {
        expire(t); serial+=1
        if enabled { sent=sent.filter{ t-$0.value<9 }; sent[serial]=t }
        let sample=live(t) ? filter.best(t) : nil
        var f=["WHI2",String(serial),mine,peer,String(last),caps,beacon]
        if let s=sample {
            f += [s.source,String(Int((s.meters*1000).rounded())),String(max(0,Int(ceil((t-s.at)*1000))))]
        }
        return f.joined(separator:"|")
    }
    func receive(_ line:String,_ t:Double) {
        guard line.utf8.count<=220 else { return }
        let f=line.components(separatedBy:"|")
        guard f.count==7 || f.count==10, f[0]=="WHI2",let seq=Int(f[1]),seq>last,seq<=2147483647,
              let echo=Int(f[4]),echo>=0,echo<=serial else { return }
        expire(t)
        if f[2].isEmpty {
            if f.count==7 && f[3].isEmpty && f[5].isEmpty && f[6].isEmpty {
                last=seq; if !peer.isEmpty { disable("Собеседник остановил измерение") }
            }
            return
        }
        guard Self.valid(f[2]), f[2] != mine, f[3].isEmpty || Self.valid(f[3]), Self.valid(f[6]),
              f[6] != beacon, ["I","IU","A","AU","AW","AUW","AR","AUR","AWR","AUWR"].contains(f[5]) else { return }
        if !peer.isEmpty && peer != f[2] { disable("Собеседник начал новое измерение") }
        if !peer.isEmpty && (remoteCaps != f[5] || remoteBeacon != f[6]) { return }
        last=seq; peer=f[2]; seen=t; remoteCaps=f[5]; remoteBeacon=f[6]
        guard enabled, mine==f[3], let when=sent[echo], (0..<9).contains(t-when) else { return }
        acknowledged=max(acknowledged,when)
        guard f.count==10, ["B","C","W","U"].contains(f[7]),let mm=Int(f[8]),(10...150000).contains(mm),
              let ms=Int(f[9]),(0...5000).contains(ms) else { relay=nil;return }
        relay=RadarReading(source:f[7],meters:Double(mm)/1000,angle:nil,at:when-Double(ms)/1000,relayed:true)
    }
    func packet(_ type:String,_ bytes:Data,_ t:Double)->Data? {
        guard live(t), !bytes.isEmpty, bytes.count<=8192 else { return nil }
        return Data("WHD2|\(mine)|\(peer)|\(type)|\(bytes.base64EncodedString())".utf8)
    }
    func decode(_ line:String,_ t:Double)->(String,Data)? {
        guard live(t), line.utf8.count<=11100 else { return nil }
        let f=line.components(separatedBy:"|")
        guard f.count==5, f[0]=="WHD2",f[1]==peer, f[2]==mine, ["NI","ACC","SHARE","OOB","JET","M2","V3","A4","S5","G6"].contains(f[3]),
            let bytes=Data(base64Encoded:f[4]), !bytes.isEmpty, bytes.count<=8192 else { return nil }
        return (f[3],bytes)
    }
}
// A public beacon only identifies this 15-minute card. Never use RSSI as a bearing.
final class SearchSignal {
    private var levels = [String:[(Double,Int)]]()
    static func name(_ nonce:Int64) -> String {
        let n=String(format:"%016llx",UInt64(bitPattern:nonce))
        return "eddb985c-da2e-40be-"+String(n.prefix(4))+"-"+String(n.dropFirst(4))
    }
    func record(_ key:String,_ db:Int,_ t:Double) {
        guard key.hasPrefix("eddb985c-da2e-40be-"),(-103 ... -1).contains(db) else {return}
        if levels.count>=64 && levels[key]==nil {levels=levels.filter { t-($0.value.last?.0 ?? 0)<7 }}
        guard levels.count<64 || levels[key] != nil else {return}
        var a=Array((levels[key] ?? []).suffix(6))
        if let end=a.last,t-end.0<0.12 {return}
        a.append((t,db));levels[key]=a
    }
    func score(_ nonce:Int64?,_ t:Double)->Int {
        guard let nonce,let a=levels[Self.name(nonce)] else {return -200}
        let recent=a.filter{t-$0.0<7}.map{$0.1}.sorted()
        return recent.count>=3 ? recent[recent.count/2] : -200
    }
    func trend(_ nonce:Int64?, _ t:Double) -> String {
        guard let nonce, let history=levels[Self.name(nonce)] else { return "" }
        let a=history.filter { t-$0.0 >= 0 && t-$0.0 <= 5 }
        guard a.count>=6, let first=a.first, let last=a.last, t-last.0<=1.8, last.0-first.0>=0.6 else {return ""}
        let early=a.prefix(3).map{$0.1}.sorted()[1]
        let late=a.suffix(3).map{$0.1}.sorted()[1]
        return late-early >= 5 ? "Ближе" : (early-late >= 5 ? "Дальше" : "")
    }
    func sort(_ people:[SearchPerson],_ t:Double)->[SearchPerson] {
        let scores=people.map{score($0.preview?.nonce,t)}
        return people.indices.sorted { scores[$0] == scores[$1] ? $0<$1 : scores[$0]>scores[$1] }.map{people[$0]}
    }
}
