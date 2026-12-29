// RingDiaryCore: a flock of starlings, drawn as short strokes. The birds fly in a loose, turning flock and gather into a
// shape: Raavu's three rings on the welcome screen, one ring when the first sync is done. Plain arithmetic with a fixed
// seed, so every frame is the same on every phone and can be tested without one.
import Foundation

public struct Flock: Sendable {
    /// Where the birds gather. In units of half the picture's shorter side, from its middle: 1 is the edge.
    public enum Shape: Equatable, Sendable {
        /// A ring around the middle.
        case ring(radius: Double, thickness: Double)
        /// Raavu's mark: rings that are open towards the end, from the outside in. Each has its own colour.
        case arcs([Arc])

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
    }

    public struct Bird: Equatable, Sendable {
        /// Its place, in the units of `Shape`; `y` grows downwards.
        public fileprivate(set) var x = 0.0
        public fileprivate(set) var y = 0.0
        /// Units a second: the stroke is drawn against them.
        public fileprivate(set) var vx = 0.0
        public fileprivate(set) var vy = 0.0
        /// 0 up to `tints`: which of the picture's colours.
        public let tint: Int
        /// A third of the birds are drawn fainter, as if farther away.
        public let far: Bool

        /// Its place in the round, loose flock before that turns and bends.
        fileprivate let home: (x: Double, y: Double, z: Double)
        /// 0 to 1: how late it follows the others.
        fileprivate let lag: Double
        fileprivate let pull: Double
        /// Its place in the shape: an angle, and the way from the middle.
        fileprivate let angle: Double
        fileprivate let reach: Double

        public static func == (a: Bird, b: Bird) -> Bool {
            a.x == b.x && a.y == b.y && a.vx == b.vx && a.vy == b.vy && a.tint == b.tint && a.far == b.far
        }
    }

    /// How long the birds take from the loose flock to the shape, and how long they then go on settling, in seconds.
    public static let gatherSeconds = 3.5
    public static let settleSeconds = 1.5
    /// They let go of the shape faster.
    static let letGoSeconds = 1.2
    /// The longest gap between two pictures that is flown through. After a longer one (the app was away) they go on from
    /// where they were.
    static let longestGap = 0.25
    static let shortestStep = 1.0 / 60

    public private(set) var birds: [Bird]
    /// 0: a loose flock. 1: all of them are in the shape, or on the last bit of the way.
    public private(set) var gathered = 0.0
    private var time: Double
    /// The picture's width over its height, 1 to 2: a wide picture gives the loose flock more room to the sides.
    private let wide: Double

    /// `tints`: how many colours the birds share. With `Shape.arcs` each ring has its own, and `tints` is not used.
    public init(count: Int, shape: Shape, tints: Int = 1, wide: Double = 1, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        let count = max(0, min(count, 4_000))
        let tints = max(1, tints)
        self.wide = wide.isFinite ? min(2, max(1, wide)) : 1
        time = 0
        birds = (0..<count).map { i in
            let up = random.next(-1, 1), around = random.next(0, 2 * .pi), flat = (1 - up * up).squareRoot()
            // Most fly on the outside of the flock, a few well away from it.
            let out = random.next() < 0.1 ? random.next(1.1, 1.9) : 0.62 + 0.38 * random.next().squareRoot()
            let lag = random.next(), pull = random.next(9, 23), far = random.next() < 0.33
            let share = random.next(), across = random.next() + random.next() - 1
            let angle: Double, reach: Double, tint: Int
            switch shape {
            case .ring(let radius, let thickness):
                (angle, reach, tint) = (2 * .pi * share, radius + across * thickness / 2, i % tints)
            case .arcs(let arcs) where !arcs.isEmpty:
                // By length, so that every ring is equally dense.
                let arc = Self.arc(arcs, at: random.next())
                (angle, reach, tint) = (2 * .pi * arcs[arc].share * share - .pi / 2,
                                        arcs[arc].radius + across * arcs[arc].thickness / 2, arc)
            case .arcs:
                (angle, reach, tint) = (2 * .pi * share, 0, 0)
            }
            return Bird(tint: tint, far: far, home: (cos(around) * flat * out, up * out, sin(around) * flat * out),
                        lag: lag, pull: pull, angle: angle, reach: reach)
        }
        settle()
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
        guard seconds.isFinite, seconds > 0 else { return }
        var left = min(seconds, Self.longestGap)
        while left > 1e-9 {
            let step = min(left, Self.shortestStep)
            left -= step
            time += step
            gathered = Self.within(gathered + (gathering ? step / Self.gatherSeconds : -step / Self.letGoSeconds))
            let air = air
            // In place: through `self` each bird would copy all of them first, which takes about 30 times as long.
            birds.withUnsafeMutableBufferPointer { birds in
                for i in birds.indices { air.advance(&birds[i], by: step) }
            }
        }
    }

