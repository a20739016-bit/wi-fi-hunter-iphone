import Foundation

/// A local two-leg survey. Coordinates are relative to the first leg. The phone's
/// top edge must point along the walk. No heading, step or sector goes on the wire.
final class WalkDirection {
    private enum Phase { case idle, origin, first, corner, turn, second, finish, result }
    private var phase = Phase.idle
    private(set) var source = ""
    private var failure = ""
    private var started = 0.0, lastRadio = 0.0, lastMotion = 0.0, moved = 0.0
    private var first = 0.0, second = 0.0, yaw = 0.0, anchor = 0.0, bearing = 0.0
    private var lastStep = -100.0, resultAt = 0.0, unstable = 0.0
    private var flat = false, armed = false
    private var steps = 0, firstSteps = 0
    private var samples = [(Double,Double)]()
    private var stops = [Double]()
    var active:Bool { phase != .idle }
    var ready:Bool { phase == .result }
    private var ble:Bool { source == "B" }
    private func wrap(_ x:Double)->Double { atan2(sin(x * .pi / 180),cos(x * .pi / 180)) * 180 / .pi }

    var instruction:String {
        if !active { return failure }
        if !flat { return "Держите телефон ровно, экраном вверх. Верхний край направьте вперёд." }
        switch phase {
        case .origin: return "Старт · стойте на месте. Собеседник тоже должен стоять. Измеряем сигнал…"
        case .first,.second:
            let part = phase == .first ? "1 из 2" : "2 из 2"
            return "\(part) · пройдите прямо 3 шага и остановитесь. Шаги \(steps)/3"
        case .corner: return "Стойте, пока не поворачивайте. Измеряем сигнал после шагов…"
        case .turn:
            if abs(abs(wrap(yaw-first))-90)<=16 { return "Поворот принят · стойте. Проверяем сигнал…" }
            return "Повернитесь вместе с телефоном на 90° вправо или влево. Сейчас \(Int(abs(wrap(yaw-first)).rounded()))°"
        case .finish: return "Стойте на месте. Сравниваем замеры…"
        case .result: return "Жёлтый сектор — примерная сторона. Поворачивайте телефон на месте. Если человек пошёл, повторите замер."
        case .idle: return ""
        }
    }
    func start(_ kind:String,_ t:Double) {
        cancel()
        guard ["B","C","W"].contains(kind),t.isFinite else { return }
        source=kind; phase = .origin; started=t; lastMotion=t-0.01; moved=t; lastRadio=t-0.01
        lastStep = -100; armed=false; flat=false; unstable=0; steps=0; firstSteps=0
    }
    func cancel(_ reason:String="") {
        phase = .idle; failure=reason; source=""; samples=[]; stops=[]
    }
    func tick(_ t:Double) {
        guard active else { return }
        if t-lastMotion>1.5 { cancel("Нет данных о движении. Проверьте датчики телефона.") }
        else if t-lastRadio>3.0 { cancel("Сигнал потерян. Повторите замер, когда он вернётся.") }
        else if ready && t-resultAt>12 { cancel("Сектор устарел. Повторите замер.") }
        else if !ready && t-started>55 { cancel("Не хватило стабильных замеров. Повторите в свободном месте.") }
    }
    func sector(_ t:Double)->Double? {
        guard ready,flat,t-resultAt<=12,t-lastMotion<=0.6,t-lastRadio<=2.0 else { return nil }
        return wrap(bearing-yaw)
    }
    func motion(_ heading:Double,_ acceleration:Double,_ level:Bool,_ t:Double) {
        guard active,heading.isFinite,acceleration.isFinite,t.isFinite,t>lastMotion else { return }
        tick(t)
        guard active else { return }
        lastMotion=t; yaw=wrap(heading); flat=level
        if !level {
            if phase != .origin { cancel("Телефон наклонился. Повторите замер экраном вверх.") }
            moved=t; samples=[]; armed=false; return
        }
        let walking = phase == .first || phase == .second
        if walking || phase == .corner || phase == .finish {
            let axis = phase == .first || phase == .corner ? first : second
            if abs(wrap(yaw-axis))>25 { cancel("Курс изменился раньше времени. Повторите замер.") ; return }
        }
        if acceleration<0.72 { armed=true }
        if acceleration>0.95 { moved=t; samples=[] }
        guard acceleration>=1.35,armed,t-lastStep>=0.39 else { return }
        lastStep=t; armed=false
        if ready { cancel("Вы сдвинулись. Для нового сектора повторите замер."); return }
        if phase == .corner || phase == .finish {
            if steps>=4 { cancel("Пройдено слишком много шагов. Повторите замер.") }
            else { steps+=1 }
        } else if walking {
            steps+=1
            if steps==3 { phase = phase == .first ? .corner : .finish }
        }
    }
    func range(_ kind:String,_ m:Double,_ t:Double) {
        guard active,source==kind,m.isFinite,m>=0.1,m<=150,t.isFinite,t-lastRadio>=0.075,t>=started else { return }
        if t-lastRadio>3 { cancel("Сигнал прервался. Повторите замер."); return }
        lastRadio=t
        guard flat,abs(t-lastMotion)<0.4 else { return }
        if ready {
            if abs(m-stops[3]) > max(0.9,stops[3]*(ble ? 0.55 : 0.22)) {
                if unstable==0 { unstable=t }
                if t-unstable>0.65 { cancel("Дальность изменилась. Повторите замер.") }
            } else { unstable=0 }
            return
        }
        guard t-moved>=0.55,phase != .first,phase != .second else { return }
        if phase == .turn && abs(abs(wrap(yaw-first))-90)>16 { samples=[]; return }
        if samples.isEmpty || abs(wrap(yaw-anchor))>9 { samples=[]; anchor=yaw }
        samples.append((t,m))
        samples.removeAll { t-$0.0>3.5 }
        guard samples.count >= (ble ? 5 : 3),let begin=samples.first,t-begin.0>=0.7 else { return }
        let xs=samples.map { $0.1 }.sorted()
        let n=xs.count, cut=n/5, d=xs[n/2]
        let spread=xs[n-1-cut]-xs[cut]
        if spread > (ble ? d*0.39 : max(0.42,d*0.12)) {
            samples.removeFirst(); return
        }
        stops.append(d); samples=[]; moved=t
        switch phase {
        case .origin: first=anchor; phase = .first
        case .corner: firstSteps=steps; phase = .turn
        case .turn:
            second=anchor; steps=0; phase = .second
            if abs(stops[1]-d) > (ble ? min(stops[1],d)*0.82 : max(0.65,d*0.16)) {
                cancel("Сигнал сильно изменился при повороте. Повторите в другом месте.")
            }
        case .finish:
            if let value=solve() { bearing=value; resultAt=t; phase = .result }
            else { cancel("Сторона неясна. Сигнал менялся слабо или противоречиво. Попробуйте ещё раз.") }
        default: break
        }
    }

