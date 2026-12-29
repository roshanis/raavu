// RingDiaryCore: a swarm of tiny butterflies that comes in from the right, turns once as one and settles where a number
// will stand. The larger ones each have wings of their own, flat shapes without outlines, after Kamisaka Sekka's
// "A Thousand Butterflies" (1904). The rest are two short strokes, like the starlings.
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
        /// In radians: it leans the way it flies, softly.
        public fileprivate(set) var tilt = 0.0

        fileprivate var vx = 0.0, vy = 0.0, beat: Double
        /// The way it flew just now, evened out.
        fileprivate var wayX = 0.0, wayY = 0.0
        /// Its place in the cloud, which is round in all three directions, and in the number.
        fileprivate let homeX: Double, homeY: Double, homeZ: Double
        fileprivate var place: SwarmPlace
        /// 0 to 1: when it sets off for the number.
        fileprivate var order = 0.0
        fileprivate let late: Double, a: Double, b: Double, pull: Double, rate: Double, lean: Double

        fileprivate mutating func leanIn() { tilt = lean + atan2(wayX, 55 + abs(wayY)) }

        /// 0 to 1: how far its wings are open.
        public var open: Double { 0.5 + 0.5 * sin(beat) }
        /// The larger ones fold up small once they are nearly there.
        public var scale: Double { 1 - 0.66 * Swarm.eased((near - 0.35) / 0.65) }
    }

    /// They fly, gather in the number, and melt into it once it shows. In seconds.
    static let flies = 2.2, gathers = 2.8, melts = 0.9
    public static let lands = flies + gathers
    public static let seconds = lands + 0.35 + melts
    /// Pairs of colours for the larger ones.
    public static let colors = 8

    public private(set) var all: [Butterfly]
    private var time = 0.0
    private var matched = false
    private let width: Double

    /// `places`: what the number is made of, from its middle (`SwarmPlace.drawn`). `width`: the picture's.
    public init(places: [SwarmPlace], width: Double, count: Int = 340, large: Int = 64, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        let width = min(1_200, max(120, Swarm.side(width)))
        self.width = width
        all = places.isEmpty ? [] : (0..<max(0, count)).map { i in
            let up = random.next(-1, 1), around = random.next(0, 2 * .pi), level = (1 - up * up).squareRoot()
            let out = random.next() < 0.08 ? random.next(1.05, 1.35) : 0.3 + 0.7 * random.next().squareRoot()
            let x = cos(around) * level * out, y = up * out
            let wings = i >= large ? nil : Wings(
                color: i % Self.colors, long: random.next(5.4, 9.6), full: random.next(0.55, 1.25),
                pointed: random.next(0.1, 0.95), low: random.next(0.45, 0.95),
                tail: random.next() < 0.3 ? random.next(2, 4.6) : 0, mark: Wings.Mark.allCases[i % 4], sideways: i % 5 == 0)
            // Those next to each other beat their wings nearly together, and fly nearly at the same time.
            var b = Butterfly(x: 0, y: 0, size: random.next(2.5, 4.1), tint: i % 3, wings: wings,
                              beat: x * 2.6 + y * 1.8 + random.next(0, 1.2), homeX: x, homeY: y,
                              homeZ: sin(around) * level * out, place: .one(of: places, for: i),
                              late: 0.55 * (0.5 + 0.5 * x) + random.next(0, 0.3), a: random.next(0, 2 * .pi),
                              b: random.next(0, 2 * .pi), pull: random.next(12, 20), rate: random.next(4.6, 6.2),
                              lean: random.next(-0.45, 0.45))
            let now = Self.inTheCloud(b, at: 0, width: width), soon = Self.inTheCloud(b, at: 0.02, width: width)
            (b.x, b.y) = (now.x, now.y)
            (b.vx, b.vy) = ((soon.x - now.x) / 0.02, (soon.y - now.y) / 0.02)
            (b.wayX, b.wayY) = (b.vx, b.vy)
            b.leanIn()
            return b
        }
    }

    /// 0 to 1: how much of the swarm is seen.
    public var strength: Double { 1 - Swarm.eased((time - Self.lands - 0.35) / Self.melts) }

    /// The next picture, `seconds` after the last one.
    public mutating func fly(_ seconds: Double) {
        Swarm.steps(seconds) { step in
            time += step
            if !matched, time >= Self.flies { match() }
            let time = time, width = width, matched = matched
            all.withUnsafeMutableBufferPointer { all in
                for i in all.indices { Self.advance(&all[i], by: step, time: time, width: width, gathers: matched) }
            }
        }
    }

    /// Where one belongs in the cloud, which comes in from beyond the right edge, turns and leans as one.
    private static func inTheCloud(_ b: Butterfly, at t: Double, width: Double) -> SwarmPlace {
        let wide = 92.0, tall = 34.0, q = t - b.late, turn = q * 0.95 + 0.6, lean = 0.5 * sin(q * 0.7 + 0.4)
        let across = b.homeX * cos(turn) + b.homeZ * sin(turn), away = 1 - Swarm.eased((q + 0.8) / 2.25)
        var x = away * (width / 2 + wide * 2.4) + sin(q * 0.8) * 16
        x += (across * (1.1 + 0.2 * sin(q * 0.9)) + b.homeY * lean * 0.6) * wide
        var y = away * 46 * sin(q * 1.5 + 0.9)
        y += (b.homeY - across * lean * 0.55 + sin(across * 2.2 + q * 1.7) * 0.32) * tall
        // Its own small drift.
        return SwarmPlace(x: x + sin(q * 1.1 + b.a) * 5, y: y + sin(q * 1.4 + b.b) * 4)
    }

    /// Neighbours in the air become neighbours in the number, so that nobody has to cross the swarm. From left to right.
    private mutating func match() {
        matched = true
        let lane = max(1, (all.count + 15) / 16)
        func inLanes(_ list: [(Int, SwarmPlace)]) -> [(Int, SwarmPlace)] {
            let across = list.sorted { ($0.1.x, $0.0) < ($1.1.x, $1.0) }
            return stride(from: 0, to: across.count, by: lane).flatMap { start in
                across[start..<min(across.count, start + lane)].sorted { ($0.1.y, $0.0) < ($1.1.y, $1.0) }
            }
        }
        let from = inLanes(all.enumerated().map { ($0.offset, SwarmPlace(x: $0.element.x, y: $0.element.y)) })
        let to = inLanes(all.enumerated().map { ($0.offset, $0.element.place) })
        for (rank, one) in from.enumerated() {
            all[one.0].place = to[rank].1
            all[one.0].order = 0.7 * Double(rank) / Double(all.count) + 0.3 * all[one.0].a / (2 * .pi)
        }
    }

    private static func advance(_ b: inout Butterfly, by dt: Double, time t: Double, width: Double, gathers going: Bool) {
        b.near = going ? Swarm.eased((t - flies - b.order * gathers * 0.26) / (gathers * 0.58)) : 0
        let cloud = inTheCloud(b, at: t, width: width)
        let pull = b.pull * (1 + 2 * b.near), rest = 2 * pull.squareRoot() * 0.95
        b.vx += (pull * (Swarm.mix(cloud.x, b.place.x, b.near) - b.x) - rest * b.vx) * dt
        b.vy += (pull * (Swarm.mix(cloud.y, b.place.y, b.near) - b.y) - rest * b.vy) * dt
        b.x += b.vx * dt
        b.y += b.vy * dt
        b.wayX += (b.vx - b.wayX) * dt * 5
        b.wayY += (b.vy - b.wayY) * dt * 5
        b.leanIn()
        // The slower it flies, the slower its wings.
        b.beat += dt * b.rate * min(1.25, 0.22 + hypot(b.wayX, b.wayY) / 75)
    }
}