    /// All birds at once where they are on their way to: for a picture that holds still, and for a shape that was there
    /// before the screen opened.
    public mutating func settle(gathered isGathered: Bool? = nil) {
        if let isGathered { gathered = isGathered ? 1 : 0 }
        let ahead = 0.02, now = air
        var later = air
        later.time += ahead
        for i in birds.indices {
            let (now, next) = (now.place(of: birds[i]).point, later.place(of: birds[i]).point)
            birds[i].x = now.x
            birds[i].y = now.y
            birds[i].vx = (next.x - now.x) / ahead
            birds[i].vy = (next.y - now.y) / ahead
        }
    }

    private var air: Air { Air(time: time, gathered: gathered, wide: wide) }

    /// What all birds share at one moment.
    private struct Air {
        var time: Double
        let gathered: Double
        let wide: Double

        func advance(_ bird: inout Bird, by dt: Double) {
            let (to, near) = place(of: bird)
            let dx = to.x - bird.x, dy = to.y - bird.y
            // A spring that comes to rest, with a push to the side while they fly: that is what makes the flock swirl.
            let pull = bird.pull * (1 + near * 1.4), rest = 2 * pull.squareRoot() * 0.72, side = 0.55 * (1 - near * 0.75)
            bird.vx += (pull * (dx - dy * side) - rest * bird.vx) * dt
            bird.vy += (pull * (dy + dx * side) - rest * bird.vy) * dt
            bird.x += bird.vx * dt
            bird.y += bird.vy * dt
        }

        /// Where a bird is flying to at `time`, and how near to its place in the shape that is (0 to 1).
        func place(of bird: Bird) -> (point: (x: Double, y: Double), near: Double) {
            let near = Flock.eased(gathered * 1.45 - bird.lag * 0.45)
            // Slowly round, so that the ring still lives while the last birds come in.
            let angle = bird.angle + (near < 1 ? (1 - near) * 0.5 : 0)
            let shape = (x: cos(angle) * bird.reach, y: sin(angle) * bird.reach)
            guard near < 1 else { return (shape, near) }
            let q = time - bird.lag * 0.9
            let turn = q * 0.75, c = cos(turn), s = sin(turn)
            let x = bird.home.x * c + bird.home.z * s, z = bird.home.z * c - bird.home.x * s, y = bird.home.y
            // The flock turns, gets longer and shorter, leans, and a wave goes through it.
            let stretch = sin(q * 0.53), lean = 0.55 * sin(q * 0.37)
            let wave = sin(x * 2.4 + q * 1.3) * 0.32 + sin(z * 2 - q) * 0.12
            let size = 0.5
            let looseX = sin(q * 0.41) * 0.28 * wide + (x * (1.15 + 0.4 * stretch) + y * lean) * size
            let looseY = sin(q * 0.67 + 1) * 0.12 + (y * (0.8 - 0.28 * stretch) - x * lean * 0.6 + wave) * size
            let loose = (x: Flock.kept(looseX, inside: 0.96 * wide), y: Flock.kept(looseY, inside: 0.96))
            return ((loose.x + (shape.x - loose.x) * near, loose.y + (shape.y - loose.y) * near), near)
        }
    }

    private static func within(_ x: Double) -> Double { min(1, max(0, x)) }
    fileprivate static func eased(_ x: Double) -> Double {
        let x = within(x)
        return x * x * (3 - 2 * x)
    }
    /// Unchanged in the middle, and never past `edge`: no bird flies over the words above or below the picture.
    fileprivate static func kept(_ x: Double, inside edge: Double) -> Double {
        let free = edge * 0.7, over = abs(x) - free
        guard over > 0 else { return x }
        return (x < 0 ? -1 : 1) * (free + (edge - free) * tanh(over / (edge - free)))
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

    /// The same numbers on every phone, from one seed (SplitMix64).
    private struct Seeded {
        var state: UInt64

        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
        }

        mutating func next(_ low: Double, _ high: Double) -> Double { low + (high - low) * next() }
    }
}
