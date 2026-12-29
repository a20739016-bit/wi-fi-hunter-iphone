import SwiftUI

enum HunterStyle {
    static let amber = Color(red: 1, green: 0.75, blue: 0.29)
    static let night = Color(red: 8/255, green: 19/255, blue: 34/255)
    static let panel = Color(red: 17/255, green: 36/255, blue: 58/255)
    static let pine = Color(red: 0.035, green: 0.19, blue: 0.23)
    static let cyan = Color(red: 66/255, green: 245/255, blue: 194/255)
    static let sky = Color(red: 71/255, green: 199/255, blue: 1)
    static let lilac = Color(red: 0.74, green: 0.64, blue: 1)
    static let muted = Color(red: 0.69, green: 0.77, blue: 0.87)
    static let shine = LinearGradient(colors: [cyan, sky], startPoint: .leading, endPoint: .trailing)
    static let acoustic = Color(red: 0.12, green: 0.94, blue: 0.94)
    static let teal = Color(red: 0, green: 0.40, blue: 0.37)
    static let ids = ["social","services","goods","work","activities"]
    static let labels = ["Общение","Услуги","Покупки","Работа","Занятия"]
    static let symbols = ["bubble.left.and.bubble.right.fill","wrench.and.screwdriver.fill","bag.fill","briefcase.fill","figure.run"]
    static let colors: [Color] = [cyan,amber,lilac,sky,Color(red: 1, green: 0.57, blue: 0.73)]
    static func index(_ key: String) -> Int { ids.firstIndex(of: key) ?? 0 }
    static func animal(_ p: SearchPerson) -> Int {
        let n = Int(p.title.split(separator: " ").last ?? "1") ?? 1
        return max(n-1,0) % 4
    }
}