    /// Two differences of squared ranges project the vector from the corner
    /// onto the two walk axes. Recheck the corner after turning to reduce body shadow.
    private func solve()->Double? {
        let b=stops[2], c=stops[3]
        let a=stops[0]*(ble ? b/stops[1] : 1)
        let l=Double(firstSteps)*0.70, r=Double(steps)*0.70
        let delta=wrap(second-first) * Double.pi / 180
        guard c>=0.65,abs(sin(delta))>0.9 else { return nil }
        if ble && max(abs(log10(a/b)),abs(log10(b/c)))*23 < 3.9 { return nil }
        if !ble && max(abs(a-b),abs(b-c))<0.45 { return nil }
        var directions=[Double]()
        for scale in (ble ? [0.8,1.0,1.25] : [1.0]) {
            let aa=a*scale, bb=b*scale, cc=c*scale
            let y=(aa*aa-bb*bb-l*l)/(2*l)
            let proj=(bb*bb-cc*cc+r*r)/(2*r)
            let x=(proj-y*cos(delta))/sin(delta)
            let dx=x-r*sin(delta), dy=y-r*cos(delta)
            let margin = ble ? 0.45 : 0.23
            if abs(hypot(dx,dy)-cc)>max(0.48,cc*margin) || abs(hypot(x,y)-bb)>max(0.48,bb*margin) { continue }
            if hypot(dx,dy)<0.45 { continue }
            directions.append(wrap(first+atan2(dx,dy)*180 / .pi))
        }
        guard directions.count >= (ble ? 2 : 1),let base=directions.first else { return nil }
        let offsets=directions.map { wrap($0-base) }
        guard (offsets.max() ?? 0)-(offsets.min() ?? 0)<42 else { return nil }
        return wrap(base+offsets.reduce(0,+)/Double(offsets.count))
    }
}
