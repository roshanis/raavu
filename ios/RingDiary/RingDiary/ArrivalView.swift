import RingDiaryCore
import SwiftUI

/// Birds, butterflies, water or fireflies on their way into what stands on a page. Where each of them is comes from
/// RingDiaryCore (`Flock`, `Butterflies`, `Water`, `Fireflies`), and when they play from `Arrival` and `StepBirds`; this
/// keeps them between two pictures and draws them. Not `@Observable`: the timeline asks for each picture.
final class SwarmFlight {
    private enum Kind {
        case birds(Flock, Flock.Flight, colors: [Color])
        case butterflies(Butterflies)
        case water(Water)
        case fireflies(Fireflies)
        /// Nothing until the number is known.
        case none
    }

    private var kind: Kind
    /// Since they were first seen, and since they know where they are flying to. In seconds.
    private var flown = 0.0
    private var elapsed = 0.0
    /// The last picture. The first one can come late, too: from when they know their way, the time counts.
    private var last: Date?
    /// When they learned where they are flying to.
    private(set) var aimedAt: Date?
    /// Sample mode only: one moment, held still for a picture.
    private(set) var held = false
    /// Somebody asked for this one (`Arrival.again`), so it is drawn in Low Power Mode, too.
    let asked: Bool

    /// The shortest time from one picture to the next, in seconds: a little under 1/30 and 1/60, so that no picture misses
    /// its turn on the screen by a hair and comes one later.
    let gap: Double
    private static let thirty = 0.03, sixty = 0.015

    private init(_ kind: Kind, aimed: Bool, gap: Double = SwarmFlight.thirty, asked: Bool = false) {
        self.kind = kind
        self.gap = gap
        self.asked = asked
        aimedAt = aimed ? .now : nil
        last = aimedAt
    }

    // MARK: what flies

    /// The canvas of an arrival: as wide as the card, and this high around the number, or around the moon of the night page.
    static func height(of arrival: Arrival) -> CGFloat {
        switch arrival {
        case .starlings: StandingFlock.height
        case .butterflies, .water: 164
        case .fireflies: sky
        }
    }
    /// The night page's sky, and half the height of its moon.
    static let sky: CGFloat = 264
    static let moon: CGFloat = 70

    /// Starlings are in the air at once. The others begin with `aim(at:)`.
    static func arriving(_ arrival: Arrival, asked: Bool) -> SwarmFlight {
        guard arrival == .starlings else {
            return SwarmFlight(.none, aimed: false, gap: arrival == .butterflies ? SwarmFlight.sixty : SwarmFlight.thirty, asked: asked)
        }
        // As many birds as stand around the score afterwards, in the same colour.
        let flock = Flock(count: Flock.aroundScore, shape: .places([]), wide: 1.5)
        return SwarmFlight(.birds(flock, .ring, colors: [Metric.readiness]), aimed: false, asked: asked)
    }

    /// From here on they know where to: into the number's strokes (`places`), or around the `score`. `width`: the canvas's.
    func aim(at places: [SwarmPlace], around score: Int?, arrival: Arrival, width: CGFloat) {
        switch arrival {
        case .starlings:
            guard case .birds(var flock, let flight, let colors) = kind, let score else { return }
            flock.aim(at: .ring(score: score))
            kind = .birds(flock, flight, colors: colors)
        case .butterflies: kind = .butterflies(Butterflies(places: places, width: width))
        case .water: kind = .water(Water(places: places, width: width))
        case .fireflies: kind = .fireflies(Fireflies(width: width, height: Self.sky, moon: Self.moon))
        }
        elapsed = 0
        aimedAt = .now
        last = aimedAt
    }

    /// Up from a full step bar and down on it again. `canvas`: with the bar in its middle.
    static func overTheBar(long: CGFloat, thick: CGFloat, canvas: CGSize) -> SwarmFlight {
        let unit = min(canvas.width, canvas.height) / 2
        var flock = Flock(count: StepBirds.count, shape: .bar(long: long / unit, thick: thick / unit), tints: 2,
                          wide: canvas.width / canvas.height)
        flock.settle(gathered: true)
        return SwarmFlight(.birds(flock, StepBirds.flight, colors: [Metric.activity, Metric.activityInk]), aimed: true)
    }