struct HunterBackdrop: View {
    var body: some View {
        ZStack {
            HunterStyle.night
            RadialGradient(colors: [HunterStyle.sky.opacity(0.13), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 390)
            RadialGradient(colors: [HunterStyle.lilac.opacity(0.09), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 350)
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}

struct HunterAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.bold)).foregroundColor(HunterStyle.night)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(HunterStyle.shine, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .shadow(color: HunterStyle.cyan.opacity(enabled ? 0.18 : 0), radius: 11, y: 4)
            .opacity(enabled ? (configuration.isPressed ? 0.80 : 1) : 0.48)
            .scaleEffect(configuration.isPressed && !reduce ? 0.97 : 1)
            .animation(reduce ? nil : .spring(response: 0.27, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

struct HunterPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduce ? 0.95 : 1)
            .animation(reduce ? nil : .spring(response: 0.24, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

// Anonymous, session-local artwork. No profile picture or position is requested.
struct HunterAvatar: View {
    let kind: Int
    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width/64, y: size.height/64)
            let ink = Color(red: 0.10,green: 0.12,blue: 0.19)
            let base: [Color] = [Color(red: 1,green: 0.84,blue: 0.57),Color(red: 0.83,green: 0.79,blue: 1),Color(red: 0.64,green: 0.91,blue: 0.87),Color(red: 0.98,green: 0.76,blue: 0.84)]
            let fur: [Color] = [Color(red: 0.96,green: 0.38,blue: 0.12),Color(red: 0.37,green: 0.31,blue: 0.66),.white,Color(red: 0.68,green: 0.38,blue: 0.22)]
            let face = fur[kind]
            func oval(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ c: Color) {
                ctx.fill(Path(ellipseIn: CGRect(x:x-w,y:y-h,width:2*w,height:2*h)), with:.color(c))
            }
            func shape(_ points: [CGPoint], _ c: Color) {
                var p = Path(); p.addLines(points); p.closeSubpath()
                ctx.fill(p, with:.color(c))
            }
            oval(32,32,32,32,base[kind])
            for sign in [-1,1] {
                let s = CGFloat(sign)
                if kind < 2 {
                    shape([CGPoint(x:32+s*21,y:10),CGPoint(x:32+s*20,y:33),CGPoint(x:32+s*3,y:21)],face)
                    shape([CGPoint(x:32+s*18,y:16),CGPoint(x:32+s*17,y:26),CGPoint(x:32+s*9,y:22)],ink.opacity(0.55))
                } else {
                    oval(32+s*15,20,9,9,kind == 2 ? ink : face)
                    oval(32+s*15,20,5,5,ink.opacity(0.32))
                }
            }
            oval(32,36,22,19,face)
            if kind == 0 {
                for s in [-1.0,1.0] { oval(32+CGFloat(s)*10,43,12,9,.white) }
                oval(32,47,10,8,.white)
            } else if kind == 2 {
                oval(23,35,6,7,ink); oval(41,35,6,7,ink)
            } else { oval(32,44,12,8,.white.opacity(0.88)) }
            for s in [-1.0,1.0] {
                let x = 32 + CGFloat(s)*9
                oval(x,34,2.4,3.2,ink)
                oval(x-0.7,33,1.05,1.15,.white)
                oval(32+CGFloat(s)*14,40,3,1.6,.pink.opacity(0.37))
            }
            oval(32,41,3.7,2.7,ink)
            var mouth = Path()
            mouth.move(to: CGPoint(x:27,y:45))
            mouth.addQuadCurve(to: CGPoint(x:32,y:43),control: CGPoint(x:30,y:48))
            mouth.addQuadCurve(to: CGPoint(x:37,y:45),control: CGPoint(x:34,y:48))
            ctx.stroke(mouth,with:.color(ink),lineWidth:1.55)
        }.accessibilityHidden(true)
    }
}

struct HunterSpot: Identifiable {
    let person: SearchPerson
    let info: RadarInfo
    let slot: Int
    // Keep the marker while its card is active, even if the sorted rank changes.
    var id: String { person.id + ":" + String(person.preview?.nonce ?? 0) }
    var shortDistance: String { info.meters == nil ? "— м" : info.distance }
}

private struct RadarSpotButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var appeared = false
    let spot: HunterSpot
    let select: (SearchPerson) -> Void
    let width: CGFloat
    private var highlight: Color {
        spot.info.meters == nil ? Color(red: 0.81, green: 0.88, blue: 0.92) : HunterStyle.cyan
    }
    var body: some View {
        Button {
            select(spot.person)
        } label: {
            VStack(spacing: 4) {
                HunterAvatar(kind: HunterStyle.animal(spot.person))
                    .frame(width: 40, height: 40)
                    .padding(2).background(HunterStyle.night, in: Circle())
                    .overlay(Circle().stroke(highlight, lineWidth: 1.6))
                    .shadow(color: highlight.opacity(0.35), radius: 6)
                Text(spot.shortDistance + " · \(spot.info.percent)%")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit().foregroundColor(HunterStyle.night)
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .padding(.horizontal, 8).frame(height: 23)
                    .background(highlight, in: Capsule())
                    .shadow(color: .black.opacity(0.30), radius: 4, y: 1)
            }
            .frame(width: width, height: 76)
            .contentShape(Rectangle())
        }
        .buttonStyle(HunterPress())
        .scaleEffect(appeared || reduce ? 1 : 0.64)
        .opacity(appeared || reduce ? 1 : 0)
        .animation(reduce ? nil : .spring(response: 0.48, dampingFraction: 0.63), value: appeared)
        .onAppear { appeared = true }
        .accessibilityLabel("Открыть карточку · " + spot.person.title)
        .accessibilityValue(spot.info.distance + " · совпадение \(spot.info.percent)% " + spot.info.trend)
    }
}

// Only local UWB gets an arrow. Acoustic and motion bearings are approximate.
extension RadarReading {
    var hunterUwbAngle: Double? {
        guard (source == "U" || source == "G"), !relayed, meters.isFinite, meters > 0,
              let angle, angle.isFinite, abs(angle) <= 180 else { return nil }
        return angle
    }

    private func signedBearing(_ degrees: Double?) -> Double? {
        guard let degrees, degrees.isFinite else { return nil }
        let signed = degrees.truncatingRemainder(dividingBy: 360)
        if signed > 180 { return signed - 360 }
        if signed < -180 { return signed + 360 }
        return signed
    }

    var hunterOpticalSector: Double? {
        guard hunterUwbAngle == nil else { return nil }
        return signedBearing(optical)
    }

    var hunterMotionSector: Double? {
        guard source != "G", hunterUwbAngle == nil, meters.isFinite, meters > 0 else { return nil }
        return signedBearing(sector)
    }

    var hunterAccent: Color {
        if source == "G" && hunterUwbAngle != nil { return HunterStyle.cyan }
        return hunterMotionSector == nil ? HunterStyle.cyan : HunterStyle.amber
    }
}

private enum RadarCue { case none, uwb, acoustic, sector }

private struct RadarTarget: Equatable {
    let point: CGPoint
    let size: CGSize
    let slot: Int
    let measured: Bool
    let cue: RadarCue
    var directed: Bool { cue != .none }
    let connected: Bool

    init(slot: Int, meters: Double?, angle: Double?, acoustic: Bool = false, sector: Double? = nil,
         size: CGSize, connected: Bool) {
        let range = meters.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let localAngle = angle.flatMap { value -> Double? in
            guard connected, range != nil, value.isFinite, abs(value) <= 180 else { return nil }
            return value
        }
        let estimate = connected && (range != nil || acoustic) && localAngle == nil ? sector : nil
        let direction = localAngle ?? estimate
        // A sector without a range can be drawn without exposing a fictitious measurement.
        let displayRange = acoustic && estimate != nil ? (range ?? 4.0) : range
        let offsets = radarPoint(slot, displayRange, direction, Double(size.width), Double(size.height), connected)
        self.point = CGPoint(x: CGFloat(offsets.0), y: CGFloat(offsets.1))
        self.size = size
        self.slot = slot
        self.measured = range != nil
        self.cue = localAngle != nil ? .uwb : estimate == nil ? .none : acoustic ? .acoustic : .sector
        self.connected = connected
    }

    func canMove(from old: RadarTarget?) -> Bool {
        guard let old, cue == old.cue, measured == old.measured, measured || cue == .acoustic else { return false }
        return connected == old.connected && slot == old.slot && size == old.size
    }
}

// A single interpolated point drives the button's hit area, line and arrow.
// In directional mode the two animated values are radius and unwrapped angle.
private struct RadarPlacement: AnimatableModifier {
    var a: CGFloat
    var b: CGFloat
    let cue: RadarCue
    let size: CGSize

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(a, b) }
        set { a = newValue.first; b = newValue.second }
    }

