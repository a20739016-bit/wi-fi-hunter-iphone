import Foundation

/// Local horizontal displacement in metres. +x is east, +y is magnetic north.
/// A single range, or even a straight pair of tracks, may admit many bearings.
final class AutoSector {
    private struct Observation {
        let x:Double, y:Double, distance:Double, t:Double
    }
    private var window=[Observation]()
    private var pending:Double?
    private var streak=0
    private var bearing:Double?
    private(set) var source=""
    var count:Int { window.count }
    private var lastFit = -100.0
    static func wrap(_ angle:Double)->Double {
        atan2(sin(angle * .pi / 180),cos(angle * .pi / 180))*180 / .pi
    }
    func reset() {
        window=[]; pending=nil; bearing=nil; source=""; lastFit = -100; streak=0
    }
    func current(_ t:Double)->Double? {
        guard t.isFinite, t-lastFit>=0, t-lastFit<=1.35 else { return nil }
        return bearing
    }
    // x,y = peer displacement minus local displacement at the sample instant.
    func observe(_ kind:String,_ x:Double,_ y:Double,_ distance:Double,_ t:Double) {
        guard ["B","C","W"].contains(kind), t.isFinite, x.isFinite,y.isFinite,
              (0.25...60.0).contains(distance),abs(x)<800,abs(y)<800 else { reset(); return }
        if let prev=window.last {
            let dt=t-prev.t
            if dt<=0 { return }
            if kind != source || dt>1.65 || hypot(x-prev.x,y-prev.y)>1.65+dt*4.2 { reset() }
            else if dt<0.24 { return }
        }
        source=kind
        window.removeAll { t-$0.t>9.0 }
        window.append(Observation(x:x,y:y,distance:distance,t:t))
        guard let fresh=fit() else { bearing=nil; pending=nil; streak=0; return }
        // A brief mirrored solution near a crossing can persist for two packets.
        if let old=pending, abs(Self.wrap(fresh-old))<=30 {
            streak+=1
            if streak>=3 {
                bearing=Self.wrap(old+0.65*Self.wrap(fresh-old)); lastFit=t
            }
        } else { bearing=nil; streak=1 }
        pending=fresh
    }

    /// Compare a circle of hypotheses for the current position. Project the
    /// entire relative track backwards. Keep mirror solutions in the comparison.
    private func fit()->Double? {
        let ble=source=="B"
        guard window.count>=9,let start=window.first, let end=window.last,
              end.t-start.t>=3.2, end.distance>=0.9 else { return nil }
        let lo=window.map{$0.distance}.min()!, hi=window.map{$0.distance}.max()!
        if ble ? hi/lo<1.38 : hi-lo<0.7 { return nil }
        let span=window.map{hypot($0.x-end.x,$0.y-end.y)}.max()!
        guard span >= (ble ? 2.8 : 1.8) else { return nil }
        let factors:[Double] = ble ? [0.74,0.87,1,1.15,1.32] : [1]
        let radii:[Double] = ble ? [0.84,1,1.19] : [0.96,1,1.04]
        var scores=[Double](repeating:.infinity,count:72)
        for i in 0..<72 {
            let a=Double(i)*Double.pi/36
            let east=sin(a)*end.distance, north=cos(a)*end.distance
            for factor in factors {
                for radius in radii {
                    let x=east*factor*radius-end.x, y=north*factor*radius-end.y
                    var sum=0.0, outliers=0
                    for p in window {
                        let predicted=hypot(x+p.x,y+p.y)
                        let observed=p.distance*factor
                        let error=ble ? abs(23*log10(max(0.1,predicted)/observed)) : abs(predicted-observed)
                        let norm=error/(ble ? 1.8 : 0.53)
                        if norm>2.2 { outliers+=1 }
                        sum += norm<=1 ? norm*norm : 2*norm-1
                    }
                    guard outliers*5<=window.count else { continue }
                    let score=sum/Double(window.count)
                    if score<scores[i] { scores[i]=score }
                }
            }
        }
        guard let best=scores.min(),best<1.05,let index=scores.firstIndex(of:best) else { return nil }
        let origin=Double(index)*5
        var left=0.0,right=0.0
        for i in 0..<72 where scores[i]<=best+0.34 {
            let turn=Self.wrap(Double(i)*5-origin)
            left=min(left,turn); right=max(right,turn)
        }
        guard right-left<=75 else { return nil }
        return Self.wrap(origin+(left+right)*0.5)
    }
}