    /// One small cluster of birds for each night, from where the last ones stood. `places`: from the canvas's middle.
    static func nights(_ places: [SwarmPlace], canvas: CGSize, after last: SwarmFlight?) -> SwarmFlight {
        let unit = min(canvas.width, canvas.height) / 2
        let shape = Flock.Shape.clusters(at: places.map { SwarmPlace(x: $0.x / unit, y: $0.y / unit) }, size: 3.2 / unit)
        var flock: Flock
        if case .birds(let before, _, _)? = last?.kind {
            flock = before
            flock.aim(at: shape)
        } else {
            flock = Flock(count: 1_400, shape: shape, tints: 2, wide: canvas.width / canvas.height)
        }
        return SwarmFlight(.birds(flock, .nights, colors: [Metric.sleep, Metric.sleepInk]), aimed: true)
    }

    /// Sample mode only: the picture `seconds` after they learned where they are flying to.
    func hold(at seconds: Double) {
        for _ in 0..<Int(seconds * 30) { advance(1.0 / 30) }
        held = true
    }

    // MARK: one picture after the other

    private func advance(_ seconds: Double) {
        flown += seconds
        if aimedAt != nil { elapsed += seconds }
        switch kind {
        case .birds(var flock, let flight, let colors):
            kind = .none   // the only copy, so that no bird is copied
            flock.fly(seconds, gathering: aimedAt != nil && flight.gathers(at: elapsed))
            kind = .birds(flock, flight, colors: colors)
        case .butterflies(var all):
            kind = .none
            all.fly(seconds)
            kind = .butterflies(all)
        case .water(var water):
            kind = .none
            water.flow(seconds)
            kind = .water(water)
        case .fireflies(var all):
            kind = .none
            all.fly(seconds)
            kind = .fireflies(all)
        case .none: break
        }
    }

    func draw(at date: Date, on canvas: GraphicsContext, size: CGSize) {
        if !held {
            if let last { Arrival.pieces(of: date.timeIntervalSince(last)).forEach(advance) }
            last = date
        }
        var canvas = canvas
        switch kind {
        case .birds(let flock, let flight, let colors):
            canvas.opacity = flight.strength(at: elapsed, flown: flown)
            FlockView.draw(flock.birds, colors: colors, on: canvas, size: size)
        case .butterflies(let all):
            canvas.opacity = all.strength
            canvas.translateBy(x: size.width / 2, y: size.height / 2)
            draw(all, on: canvas)
        case .water(let water):
            canvas.translateBy(x: size.width / 2, y: size.height / 2)
            Self.draw(water, on: canvas)
        case .fireflies(let all):
            canvas.translateBy(x: size.width / 2, y: size.height / 2)
            Self.draw(all, on: canvas)
        case .none: break
        }
    }

    // MARK: butterflies

    /// The larger ones' wings and what is on them. Paper and ink, after Kamisaka Sekka; on a dark card the darkest is light.
    private static let inks: [(wing: Color, mark: Color)] = [
        (Color(light: 0xEF8A1F, dark: 0xF6A24C), Color(light: 0xFBE3C2, dark: 0x7A3E00)),
        (Color(light: 0xA85600, dark: 0xC97A1E), Color(light: 0xF2A94B, dark: 0xFBE3C2)),
        (Color(light: 0xF5C98A, dark: 0xF5C98A), Color(light: 0xC96A08, dark: 0xC96A08)),
        (Color(light: 0xC96A08, dark: 0xE0892E), Color(light: 0xF4F3EF, dark: 0xF4F3EF)),
        (Color(light: 0x14352A, dark: 0xD5E6DC), Color(light: 0xF2A94B, dark: 0xC96A08)),
        (Color(light: 0xF2A94B, dark: 0xF2A94B), Color(light: 0xA85600, dark: 0xA85600)),
        (Color(light: 0xEF8A1F, dark: 0xF6A24C), Color(light: 0xA85600, dark: 0xA85600)),
        (Color(light: 0x8FB39F, dark: 0x8FB39F), Color(light: 0xF4F3EF, dark: 0xF4F3EF)),
    ]
    private static let small = [Color(light: 0xEF8A1F, dark: 0xF6A24C), Color(light: 0xC96A08, dark: 0xE0892E),
                                Color(light: 0xF2A94B, dark: 0xF9C27F)]
    /// Each one's right wing, and the mark on it: they keep their form.
    private var forms: [(wing: Path, mark: Path)] = []

