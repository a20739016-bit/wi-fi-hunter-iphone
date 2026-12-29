import Foundation

/// A short, non-musical test burst. 12 windowed 10 ms symbols, with a different
/// frequency sequence for each local WHD2 request. No audio crosses the link.
enum ProbePattern {
    static func tones(_ seed:Int)->[Double] {
        var state=Int64(seed),last = -1
        return (0..<12).map { _ in
            state=(state*48271)%2147483647
            var k=Int(state%12)
            if k==last { k=(k+5)%12 }
            last=k
            return Double(2200+350*k)
        }
    }
}

/// Process the microphone on a serial queue. Only a coarse left/right decision
/// escapes. A signed level difference is not an azimuth or a range.
final class StereoProbe {
    private var l=[Float](),r=[Float]()
    private var previous=0.0,rate=0.0
    private var coefficients=[Double]()
    private let seed:Int
    init(_ seed:Int){ self.seed=seed }
    private func test(_ offset:Int,_ chip:Int)->Int? {
        var deltas=[Double]()
        let margin=chip/6,n=chip-2*margin
        for k in 0..<12 {
            var a=0.0,b=0.0,c=0.0,d=0.0,p=0.0,q=0.0
            let start=offset+k*chip+margin,coef=coefficients[k]
            for i in start..<(start+n) {
                let x=Double(l[i]),y=Double(r[i])
                if !x.isFinite || !y.isFinite || abs(x)>0.97 || abs(y)>0.97 {return nil}
                let u=x+coef*a-b,v=y+coef*c-d
                b=a;a=u;d=c;c=v
                p+=x*x;q+=y*y
            }
            let lp=max(0,a*a+b*b-coef*a*b)*2/Double(n)
            let rp=max(0,c*c+d*d-coef*c*d)*2/Double(n)
            // Goertzel power in the expected narrow band must explain the input.
            if lp+rp>Double(n)*1e-8 && lp+rp>0.42*(p+q) {
                deltas.append(10*log10((rp+1e-15)/(lp+1e-15)))
            }
            if k+1-deltas.count>2 {return nil}
        }
        guard deltas.count>=10 else {return nil}
        deltas.sort()
        let middle=deltas[deltas.count/2],sign=middle<0 ? -1 : 1
        let aligned=deltas.filter{ $0*Double(sign)>1.8 }.count
        // Both balanced channels and dead inputs are ambiguous. A recognized
        // burst without clear lateral contrast explicitly cancels the last side.
        guard (3.5...20).contains(abs(middle)),aligned*5>=deltas.count*4 else {return 0}
        return sign
    }
    func consume(_ left:[Float],_ right:[Float],_ hz:Double,_ t:Double)->Int? {
        guard hz.isFinite,(32000...96000).contains(hz),t.isFinite,!left.isEmpty,
              left.count==right.count,left.count<=16384 else {l=[];r=[];return nil}
        if hz != rate || t<previous || t-previous>0.18 {
            rate=hz;l=[];r=[]
            coefficients=ProbePattern.tones(seed).map{2*cos(2*Double.pi*$0/hz)}
        }
        previous=t;l.append(contentsOf:left);r.append(contentsOf:right)
        let chip=Int((hz/100).rounded()),window=chip*12
        var position=0
        while position+window<=l.count {
            if let value=test(position,chip){l=[];r=[];return value}
            position+=max(1,chip/5)
        }
        if position>0 {l.removeFirst(position);r.removeFirst(position)}
        return nil
    }
}

final class SoundProbe {
    private var seq=0,nonce=0,previous=0
    private var started = -100.0,heard = -100.0
    private var armed=false,answered=true
    private(set) var hits=0
    func clear() { hits=0;previous=0;armed=false;answered=true;heard = -100 }
    func offer(_ line:String,_ t:Double)->Int? {
        guard t.isFinite,line.utf8.count<=36 else {return nil}
        let p=line.components(separatedBy:",")
        guard p.count==3,p[0]=="H",let s=Int(p[1]),s>seq,s<=100000,
              let n=Int(p[2]),(1...2147483646).contains(n),n != nonce,t-started>=2 else {return nil}
        if !answered || t-heard>4.5 {clear()}
        seq=s;nonce=n;started=t;armed=false;answered=false
        return n
    }
    func arm(_ n:Int,_ t:Double)->String? {
        guard n==nonce,!armed,!answered,(0...1.15).contains(t-started) else {return nil}
        armed=true
        return "R,\(seq),\(nonce)"
    }
    func detect(_ n:Int,_ side:Int,_ course:Double?,_ t:Double)->String? {
        guard n==nonce,armed,!answered,(-1...1).contains(side),(0...2.15).contains(t-started) else {return nil}
        answered=true
        hits=side==0 ? 0 : (side==previous && t-heard<=4.5 ? 2 : 1)
        previous=side;heard=t
        let heading=course.flatMap{ $0.isFinite ? (Int((AutoSector.wrap($0)*10).rounded())+3600)%3600 : nil } ?? -1
        return "D,\(seq),\(nonce),\(side),\(heading)"
    }
    func count(_ t:Double)->Int { (0...4.1).contains(t-heard) ? hits : 0 }
    func side(_ t:Double)->Int? { count(t)==2 ? previous : nil }
}


/// The main thread swaps in a fresh decoder, the serial audio worker owns
/// its samples. Only integers leave the worker. Cancellation drops late work.
final class ProbeSink {
    private let lock=NSLock()
    private var active:StereoProbe?
    private var start=0.0,id=0,waiting=false
    func prepare(_ n:Int,_ t:Double){
        lock.lock(); defer{lock.unlock()}
        active=StereoProbe(n);start=t;id=n;waiting=true
    }
    func accept(_ left:[Float],_ right:[Float],_ hz:Double,_ t:Double)->(id:Int,side:Int?)? {
        lock.lock()
        guard let decoder=active,t>=start else {lock.unlock();return nil}
        if t-start>2.15 {active=nil;lock.unlock();return nil}
        let n=id
        if waiting {waiting=false;lock.unlock();return (n,nil)}
        lock.unlock()
        guard let result=decoder.consume(left,right,hz,t) else {return nil}
        lock.lock();defer{lock.unlock()}
        guard active===decoder else {return nil}
        active=nil
        return (n,result)
    }
}
