// RingDiaryCore: a swarm of tiny butterflies that settles where a number will stand. The larger ones each have wings of
// their own, flat shapes without outlines, after Kamisaka Sekka's "A Thousand Butterflies" (1904). The rest are two short
// strokes, like the starlings.
import Foundation

public struct Butterflies: Sendable {
    /// How one of the larger butterflies looks. Lengths in points, the rest as shares.
    public struct Wings: Equatable, Sendable {
        public enum Mark: Int, CaseIterable, Sendable { case spot, band, lowerSpot, plain }

        /// 0 up to `colors`: its pair of colours.
        public let color: Int
        public let long: Double
        public let full: Double
        public let pointed: Double
        public let low: Double
        /// 0: none.
        public let tail: Double
        public let mark: Mark
        /// Seen from the side, with one wing.
        public let sideways: Bool
    }

    public struct Butterfly: Sendable {
        /// Points from the picture's middle.
        public fileprivate(set) var x: Double
        public fileprivate(set) var y: Double
        /// The length of a small one's strokes.
        public let size: Double
        /// 0 to 2, for a small one.
        public let tint: Int
        public let wings: Wings?
        /// 0 to 1: how much of the way to its place in the number is done.
        public fileprivate(set) var near = 0.0

        fileprivate var vx = 0.0, vy = 0.0, beat: Double
        fileprivate let home: SwarmPlace, place: SwarmPlace
        fileprivate let a: Double, b: Double, pace: Double, lag: Double, pull: Double, rate: Double, lean: Double

        /// In radians: it leans the way it flies.
        public var tilt: Double { lean + max(-1, min(1, vx / 60)) * 0.65 }
        /// 0 to 1: how far its wings are open.
        public var open: Double { wings == nil ? 0.5 + 0.5 * sin(beat) : abs(sin(beat / 2)) }
        /// The larger ones fold up small in the number.
        public var scale: Double { 1 - 0.66 * near }
    }

    /// They fly, gather in the number, and melt into it once it shows. In seconds.
    static let flies = 2.0, gathers = 2.8, melts = 0.9
    public static let lands = flies + gathers
    public static let seconds = lands + 0.35 + melts
    /// Pairs of colours for the larger ones.
    public static let colors = 8

    public private(set) var all: [Butterfly]
    private var time = 0.0
    private let wide: Double

    /// `places`: what the number is made of, from its middle (`SwarmPlace.drawn`). `width`: the picture's.
    public init(places: [SwarmPlace], width: Double, count: Int = 340, large: Int = 64, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        let wide = min(118, max(0, width) / 3)
        self.wide = wide
        all = places.isEmpty ? [] : (0..<max(0, count)).map { i in
            let around = random.next(0, 2 * .pi)
            let out = pow(random.next(), 0.62) * (random.next() < 0.1 ? 1.45 : 1)
            let home = SwarmPlace(x: cos(around) * out, y: sin(around) * out)
            let wings = i >= large ? nil : Wings(
                color: i % Self.colors, long: random.next(5.4, 9.6), full: random.next(0.55, 1.25),
                pointed: random.next(0.1, 0.95), low: random.next(0.45, 0.95),
                tail: random.next() < 0.3 ? random.next(2, 4.6) : 0, mark: Wings.Mark.allCases[i % 4], sideways: i % 5 == 0)
            return Butterfly(x: home.x * wide, y: home.y * Self.tall, size: random.next(2.5, 4.1), tint: i % 3, wings: wings,
                             beat: random.next(0, 2 * .pi), home: home, place: .one(of: places, for: i),
                             a: random.next(0, 2 * .pi), b: random.next(0, 2 * .pi), pace: random.next(0.7, 1.3),
                             lag: random.next(), pull: random.next(4, 9),
                             rate: wings == nil ? random.next(9, 14) : random.next(5, 8.5), lean: random.next(-0.6, 0.6))
        }
    }

    private static let tall = 38.0

    /// 0 to 1: how much of the swarm is seen.
    public var strength: Double {
        Swarm.eased(time / 0.4) * (1 - Swarm.eased((time - Self.lands - 0.35) / Self.melts))
    }

    /// The next picture, `seconds` after the last one.
    public mutating func fly(_ seconds: Double) {
        Swarm.steps(seconds) { step in
            time += step
            let time = time, wide = wide
            all.withUnsafeMutableBufferPointer { all in
                for i in all.indices { Self.advance(&all[i], by: step, time: time, wide: wide) }
            }
        }
    }

    private static func advance(_ b: inout Butterfly, by dt: Double, time t: Double, wide: Double) {
        let q = t * b.pace, turn = 0.28 * sin(t * 0.3) + 0.12
        // Its place in the cloud, which leans and drifts, and its own unsteady flight around it.
        var x = sin(t * 0.36) * 34 + (b.home.x * cos(turn) - b.home.y * sin(turn) * 0.5) * wide
        x += sin(q * 0.9 + b.a) * 17 + sin(q * 2.3 + b.b) * 6
        var y = (b.home.y + b.home.x * sin(turn)) * tall + sin(b.home.x * 2.6 + t * 0.7) * 11
        y += sin(q * 1.3 + b.b) * 9 + sin(q * 3.7 + b.a) * 5
        b.near = Swarm.eased((t - flies - b.lag * gathers * 0.5) / (gathers * 0.38))
        x = Swarm.mix(x, b.place.x, b.near)
        y = Swarm.mix(y, b.place.y, b.near)
        let dx = x - b.x, dy = y - b.y, side = 0.3 * (1 - b.near)
        let pull = b.pull * (1 + 3 * b.near), rest = 2 * pull.squareRoot() * 0.8
        b.vx += (pull * (dx - dy * side) - rest * b.vx) * dt
        b.vy += (pull * (dy + dx * side) - rest * b.vy) * dt
        b.x += b.vx * dt
        b.y += b.vy * dt
        b.beat += dt * Swarm.mix(b.rate, 1.1, b.near)
    }
}