    private static func form(_ w: Butterflies.Wings) -> (wing: Path, mark: Path) {
        let out = w.long * w.full, top = -w.long * (0.55 + 0.45 * w.pointed), low = w.long * w.low
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
        var wing = Path(), mark = Path()
        wing.move(to: p(0.3, 0))
        wing.addCurve(to: p(out, top * 0.82), control1: p(out * 0.15, top * 0.8), control2: p(out * 0.7, top * 1.12))
        wing.addCurve(to: p(0.3, 0.6), control1: p(out * 1.12, top * 0.3), control2: p(out * 0.7, w.long * 0.08))
        wing.closeSubpath()
        wing.move(to: p(0.3, 0.2))
        wing.addCurve(to: p(out * 0.62, low * 0.9), control1: p(out * 0.6, 0), control2: p(out * 0.95, low * 0.35))
        if w.tail > 0 { wing.addLine(to: p(out * 0.5, low * 0.9 + w.tail)) }
        wing.addCurve(to: p(0.3, 0.2), control1: p(out * 0.3, low * 1.05), control2: p(out * 0.08, low * 0.6))
        wing.closeSubpath()
        func oval(_ x: Double, _ y: Double, _ wide: Double, _ high: Double) {
            mark.addEllipse(in: CGRect(x: x - wide, y: y - high, width: wide * 2, height: high * 2))
        }
        switch w.mark {
        case .spot: oval(out * 0.62, top * 0.55, w.long * 0.15, w.long * 0.15)
        case .lowerSpot: oval(out * 0.42, low * 0.5, w.long * 0.13, w.long * 0.2)
        case .band:
            mark.move(to: p(out * 0.96, top * 0.8))
            mark.addCurve(to: p(out * 0.5, 0), control1: p(out * 1.08, top * 0.35), control2: p(out * 0.8, w.long * 0.02))
            mark.addCurve(to: p(out * 0.96, top * 0.8), control1: p(out * 0.72, -w.long * 0.1), control2: p(out * 0.86, top * 0.4))
            mark.closeSubpath()
        case .plain: break
        }
        return (wing, mark)
    }

