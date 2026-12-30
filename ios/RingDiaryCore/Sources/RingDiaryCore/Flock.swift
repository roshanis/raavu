// RingDiaryCore: a flock of starlings, drawn as short strokes. The birds fly as one long body that bends, folds and thins out
// (`SwarmBody`) and gather into a shape: Raavu's three rings on the welcome screen, one ring when the first sync is done, a
// ring around Readiness, the step bar past the day's target. Plain arithmetic with a fixed seed, so every frame is the same on
// every phone and can be tested without one.
import Foundation

public struct Flock: Sendable {
    /// Where the birds gather. In units of half the picture's shorter side, from its middle: 1 is the edge.
    public enum Shape: Equatable, Sendable {
        /// A ring around the middle.
        case ring(radius: Double, thickness: Double)
        /// Raavu's mark: rings that are open towards the end, from the outside in. Each has its own colour.
        case arcs([Arc])
        /// Anything else: a step bar, the dots of a chart.
        case places([SwarmPlace])

        public struct Arc: Equatable, Sendable {
            public let radius: Double
            public let thickness: Double
            /// How much of the way round it goes, clockwise from the top: 0 to 1.
            public let share: Double

            public init(radius: Double, thickness: Double, share: Double) {
                self.radius = radius
                self.thickness = thickness
                self.share = share
            }
        }

        /// The three rings of `BrandMark`, with its proportions.
        public static let mark = Shape.arcs([
            Arc(radius: 0.86, thickness: 0.15, share: 0.9),
            Arc(radius: 0.62, thickness: 0.15, share: 0.75),
            Arc(radius: 0.38, thickness: 0.15, share: 0.6),
        ])
        public static let ring = Shape.ring(radius: 0.76, thickness: 0.2)

        /// Around a score from 0 to 100: a tight ring for a high one, a loose one for a low one. From 62 down it stays as loose
        /// as it gets, so there is always room for the number inside.
        public static func ring(score: Int) -> Shape {
            let thickness = min(0.44, max(0.1, 0.1 + 0.9 * Double(100 - score) / 100))
            return .ring(radius: 0.95 - thickness / 2, thickness: thickness)
        }

        /// A full bar around the middle.
        public static func bar(long: Double, thick: Double) -> Shape {
            .places((0..<4).flatMap { row in
                (0..<240).map { SwarmPlace(x: ((Double($0) + 0.5) / 240 - 0.5) * long, y: ((Double(row) + 0.5) / 4 - 0.5) * thick) }
            })
        }

        /// A small, round cluster at each place.
        public static func clusters(at places: [SwarmPlace], size: Double) -> Shape {
            .places(places.flatMap { place in
                (0..<24).map { i in
                    let out = size * ((Double(i) + 0.5) / 24).squareRoot(), around = Double(i) * 2.399_963
                    return SwarmPlace(x: place.x + cos(around) * out, y: place.y + sin(around) * out)
                }
            })
        }
    }

    public struct Bird: Equatable, Sendable {
        /// Its place, in the units of `Shape`; `y` grows downwards.
        public fileprivate(set) var x = 0.0
        public fileprivate(set) var y = 0.0
        /// Units a second: the stroke is drawn against them.
        public fileprivate(set) var vx = 0.0
        public fileprivate(set) var vy = 0.0
        /// 0 up to `tints`: which of the picture's colours.
        public fileprivate(set) var tint = 0
        public fileprivate(set) var look = Look.near

        /// How it is drawn at this moment.
        public enum Look: Int, CaseIterable, Sendable {
            /// Fainter, as if farther away.
            case far
            case near
            /// In a turn its whole wing is seen: darker and broader. Turns run through the flock as dark waves.
            case turning
        }

        /// Its place in the flock's body.
        fileprivate let home: SwarmBody.Home
        /// 0 to 1, by chance: who is drawn fainter, and who turns first.
        fileprivate let chance: Double
        /// 0 to 1: how late it follows the others to the shape.
        fileprivate let lag: Double
        fileprivate let pull: Double
        /// Its place in the shape: an angle, and the way from the middle.
        fileprivate var angle = 0.0
        fileprivate var reach = 0.0
        /// How far round it still has to go on its last bit of the way.
        fileprivate var swing = 0.0

        fileprivate mutating func aim(angle: Double, reach: Double, swing: Double, tint: Int) {
            (self.angle, self.reach, self.swing, self.tint) = (angle, reach, swing, tint)
        }

        public static func == (a: Bird, b: Bird) -> Bool {
            a.x == b.x && a.y == b.y && a.vx == b.vx && a.vy == b.vy && a.tint == b.tint && a.look == b.look
        }
    }

    /// How long the birds take from the loose flock to the shape, and how long they then go on settling, in seconds.
    public static let gatherSeconds = 3.5
    public static let settleSeconds = 1.5
    /// They let go of the shape faster.
    static let letGoSeconds = 1.2

