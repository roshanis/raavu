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
        /// 0 to 2, for a small one: the darkest while it turns. Turns run through the swarm as waves.
        public fileprivate(set) var tint: Int
        fileprivate let ownTint: Int
        public let wings: Wings?
        /// 0 to 1: how much of the way to its place in the number is done.
        public fileprivate(set) var near = 0.0
        /// In radians: it leans the way it flies, softly.
        public fileprivate(set) var tilt = 0.0

        fileprivate var vx = 0.0, vy = 0.0, beat: Double
        /// The way it flew just now, evened out.
        fileprivate var wayX = 0.0, wayY = 0.0
        /// Its place in the swarm's body, and in the number.
        fileprivate let home: SwarmBody.Home
        fileprivate var place: SwarmPlace
        /// 0 to 1: when it sets off for the number.
        fileprivate var order = 0.0
        fileprivate let chance: Double, pull: Double, rate: Double, lean: Double

        fileprivate mutating func leanIn() { tilt = lean + atan2(wayX, 55 + abs(wayY)) }

        /// 0 to 1: how far its wings are open.
        public var open: Double { 0.5 + 0.5 * sin(beat) }
        /// The larger ones fold up small once they are nearly there.
        public var scale: Double { 1 - 0.66 * Swarm.eased((near - 0.35) / 0.65) }
    }

    /// They fly, gather in the number, and melt into it once it shows. In seconds.
    static let flies = 2.3, gathers = 2.7, melts = 0.9
    public static let lands = flies + gathers
    public static let seconds = lands + 0.35 + melts
    /// Pairs of colours for the larger ones.
    public static let colors = 8

    public private(set) var all: [Butterfly]
    private var time = 0.0
    private var matched = false
    private let width: Double

    /// `places`: what the number is made of, from its middle (`SwarmPlace.drawn`). `width`: the picture's.
    public init(places: [SwarmPlace], width: Double, count: Int = 1_200, large: Int = 64, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        let width = min(1_200, max(120, Swarm.side(width)))
        self.width = width
        let places = SwarmPlace.real(places)
        let now = Self.body(at: 0, width: width), soon = Self.body(at: 0.02, width: width)
        all = places.isEmpty ? [] : (0..<max(0, count)).map { i in
            let home = SwarmBody.home(of: i, trail: 0.08, &random)
            let wings = i >= large ? nil : Wings(
                color: i % Self.colors, long: random.next(5.4, 9.6), full: random.next(0.55, 1.25),
                pointed: random.next(0.1, 0.95), low: random.next(0.45, 0.95),
                tail: random.next() < 0.3 ? random.next(2, 4.6) : 0, mark: Wings.Mark.allCases[i % 4], sideways: i % 5 == 0)
            // Those next to each other beat their wings nearly together, and fly nearly at the same time.
            let tint = i % 3 == 0 ? 0 : 2
            var b = Butterfly(x: 0, y: 0, size: random.next(1.6, 2.9), tint: tint, ownTint: tint, wings: wings,
                              beat: home.along * 9 + home.across * 1.8 + random.next(0, 1.2), home: home,
                              place: .one(of: places, for: i), chance: random.next(), pull: random.next(12, 20),
                              rate: random.next(4.6, 6.2), lean: random.next(-0.45, 0.45))
            let at = now.place(of: home), next = soon.place(of: home)
            (b.vx, b.vy) = ((next.x - at.x) * Self.unit / 0.02, (next.y - at.y) * Self.unit / 0.02)
            (b.x, b.y) = (at.x * Self.unit - b.vx * Self.behind, at.y * Self.unit - b.vy * Self.behind)
            (b.wayX, b.wayY) = (b.vx, b.vy)
            b.leanIn()
            return b
        }
    }

    /// 0 to 1: how much of the swarm is seen.
    public var strength: Double { 1 - Swarm.eased((time - Self.lands - 0.35) / Self.melts) }

    /// The next picture, `seconds` after the last one.
    public mutating func fly(_ seconds: Double) {
        time += Swarm.missed(seconds)
        Swarm.steps(seconds) { step in
            time += step
            if !matched, time >= Self.flies { match() }
            let time = time, matched = matched, body = Self.body(at: time, width: width)
            all.withUnsafeMutableBufferPointer { all in
                for i in all.indices { Self.advance(&all[i], by: step, time: time, body: body, gathers: matched) }
            }
        }
    }

    /// Points in one of the body's units: half the height of the picture around a number.
    private static let unit = 82.0
    /// How firmly each keeps to its place in the body, and the time by which it is behind it.
    private static let hold = 60.0, behind = 2 / hold.squareRoot()

    /// In from beyond the right edge, over the top to the left, and round where the number will stand.
    private static func body(at time: Double, width: Double) -> SwarmBody {
        let half = width / 2 / unit
        return SwarmBody(time: time, long: 1.3, pace: 1.25, edge: SwarmPlace(x: .infinity, y: 0.75)) { then in
            // How far away the head still is: 1 at the start, just outside the picture, then nearer and nearer.
            let away = Swarm.after(0.6 - then, soft: 0.35) / 0.66, round = 0.3 - 1.75 * Swarm.after(then - 0.2, soft: 0.25)
            return SwarmPlace(x: cos(round) * (0.6 * half + (0.4 * half + 0.25) * away), y: sin(round) * 0.32 + 0.08)
        } half: { along in 0.35 * SwarmBody.round(along, waist: time * 1.25) + 0.015 }
    }

    /// Neighbours in the air become neighbours in the number. The swarm is still turning, so what counts is where each
    /// will be when it gets there: that way nobody has to cross the others. From left to right.
    private mutating func match() {
        matched = true
        let lane = max(1, (all.count + 15) / 16)
        func inLanes(_ list: [(Int, SwarmPlace)]) -> [(Int, SwarmPlace)] {
            let across = list.sorted { ($0.1.x, $0.0) < ($1.1.x, $1.0) }
            return stride(from: 0, to: across.count, by: lane).flatMap { start in
                across[start..<min(across.count, start + lane)].sorted { ($0.1.y, $0.0) < ($1.1.y, $1.0) }
            }
        }
        let then = Self.body(at: Self.flies + 1.15, width: width)
        let from = inLanes(all.enumerated().map { ($0.offset, then.place(of: $0.element.home)) })
        let to = inLanes(all.enumerated().map { ($0.offset, $0.element.place) })
        for (rank, one) in from.enumerated() {
            all[one.0].place = to[rank].1
            all[one.0].order = 0.7 * Double(rank) / Double(all.count) + 0.3 * all[one.0].chance
        }
    }

    private static func advance(_ b: inout Butterfly, by dt: Double, time t: Double, body: SwarmBody, gathers going: Bool) {
        b.near = going ? Swarm.eased((t - flies - b.order * gathers * 0.36) / (gathers * 0.5)) : 0
        let loose = Swarm.within(1 - b.near * 6), at = body.place(of: b.home)
        let pull = Swarm.mix(b.pull * (1 + 2 * b.near), hold, loose), rest = 2 * pull.squareRoot() * Swarm.mix(0.95, 1, loose)
        b.vx += (pull * (Swarm.mix(at.x * unit, b.place.x, b.near) - b.x) - rest * b.vx) * dt
        b.vy += (pull * (Swarm.mix(at.y * unit, b.place.y, b.near) - b.y) - rest * b.vy) * dt
        b.x += b.vx * dt
        b.y += b.vy * dt
        b.wayX += (b.vx - b.wayX) * dt * 5
        b.wayY += (b.vy - b.wayY) * dt * 5
        b.leanIn()
        // The slower it flies, the slower its wings.
        b.beat += dt * b.rate * min(1.25, 0.22 + hypot(b.wayX, b.wayY) / 75)
        b.tint = body.turn(of: b.home) * (1 - b.near) > 0.2 + 0.6 * b.chance ? 1 : b.ownTint
    }
}