    private func draw(_ swarm: Butterflies, on canvas: GraphicsContext) {
        if forms.isEmpty { forms = swarm.all.compactMap(\.wings).map(Self.form) }
        var strokes = [Path](repeating: Path(), count: Self.small.count)
        // Left and right wings apart: one is the other's mirror image, so it is drawn the other way round, and where two
        // such shapes of one path cross, a fill leaves a hole.
        var wings = [Path](repeating: Path(), count: Self.inks.count * 2), marks = wings
        var large = 0
        for b in swarm.all {
            guard let w = b.wings else {
                // Two wings, as two short strokes that open and close.
                for side in [-1.0, 1.0] {
                    let angle = b.tilt - .pi / 2 + side * (0.42 + 0.85 * b.open)
                    strokes[b.tint].move(to: CGPoint(x: b.x, y: b.y))
                    strokes[b.tint].addLine(to: CGPoint(x: b.x + cos(angle) * b.size, y: b.y + sin(angle) * b.size))
                }
                continue
            }
            let form = forms[large], open = w.sideways ? 0.75 + 0.25 * b.open : 0.28 + 0.72 * b.open
            large += 1
            for side in w.sideways ? [1.0] : [-1.0, 1.0] {
                let place = CGAffineTransform(translationX: b.x, y: b.y).rotated(by: b.tilt)
                    .scaledBy(x: side * open * b.scale, y: b.scale)
                let i = w.color * 2 + (side < 0 ? 0 : 1)
                wings[i].addPath(form.wing, transform: place)
                marks[i].addPath(form.mark, transform: place)
            }
        }
        for (i, color) in Self.small.enumerated() {
            canvas.stroke(strokes[i], with: .color(color), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
        }
        for (i, ink) in Self.inks.enumerated() {
            for side in [i * 2, i * 2 + 1] { canvas.fill(wings[side], with: .color(ink.wing)) }
            for side in [i * 2, i * 2 + 1] { canvas.fill(marks[side], with: .color(ink.mark)) }
        }
    }

    // MARK: water

    private static let blues = [Color(light: 0x26358C, dark: 0x5866F2), Metric.sleep, Color(light: 0x98A3F7, dark: 0xC3CAFF)]

    private static func draw(_ water: Water, on canvas: GraphicsContext) {
        for (tint, color) in blues.enumerated() {
            // What comes and goes, and what is all there: one stroke for each.
            for whole in [false, true] {
                var path = Path(), strength = 0.0, count = 0.0
                for s in water.strokes where s.tint == tint && s.strength > 0 && (s.strength >= 0.6) == whole {
                    let x = s.dx * s.length / 2, y = s.dy * s.length / 2
                    path.move(to: CGPoint(x: s.x - x, y: s.y - y))
                    path.addLine(to: CGPoint(x: s.x + x, y: s.y + y))
                    strength += s.strength
                    count += 1
                }
                guard count > 0 else { continue }
                canvas.stroke(path, with: .color(color.opacity(strength / count * 0.92)),
                              style: StrokeStyle(lineWidth: tint == 2 ? 1.4 : 1.1, lineCap: .round))
            }
        }
    }

    // MARK: fireflies

    private static let paleAmber = Color(red: 1, green: 0.87, blue: 0.61)

    private static func draw(_ swarm: Fireflies, on canvas: GraphicsContext) {
        let steps = [0.24, 0.42, 0.6, 0.8, 1]
        var dots = [Path](repeating: Path(), count: steps.count * 2)
        for f in swarm.all where f.light >= 0.03 {
            let at = CGPoint(x: f.x, y: f.y)
            if f.bright {
                let glow = Gradient(stops: [.init(color: NightPageCard.amber.opacity(0.4 * f.light), location: 0),
                                            .init(color: NightPageCard.amber.opacity(0.11 * f.light), location: 0.4),
                                            .init(color: NightPageCard.amber.opacity(0), location: 1)])
                canvas.fill(Path(ellipseIn: CGRect(x: f.x - 15, y: f.y - 15, width: 30, height: 30)),
                            with: .radialGradient(glow, center: at, startRadius: 0, endRadius: 15))
            }
            // A dot, longer the faster it flies.
            let speed = max(hypot(f.vx, f.vy), 0.001), back = min(1.9, 0.4 + speed * 0.07) / speed
            let i = min(steps.count - 1, Int(f.light * Double(steps.count))) + (f.bright ? steps.count : 0)
            dots[i].move(to: CGPoint(x: f.x - f.vx * back, y: f.y - f.vy * back))
            dots[i].addLine(to: CGPoint(x: f.x + f.vx * back * 0.2, y: f.y + f.vy * back * 0.2))
        }
        for (i, path) in dots.enumerated() {
            let bright = i >= steps.count
            canvas.stroke(path, with: .color((bright ? paleAmber : NightPageCard.amber).opacity(steps[i % steps.count])),
                          style: StrokeStyle(lineWidth: bright ? 2.4 : 1.25, lineCap: .round))
        }
    }
}

/// Draws a flight, about 30 pictures a second, and 60 of butterflies: the others are streaks along their way, but a
/// wing is a shape, and a shape shows every jump. Nothing is drawn while nobody sees it, with Reduce Motion or, unless somebody
/// asked for it, in Low Power Mode. It takes no tap, and VoiceOver has what it flies into.
struct SwarmView: View {
    let flight: SwarmFlight
    @State private var inSight = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appCovered) private var appCovered
    @Environment(\.pageInFront) private var pageInFront