    public private(set) var birds: [Bird]
    /// 0: a loose flock. 1: all of them are in the shape, or on the last bit of the way.
    public private(set) var gathered = 0.0
    private var time: Double
    /// The picture's width over its height, 1 to 2: a wide picture gives the loose flock more room to the sides.
    private let wide: Double
    private let tints: Int
    private let seed: UInt64

    /// `tints`: how many colours the birds share. With `Shape.arcs` each ring has its own, and `tints` is not used.
    public init(count: Int, shape: Shape, tints: Int = 1, wide: Double = 1, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        self.wide = wide.isFinite ? min(2, max(1, wide)) : 1
        self.tints = max(1, tints)
        self.seed = seed
        time = 0
        birds = (0..<max(0, min(count, 4_000))).map { i in
            let home = SwarmBody.home(of: i, trail: 0.11, &random)
            // The head leaves first, the tail follows.
            return Bird(home: home, chance: random.next(), lag: 0.6 * home.along + 0.4 * random.next(), pull: random.next(9, 23))
        }
        aim(at: shape)
        settle()
    }

    /// Another shape from here on. The birds stay where they are, and fly there.
    public mutating func aim(at shape: Shape) {
        var random = Seeded(state: ~seed)
        let shape = if case .places(let places) = shape { Shape.places(SwarmPlace.real(places)) } else { shape }
        for i in birds.indices {
            let share = random.next(), across = random.next() + random.next() - 1, which = random.next()
            switch shape {
            case .ring(let radius, let thickness):
                birds[i].aim(angle: 2 * .pi * share, reach: radius + across * thickness / 2, swing: 0.5, tint: i % tints)
            case .arcs(let arcs) where !arcs.isEmpty:
                // By length, so that every ring is equally dense.
                let arc = Self.arc(arcs, at: which)
                birds[i].aim(angle: 2 * .pi * arcs[arc].share * share - .pi / 2,
                             reach: arcs[arc].radius + across * arcs[arc].thickness / 2, swing: 0.5, tint: arc)
            case .places(let places) where !places.isEmpty:
                let place = SwarmPlace.one(of: places, for: i)
                birds[i].aim(angle: atan2(place.y, place.x), reach: hypot(place.x, place.y), swing: 0, tint: i % tints)
            case .arcs, .places:
                birds[i].aim(angle: 0, reach: 0, swing: 0, tint: 0)
            }
        }
    }

    private static func arc(_ arcs: [Shape.Arc], at place: Double) -> Int {
        let lengths = arcs.map { max(0, $0.radius * $0.share) }
        var left = place * lengths.reduce(0, +)
        for (i, length) in lengths.enumerated() {
            left -= length
            if left < 0 { return i }
        }
        return arcs.count - 1
    }

    // MARK: flying

    /// The next picture, `seconds` after the last one. `gathering`: towards the shape, or back to the loose flock.
    public mutating func fly(_ seconds: Double, gathering: Bool) {
        Swarm.steps(seconds) { step in
            time += step
            gathered = Swarm.within(gathered + (gathering ? step / Self.gatherSeconds : -step / Self.letGoSeconds))
            let air = air
            // In place: through `self` each bird would copy all of them first, which takes about 30 times as long.
            birds.withUnsafeMutableBufferPointer { birds in
                for i in birds.indices { air.advance(&birds[i], by: step) }
            }
        }
        let now = air
        for i in birds.indices { birds[i].look = now.look(of: birds[i]) }
    }

    /// All birds at once where they are on their way to: for a picture that holds still, and for a shape that was there
    /// before the screen opened.
    public mutating func settle(gathered isGathered: Bool? = nil) {
        if let isGathered { gathered = isGathered ? 1 : 0 }
        let ahead = 0.02, now = air, later = air(at: time + ahead)
        for i in birds.indices {
            let (at, next) = (now.place(of: birds[i]).point, later.place(of: birds[i]).point)
            birds[i].vx = (next.x - at.x) / ahead
            birds[i].vy = (next.y - at.y) / ahead
            // As far behind its place as a bird that has been flying for a while, so that none has to brake first.
            birds[i].x = at.x - birds[i].vx * Air.behind * (1 - gathered)
            birds[i].y = at.y - birds[i].vy * Air.behind * (1 - gathered)
            birds[i].look = now.look(of: birds[i])
        }
    }

    /// How many birds there are around a score, whatever it is.
    public static let aroundScore = 2_400

    /// The ring around a score (`Shape.ring(score:)`), with every bird where the morning's flight leaves it.
    public static func standing(around score: Int) -> Flock {
        var flock = Flock(count: aroundScore, shape: .ring(score: score))
        flock.settle(gathered: true)
        return flock
    }

    private var air: Air { air(at: time) }
    /// Once all birds are in the shape there is no body to work out.
    private func air(at time: Double) -> Air {
        Air(gathered: gathered, body: gathered < 1 ? Self.body(at: time, wide: wide) : nil)
    }

