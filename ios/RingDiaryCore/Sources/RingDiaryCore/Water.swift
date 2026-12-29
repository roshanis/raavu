// RingDiaryCore: water in short strokes. It runs in from the left as one stream that winds, folds and thins out, goes round
// where a number will stand and sinks into the number's own strokes. The number shows only once the water is gone.
import Foundation

public struct Water: Sendable {
    public struct Stroke: Sendable {
        /// The middle of the stroke, in points from the picture's middle.
        public fileprivate(set) var x = 0.0
        public fileprivate(set) var y = 0.0
        /// The way it flows: a length of 1.
        public fileprivate(set) var dx = 1.0
        public fileprivate(set) var dy = 0.0
        public fileprivate(set) var length = 0.0
        /// 0 to 1: how much of it is seen.
        public fileprivate(set) var strength = 0.0
        /// 0 to 2. 2 is the light on it, which runs along the stream.
        public fileprivate(set) var tint: Int

        fileprivate let ownTint: Int
        fileprivate let home: SwarmBody.Home
        fileprivate let place: SwarmPlace
        fileprivate let chance: Double, lag: Double, size: Double
    }

    /// It runs in, goes round and sinks. In seconds.
    static let runs = 2.2, pools = 1.0, sinks = 1.8
    public static let lands = runs + pools + sinks
    public static let seconds = lands + 0.1

    public private(set) var strokes: [Stroke]
    private var time = 0.0
    private let width: Double

    /// `places`: what the number is made of, from its middle (`SwarmPlace.drawn`). `width`: the picture's.
    public init(places: [SwarmPlace], width: Double, count: Int = 2_600, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        self.width = min(1_200, max(120, Swarm.side(width)))
        let places = SwarmPlace.real(places)
        strokes = places.isEmpty ? [] : (0..<max(0, count)).map { i in
            let home = SwarmBody.home(of: i, trail: 0, &random)
            // Darker and lighter lanes, as water has.
            let tint = Int((home.across + 1.3) * 4.6) % 3 == 1 ? 1 : 0
            return Stroke(tint: tint, ownTint: tint, home: home, place: .one(of: places, for: i), chance: random.next(),
                          lag: 0.75 * home.along + 0.25 * random.next(), size: random.next(3.2, 6.4))
        }
    }

    /// The next picture, `seconds` after the last one.
    public mutating func flow(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        time += seconds
        let time = time, now = Self.body(at: time, width: width), soon = Self.body(at: time + 0.03, width: width)
        strokes.withUnsafeMutableBufferPointer { strokes in
            for i in strokes.indices { Self.place(&strokes[i], time: time, now: now, soon: soon) }
        }
    }

    /// Points in one of the body's units: half the height of the picture around a number.
    private static let unit = 82.0

    /// The bed of the stream: it winds in from the left edge, and goes round in the middle, closer and closer.
    private static func body(at time: Double, width: Double) -> SwarmBody {
        let half = width / 2 / unit
        return SwarmBody(time: time, long: 2.3, pace: 1.1, folds: 0.8, edge: SwarmPlace(x: .infinity, y: 0.95)) { then in
            let away = Swarm.after(1 - then, soft: 0.4) / 1.03, round = .pi - 0.35 + 1.6 * Swarm.after(then - 0.1, soft: 0.25)
            return SwarmPlace(x: cos(round) * (0.5 * half + (0.5 * half + 0.35) * away),
                              y: -sin(round) * (0.4 + 0.1 * away) + 0.1 * sin(then * 4 + 1))
        } half: { along in
            let ends = min(1, along / 0.12, (1 - along) / 0.3)
            return 0.27 * (ends * (2 - ends)).squareRoot() * (1 + 0.35 * sin(9 * along - time * 2.6)) + 0.02
        }
    }

    private static func place(_ s: inout Stroke, time t: Double, now: SwarmBody, soon: SwarmBody) {
        guard t < lands else {
            s.strength = 0
            return
        }
        // What came in first sinks first.
        func down(at t: Double) -> Double {
            Swarm.eased((t - runs - pools * 0.5 - s.lag * (sinks + pools * 0.5) * 0.45) / (sinks * 0.5))
        }
        func point(_ body: SwarmBody, _ down: Double) -> SwarmPlace {
            let at = body.place(of: s.home)
            return SwarmPlace(x: Swarm.mix(at.x * unit, s.place.x, down), y: Swarm.mix(at.y * unit, s.place.y, down))
        }
        let sunk = down(at: t), at = point(now, sunk), next = point(soon, down(at: t + 0.03))
        let far = hypot(next.x - at.x, next.y - at.y)
        if far > 0.02 { (s.dx, s.dy) = ((next.x - at.x) / far, (next.y - at.y) / far) }
        (s.x, s.y) = (at.x, at.y)
        s.length = Swarm.mix(s.size, 1.6, sunk)
        s.strength = 1 - Swarm.eased((t - runs - pools - sinks * 0.72) / (sinks * 0.28))
        s.tint = now.turn(of: s.home) * (1 - sunk) > 0.25 + 0.6 * s.chance ? 2 : s.ownTint
    }
}