    private func fan(_ heading: CGFloat) -> some View {
        Canvas { context, bounds in
            let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
            let radius = min(center.x, center.y) - 8
            guard radius > 20 else { return }
            let acoustic = cue == .acoustic
            let tint = acoustic ? HunterStyle.acoustic : HunterStyle.amber
            let halfAngle = acoustic ? Double.pi / 2 : Double.pi / 4
            let start = Double(heading) - halfAngle
            let end = Double(heading) + halfAngle
            var arc = Path()
            arc.addArc(center: center, radius: radius, startAngle: .radians(start),
                       endAngle: .radians(end), clockwise: false)
            var wedge = arc
            wedge.addLine(to: center)
            wedge.closeSubpath()
            let fill = Gradient(colors: [tint.opacity(0.10), tint.opacity(acoustic ? 0.46 : 0.34)])
            context.fill(wedge, with: .radialGradient(fill, center: center, startRadius: 14, endRadius: radius))
            context.stroke(arc, with: .color(tint.opacity(0.85)), lineWidth: 1.5)
            var edges = Path()
            for angle in [start, end] {
                let x = CGFloat(cos(angle)), y = CGFloat(sin(angle))
                edges.move(to: CGPoint(x: center.x + x * 16, y: center.y + y * 16))
                edges.addLine(to: CGPoint(x: center.x + x * radius, y: center.y + y * radius))
            }
            if acoustic {
                context.stroke(edges, with: .color(tint.opacity(0.9)),
                               style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [2, 4]))
                context.stroke(arc, with: .color(tint.opacity(0.24)), lineWidth: 6)
                var inner = Path()
                inner.addArc(center: center, radius: radius - 5, startAngle: .radians(start),
                             endAngle: .radians(end), clockwise: false)
                context.stroke(inner, with: .color(tint.opacity(0.8)), lineWidth: 1)
            } else {
                context.stroke(edges, with: .color(tint),
                               style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [5, 5]))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func guide(_ offset: CGPoint) -> some View {
        Canvas { context, bounds in
            let length = hypot(offset.x, offset.y)
            guard length > 38 else { return }
            let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
            let dx = offset.x / length, dy = offset.y / length
            func point(_ r: CGFloat, _ side: CGFloat = 0) -> CGPoint {
                CGPoint(x: center.x + r * dx - side * dy, y: center.y + r * dy + side * dx)
            }
            let end = length - 23
            var route = Path()
            route.move(to: point(15))
            route.addLine(to: point(end))
            context.stroke(route, with: .color(HunterStyle.cyan),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 5]))
            let tip = min(end, 29)
            var arrow = Path()
            arrow.move(to: point(tip - 8, 5))
            arrow.addLine(to: point(tip))
            arrow.addLine(to: point(tip - 8, -5))
            context.stroke(arrow, with: .color(.white),
                           style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    func body(content: Content) -> some View {
        let offset = cue == .none ? CGPoint(x: a, y: b) : CGPoint(x: a * cos(b), y: a * sin(b))
        return ZStack {
            if cue == .acoustic || cue == .sector { fan(b) }
            else if cue == .uwb { guide(offset) }
            content.position(x: size.width / 2 + offset.x, y: size.height / 2 + offset.y)
                .transaction { $0.animation = nil }
        }
        .frame(width: size.width, height: size.height)
    }
}

private struct MovingMarker<Marker: View>: View {
    let target: RadarTarget
    let motion: Bool
    let marker: Marker
    @State private var previous: RadarTarget?
    @State private var heading: CGFloat = 0

    // Crossing ±180° must take the short arc around the user, never cut through the centre.
    private var nextHeading: CGFloat {
        let angle = atan2(target.point.y, target.point.x)
        guard previous?.directed == true else { return angle }
        let delta = angle - heading
        let turn = 2 * CGFloat.pi
        return angle - (delta / turn).rounded() * turn
    }

    private var animation: Animation? {
        guard motion && target.canMove(from: previous) else { return nil }
        return target.connected ? .linear(duration: 0.18) : .easeOut(duration: 0.32)
    }

    var body: some View {
        let p = target.point
        let angle = nextHeading
        let placement = RadarPlacement(a: target.directed ? hypot(p.x, p.y) : p.x,
                                       b: target.directed ? angle : p.y,
                                       cue: target.cue, size: target.size)
        return marker.modifier(placement)
            .animation(animation, value: target)
            .onAppear { heading = angle; previous = target }
            .onChange(of: target) { newValue in
                heading = angle
                previous = newValue
            }
    }
}

// Timeline refreshes are confined to the background canvas. Markers do not
// depend on the clock, so a sweep never recreates or repositions a button.
private struct RadarField: View {
    let active: Bool
    let connected: Bool
    let motion: Bool

    private func draw(_ seconds: Double) -> some View {
        Canvas { context, size in
            let x = size.width / 2, y = size.height / 2
            let center = CGPoint(x: x, y: y)
            let radius = min(x, y) - 8
            guard radius > 0 else { return }
            let c = HunterStyle.cyan
            let sky = HunterStyle.sky
            let background = Gradient(colors: [c.opacity(0.28), sky.opacity(0.08), .clear])
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                background, center: center, startRadius: 0, endRadius: radius * 1.35))
            func point(_ a: Double, _ r: CGFloat) -> CGPoint {
                CGPoint(x: x + CGFloat(cos(a)) * r, y: y + CGFloat(sin(a)) * r)
            }
            func ring(_ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            }
            for i in 1...6 {
                let r = radius * CGFloat(i) / 4
                let alpha = i > 4 ? 0.055 : (i == 4 ? 0.46 : 0.24)
                context.stroke(ring(r), with: .color(sky.opacity(alpha)), lineWidth: 1)
            }
            var grid = Path()
            for i in 0..<12 {
                grid.move(to: center)
                grid.addLine(to: point(Double(i) * Double.pi / 6, radius * 1.6))
            }
            context.stroke(grid, with: .color(sky.opacity(0.13)), lineWidth: 0.75)
            var ticks = Path()
            for i in 0..<96 {
                let angle = Double(i) * Double.pi / 48
                ticks.move(to: point(angle, radius - (i % 8 == 0 ? 7 : 3)))
                ticks.addLine(to: point(angle, radius))
            }
            context.stroke(ticks, with: .color(sky.opacity(0.6)), lineWidth: 1)
            // The halo is decorative. Only a live search draws the sweep.
            let orbit = seconds.truncatingRemainder(dividingBy: 22) * Double.pi / 11
            for i in 0..<4 {
                let a = orbit + Double(i) * Double.pi / 2
                let glow = i.isMultiple(of: 2) ? c : HunterStyle.lilac
                var arc = Path()
                arc.addArc(center: center, radius: radius + 3, startAngle: .radians(a),
                           endAngle: .radians(a + 0.48), clockwise: false)
                context.stroke(arc, with: .color(glow.opacity(0.13)), lineWidth: 6)
                context.stroke(arc, with: .color(glow.opacity(0.83)),
                               style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            guard active else { return }
            for shift in [0.0, 1.4] {
                let pulse = (seconds + shift).truncatingRemainder(dividingBy: 2.8) / 2.8
                let wave = 17 + CGFloat(pulse) * (radius - 17)
                context.stroke(ring(wave), with: .color(c.opacity(0.65 * (1 - pulse))), lineWidth: 1.4)
                context.stroke(ring(wave), with: .color(c.opacity(0.10 * (1 - pulse))), lineWidth: 6)
            }
            guard !connected else { return }
            let t = seconds.truncatingRemainder(dividingBy: 4.8)
            let angle = t * Double.pi / 2.4 - 0.61
            var sector = Path()
            sector.move(to: center)
            sector.addArc(center: center, radius: radius, startAngle: .radians(angle - 1.42),
                          endAngle: .radians(angle), clockwise: false)
            sector.closeSubpath()
            let gradient = Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: sky.opacity(0.1), location: 0.09),
                .init(color: c.opacity(0.55), location: 0.226),
                .init(color: .clear, location: 0.228),
                .init(color: .clear, location: 1)
            ])
            context.fill(sector, with: .conicGradient(gradient, center: center, angle: .radians(angle - 1.42)))
            var ray = Path()
            ray.move(to: center)
            ray.addLine(to: point(angle, radius))
            context.stroke(ray, with: .color(c.opacity(0.09)), lineWidth: 9)
            context.stroke(ray, with: .color(c.opacity(0.26)), lineWidth: 4)
            context.stroke(ray, with: .color(c), lineWidth: 1.6)
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: active ? 1.0 / 30 : 1.0 / 15, paused: !motion)) { clock in
            draw(motion ? clock.date.timeIntervalSinceReferenceDate : 0.36)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct HunterRadar: View {
    let active: Bool
    let spots: [HunterSpot]
    let reading: RadarReading?
    let connected: Bool
    let counterpart: SearchPerson?
    let select: (SearchPerson) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    private var motion: Bool { !reduceMotion && phase == .active }

    private var center: some View {
        Image("HunterMark").resizable().scaledToFit()
            .frame(width: active ? 27 : 57, height: active ? 27 : 57)
            .padding(active ? 3 : 7).background(HunterStyle.night, in: Circle())
            .overlay(Circle().stroke(HunterStyle.shine, lineWidth: 1.6))
            .shadow(color: HunterStyle.cyan.opacity(0.48), radius: active ? 7 : 17)
            .accessibilityLabel("Вы в центре радара")
            .allowsHitTesting(false)
    }

    private func linkedAvatar(_ person: SearchPerson) -> some View {
        let highlight = reading?.hunterAccent ?? HunterStyle.cyan
        let unknown = reading?.hunterUwbAngle == nil && reading?.hunterMotionSector == nil
        return Button {
            select(person)
        } label: {
            HunterAvatar(kind: HunterStyle.animal(person)).frame(width: 40, height: 40)
                .padding(2).background(HunterStyle.night, in: Circle())
                .overlay(Circle().stroke(highlight, lineWidth: 1.6))
                .overlay(alignment: .bottomTrailing) {
                    if unknown {
                        Text("?").font(.system(size: 13, weight: .heavy, design: .rounded))
                            .foregroundColor(HunterStyle.night).frame(width: 17, height: 17)
                            .background(Color.white, in: Circle())
                            .overlay(Circle().stroke(HunterStyle.night, lineWidth: 1.5))
                    }
                }
                .shadow(color: highlight.opacity(0.35), radius: 6)
                .frame(width: 46, height: 46).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Открыть карточку · " + person.title)
        .accessibilityValue(unknown ? "Направление неизвестно" : (reading?.summary ?? ""))
    }

    private func connectedMarker(_ person: SearchPerson, _ size: CGSize) -> some View {
        let target = RadarTarget(slot: 0, meters: reading?.meters, angle: reading?.hunterUwbAngle,
                                 sector: reading?.hunterMotionSector,
                                 size: size, connected: true)
        return MovingMarker(target: target, motion: motion, marker: linkedAvatar(person))
            .id(person.id)
    }

    private func contacts(_ size: CGSize) -> some View {
        let width = min(108, max(0, (size.width - 22) / 2))
        let sorted = spots.filter { (0...3).contains($0.slot) }.sorted { $0.slot < $1.slot }
        return ForEach(sorted) { spot in
            let target = RadarTarget(slot: spot.slot, meters: spot.info.meters, angle: nil,
                                     size: size, connected: false)
            MovingMarker(target: target, motion: motion,
                         marker: RadarSpotButton(spot: spot, select: select, width: width))
        }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RadarField(active: active, connected: connected, motion: motion)
                if connected {
                    if let person = counterpart { connectedMarker(person, proxy.size) }
                } else {
                    contacts(proxy.size)
                }
                center
            }.frame(width: proxy.size.width, height: proxy.size.height)
        }.frame(height: active || connected ? 260 : 200).clipped()
    }
}