    /// Round a slow figure of eight that is never quite the same.
    private static func body(at time: Double, wide: Double) -> SwarmBody {
        SwarmBody(time: time, long: 2.9, edge: SwarmPlace(x: 0.97 * wide, y: 0.95)) { then in
            let q = then * 0.56 + 0.9
            return SwarmPlace(x: (0.66 * sin(q) + 0.05 * sin(q * 2.7)) * wide,
                              y: 0.3 * sin(2 * q + 0.7 * sin(q * 0.31) + 0.5) + 0.08 * sin(q * 0.73))
        } half: { along in 0.39 * SwarmBody.round(along, waist: time) + 0.015 }
    }

    /// What all birds share at one moment.
    private struct Air {
        let gathered: Double
        let body: SwarmBody?

        /// How firmly a loose bird keeps to its place in the body, and the time by which it is behind it.
        static let hold = 60.0
        static let behind = 2 / hold.squareRoot()

        func advance(_ bird: inout Bird, by dt: Double) {
            let (to, near) = place(of: bird)
            let dx = to.x - bird.x, dy = to.y - bird.y
            // Loose birds keep to their places, which is what gives the flock its edge. On the way to the shape each has a
            // spring of its own that comes to rest, with a push to the side: that is what makes them swirl.
            let loose = Swarm.within(1 - gathered * 5) * Swarm.within(1 - near * 6)
            let pull = Swarm.mix(bird.pull * (1 + near * 1.4), Self.hold, loose)
            let rest = 2 * pull.squareRoot() * Swarm.mix(0.72, 1, loose), side = 0.55 * (1 - near * 0.75) * (1 - loose)
            bird.vx += (pull * (dx - dy * side) - rest * bird.vx) * dt
            bird.vy += (pull * (dy + dx * side) - rest * bird.vy) * dt
            bird.x += bird.vx * dt
            bird.y += bird.vy * dt
        }

        /// Where a bird is flying to, and how near to its place in the shape that is (0 to 1).
        func place(of bird: Bird) -> (point: SwarmPlace, near: Double) {
            let near = near(bird)
            if near <= 0, let body { return (body.place(of: bird.home), 0) }
            // Slowly round, so that the ring still lives while the last birds come in.
            let angle = bird.angle + (near < 1 ? (1 - near) * bird.swing : 0)
            let shape = SwarmPlace(x: cos(angle) * bird.reach, y: sin(angle) * bird.reach)
            guard near < 1, let body else { return (shape, 1) }
            let loose = body.place(of: bird.home)
            return (SwarmPlace(x: Swarm.mix(loose.x, shape.x, near), y: Swarm.mix(loose.y, shape.y, near)), near)
        }

        private func near(_ bird: Bird) -> Double { Swarm.eased(gathered * 1.45 - bird.lag * 0.45) }

        /// No more dark waves once they are in the shape, and fewer faint birds.
        func look(of bird: Bird) -> Bird.Look {
            let near = near(bird), turn = (body?.turn(of: bird.home) ?? 0) * (1 - near)
            return turn > 0.25 + 0.6 * bird.chance ? .turning : bird.chance < 0.5 - 0.3 * near ? .far : .near
        }
    }

    // MARK: a flight that ends

    /// The birds come, gather, and become what stands there: the step bar, the dots of a chart. Or they stay.
    public struct Flight: Equatable, Sendable {
        /// They stay loose for this long, in seconds.
        public let loose: Double
        /// What they make is the birds themselves, and they don't fade away.
        public var stays = false

        /// The ring around the morning's Readiness.
        public static let ring = Flight(loose: 1.2, stays: true)
        /// The step bar, once a day past the day's target.
        public static let steps = Flight(loose: 3)
        /// The nights on Trends.
        public static let nights = Flight(loose: 0.6)

        static let fade = 0.9
        /// When what they gathered into, or around, shows, and when nothing moves any more.
        public var lands: Double { loose + Flock.gatherSeconds + 0.3 }
        public var seconds: Double { stays ? loose + Flock.gatherSeconds + Flock.settleSeconds : lands + Self.fade }

        public func gathers(at elapsed: Double) -> Bool { elapsed >= loose }
        /// 0 to 1: how much of the birds is seen. `flown`: how long they have been in the air, which in the morning can be
        /// longer, while last night is read.
        public func strength(at elapsed: Double, flown: Double) -> Double {
            Swarm.eased(flown / 0.4) * (stays ? 1 : 1 - Swarm.eased((elapsed - lands) / Self.fade))
        }
    }

    // MARK: when it moves

    public enum Motion: Equatable, Sendable {
        case flying
        /// The same picture stays: nobody sees it, or the shape is done. Nothing is worked out or drawn then.
        case held
        /// A picture that never moved: Reduce Motion or Low Power Mode.
        case still
    }

    public static func motion(reduceMotion: Bool, lowPower: Bool, seen: Bool, done: Bool) -> Motion {
        if reduceMotion || lowPower { return .still }
        return seen && !done ? .flying : .held
    }
}