    var body: some View {
        let motion = Flock.motion(reduceMotion: reduceMotion, lowPower: PowerMode.shared.isLow && !flight.asked,
                                  seen: inSight && pageInFront && scenePhase == .active && !appCovered, done: false)
        ZStack {
            Color.clear
            if flight.held || motion == .flying {
                TimelineView(.animation(minimumInterval: flight.gap, paused: flight.held)) { context in
                    Canvas { canvas, size in flight.draw(at: context.date, on: canvas, size: size) }
                }
            }
        }
        .onSight(ofShare: 0.05) { inSight = $0 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Words that stand where something flies: the marks behind them fade away softly, so that none fills the space between
    /// their letters. It takes them out of what is drawn before the words, up to the `compositingGroup()` around both, and
    /// leaves the card as it is.
    func staysClear(of flight: SwarmFlight?) -> some View {
        background {
            if flight != nil {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.black.opacity(0.85))
                    .padding(.horizontal, -3)
                    .padding(.vertical, -2)
                    .blur(radius: 4)
                    .blendMode(.destinationOut)
            }
        }
    }
}

// MARK: - A number they fly into

/// What a view keeps while something flies into its number. Nothing of it outlives the view but the one stamp in the
/// settings (`Arrival.playedKey`).
@MainActor @Observable final class Arriving {
    fileprivate(set) var flight: SwarmFlight?
    /// When the number shows, and what comes next.
    fileprivate var landing = Landing()
    /// They come as soon as this much of what waits can be seen: less than the air above and under the digits, so nobody sees a
    /// part of a number that isn't there.
    fileprivate static let sliver = 0.05
    /// Whether the number is in sight on its page, nil until it has its place there.
    fileprivate var numberSeen: Bool?
    /// The same for the words that wait with it, where there are any (`waits(with:)`).
    fileprivate var wordsSeen = false
    /// Only words are in sight, and not what flies: the number is, whenever the picture around it (`SwarmView`) is drawn for it.
    fileprivate var wordsOnly: Bool { numberSeen == false && wordsSeen }

    /// Nothing is noted for a held picture.
    fileprivate var played: String {
        get { ArrivalSample.heldAt == nil ? UserDefaults.standard.string(forKey: Arrival.playedKey) ?? "" : "" }
        set { if ArrivalSample.heldAt == nil { UserDefaults.standard.set(newValue, forKey: Arrival.playedKey) } }
    }

    /// The number (at night the moon) isn't there yet. `moment` is what `Arrival` decides on; nil when nothing flies here.
    func hides(_ moment: Arrival.Moment?) -> Bool { landing.hides(moment, played: played) }

    /// A tap: the number is there right away.
    func finish(_ moment: Arrival.Moment?) {
        guard let moment, hides(moment) else { return }
        played = moment.noted(played: played)
        withAnimation(.easeOut(duration: 0.2)) { end() }
    }

    /// Whether the number's menu has `Arrival.again` in it.
    func offers(_ moment: Arrival.Moment?) -> Bool { landing.offers(moment, played: played) }

    /// Somebody chose it. The view then looks at its moment anew (`asks`).
    func again() {
        landing.again()
        asks += 1
    }

    fileprivate var asks = 0

    fileprivate func leaves() { if landing.asked { landing.leaves() } }

    fileprivate func sees(_ moment: Arrival.Moment?, number: String?, wordsOnly: Bool, ready: Bool) -> Landing.Orders {
        // Where nothing flies by itself, the number is there without fading in.
        withAnimation(moment?.moves == true || landing.asked ? .easeOut(duration: 0.3) : nil) {
            var next = landing
            let orders = next.sees(moment, number: number, wordsOnly: wordsOnly, ready: ready, played: played)
            if next != landing { landing = next }
            if orders.end { flight = nil }
            if orders.begin, let moment { flight = .arriving(Arrival(moment.part), asked: next.asked) }
            return orders
        }
    }

    fileprivate func end() {
        flight = nil
        landing.end()
    }
}

extension View {
    /// The number is hidden until what flies into it at this time of day has landed. `number`: its text, in
    /// `DashFont.leadNumber`; nil for the night page's moon. `score`: the number the starlings gather around.
    func arrives(_ moment: Arrival.Moment?, _ arriving: Arriving, number: String?, around score: Int? = nil) -> some View {
        modifier(ArrivesModifier(moment: moment, arriving: arriving, number: number, score: score))
    }

    /// Words under the number that show with it.
    func waits(_ moment: Arrival.Moment?, with arriving: Arriving) -> some View {
        opacity(arriving.hides(moment) ? 0 : 1).onSight(ofShare: Arriving.sliver) { arriving.wordsSeen = $0 }
    }
}

/// The line in the menu of a number, or of the moon, that lets them fly into it once more. Without it that menu can be empty,
/// and then none opens.
struct FlyAgainButton: View {
    let moment: Arrival.Moment?
    let arriving: Arriving

    var body: some View {
        if arriving.offers(moment) { Button(Arrival.again) { arriving.again() } }
    }
}

private struct ArrivesModifier: ViewModifier {
    let moment: Arrival.Moment?
    let arriving: Arriving
    let number: String?
    let score: Int?
    /// The room for the number: the card without its padding.
    @State private var room: CGFloat = 0

    private struct Step: Equatable {
        let moment: Arrival.Moment?
        let number: String?
        let wordsOnly: Bool
        let ready: Bool
        let asks: Int
    }

    private var step: Step {
        var now = moment
        now?.inSight = arriving.numberSeen == true && moment?.inSight == true
        return Step(moment: now, number: number, wordsOnly: arriving.wordsOnly && moment?.inSight == true,
                    ready: arriving.numberSeen != nil && room > 0, asks: arriving.asks)
    }

    func body(content: Content) -> some View {
        let step = step
        return content
            .opacity(arriving.hides(moment) ? 0 : 1)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .onSight(ofShare: Arriving.sliver) { arriving.numberSeen = $0 }
            .overlay {
                if let flight = arriving.flight, let moment {
                    SwarmView(flight: flight)
                        .frame(height: SwarmFlight.height(of: Arrival(moment.part)))
                        // Over the card's padding, to its edges.
                        .padding(.horizontal, -Space.xl)
                }
            }
            // Behind the words above and below it.
            .zIndex(-1)
            .task(id: step) { await play(step) }
            .onDisappear { arriving.leaves() }
    }

    /// Again with every change of the moment, the number or its place, and when somebody asks: what flies goes on from where it
    /// is, or is over.
    private func play(_ now: Step) async {
        // What is over is over at once. What begins waits until the page has settled: this same step may have moved the number
        // out of sight, and then there is a new one.
        _ = arriving.sees(now.moment, number: now.number, wordsOnly: now.wordsOnly, ready: false)
        let settles = arriving.landing.settles(now.moment, wordsOnly: now.wordsOnly, now: .now)
        guard now.ready, (try? await Task.sleep(for: .seconds(settles))) != nil else { return }
        let orders = arriving.sees(now.moment, number: now.number, wordsOnly: now.wordsOnly, ready: true)
        guard let moment = now.moment, let flight = arriving.flight else { return }
        let arrival = Arrival(moment.part)
        if orders.aim {
            // The starlings gather around the number, and everything else flies into its strokes.
            let places = arrival == .starlings ? [] : now.number.map { Self.places(of: $0, room: room) } ?? []
            // Without a place to go to there is no flight: the number stands there at once.
            if arrival == .starlings ? score == nil : now.number != nil && places.isEmpty { return arriving.finish(moment) }
            flight.aim(at: places, around: score, arrival: arrival, width: room + 2 * Space.xl)
            arriving.played = moment.noted(played: arriving.played)
        }
        guard flight.aimedAt != nil else { return }
        if let held = ArrivalSample.heldAt {
            if !flight.held { flight.hold(at: held) }
            return
        }
        guard await Self.wait(until: arrival.lands, since: flight) else { return }
        withAnimation(.easeIn(duration: 0.7)) { arriving.landing.land() }
        guard await Self.wait(until: arrival.seconds, since: flight) else { return }
        arriving.end()
    }

    /// False when the moment has changed: the next one goes on.
    private static func wait(until seconds: Double, since flight: SwarmFlight) async -> Bool {
        guard let start = flight.aimedAt else { return false }
        try? await Task.sleep(for: .seconds(max(0, seconds - Date.now.timeIntervalSince(start))))
        return !Task.isCancelled
    }

    /// Where the number's own strokes are, from its middle, in points.
    @MainActor private static func places(of number: String, room: CGFloat) -> [SwarmPlace] {
        let renderer = ImageRenderer(content: Text(number).font(DashFont.leadNumber).lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(.black))
        renderer.proposedSize = ProposedViewSize(width: room, height: nil)
        renderer.scale = 1
        guard let image = renderer.cgImage else { return [] }
        let width = image.width, height = image.height
        var picture = [UInt8](repeating: 0, count: width * height)
        picture.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return SwarmPlace.drawn(in: picture, width: width)
    }
}

/// Sample mode only, for pictures and films in the Simulator: `-demo.arrival 2.2` holds that moment of the page's arrival,
/// `-demo.arrival play` plays it.
enum ArrivalSample {
    static var isOn: Bool { setting != nil }
    static var heldAt: Double? { setting.flatMap(Double.init) }

    private static var setting: String? {
#if DEBUG && targetEnvironment(simulator)
        UserDefaults.standard.string(forKey: "demo.arrival")
#else
        nil
#endif
    }
}

// MARK: - The nights on Trends

/// Starlings that land on the days of a chart when it first shows, and fly on to their new places when the range changes.
/// Behind the chart, which is there to be read all the time.
struct NightBirds: View {
    /// How many days the chart shows.
    let range: Int
    /// Where they are, given the plot's frame.
    let places: (CGRect) -> [CGPoint]
    let plot: Anchor<CGRect>?
    @State private var flight: SwarmFlight?
    @State private var flying = false
    @State private var inSight = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appCovered) private var appCovered
    @Environment(\.pageInFront) private var pageInFront
    @Environment(\.redactionReasons) private var redactionReasons

    private struct Step: Equatable {
        let range: Int
        let seen: Bool
    }

    var body: some View {
        GeometryReader { box in
            let canvas = CGSize(width: box.size.width, height: 150)
            // Not in Privacy mode: where they land is the score.
            let seen = inSight && pageInFront && scenePhase == .active && !appCovered && !reduceMotion
                && !PowerMode.shared.isLow && !redactionReasons.contains(.placeholder) && box.size.width > 0
            ZStack {
                if flying, seen, let flight { SwarmView(flight: flight) }
            }
            .frame(width: canvas.width, height: canvas.height)
            .position(x: box.size.width / 2, y: box.size.height / 2)
            .task(id: Step(range: range, seen: seen)) {
                guard seen, flown != range, let plot else { return flying = false }
                let middle = CGPoint(x: box.size.width / 2, y: box.size.height / 2)
                let nights = places(box[plot]).map { SwarmPlace(x: $0.x - middle.x, y: $0.y - middle.y) }
                guard !nights.isEmpty else { return flying = false }
                flown = range
                flight = .nights(nights, canvas: canvas, after: flight)
                flying = true
                try? await Task.sleep(for: .seconds(Flock.Flight.nights.seconds))
                if !Task.isCancelled { flying = false }
            }
        }
        .onSight(ofShare: 0.5) { inSight = $0 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The range they last flew for: once for each, until another is chosen.
    @State private var flown: Int?
}
