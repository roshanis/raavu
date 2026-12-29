// RingDiaryCore: water in short strokes. It runs in from the left, pools where a number will stand and sinks into the
// number's own strokes. The number shows only once the water is gone.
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
        /// 0 to 2.
        public let tint: Int

        fileprivate var flows = false
        fileprivate let place: SwarmPlace
        fileprivate let around: Double, out: Double, lane: Double, order: Double, lag: Double, pace: Double, size: Double
    }

    /// It runs in, pools and sinks. In seconds.
    static let runs = 2.2, pools = 1.2, sinks = 1.6
    public static let lands = runs + pools + sinks
    public static let seconds = lands + 0.1

    public private(set) var strokes: [Stroke]
    private var time = 0.0
    private let width: Double

    /// `places`: what the number is made of, from its middle (`SwarmPlace.drawn`). `width`: the picture's.
    public init(places: [SwarmPlace], width: Double, count: Int = 1_500, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        self.width = max(120, Swarm.side(width))
        strokes = places.isEmpty ? [] : (0..<max(0, count)).map { i in
            let band = Int(random.next(0, 11))
            return Stroke(tint: band % 3 == 1 ? 1 : i % 6 == 0 ? 2 : 0, place: .one(of: places, for: i),
                          around: random.next(0, 2 * .pi), out: random.next().squareRoot(),
                          lane: (Double(band) + random.next(0.3, 0.7)) / 11 * 2 - 1, order: random.next(),
                          lag: random.next(), pace: random.next(0.85, 1.15), size: random.next(4, 8.5))
        }
    }

    /// The next picture, `seconds` after the last one.
    public mutating func flow(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        time += min(seconds, Swarm.longestGap)
        let time = time, width = width
        strokes.withUnsafeMutableBufferPointer { strokes in
            for i in strokes.indices { Self.place(&strokes[i], time: time, width: width) }
        }
    }

    private static func place(_ s: inout Stroke, time t: Double, width: Double) {
        let age = t - s.order * runs
        guard age >= 0, t < lands else {
            s.strength = 0
            return
        }
        let wide = width * 0.36, tall = 36.0, left = -width / 2 - 30
        // Along its lane from the left edge: the bed winds, and comes level where the pool is.
        let run = left + age * width * 0.65 * s.pace, along = min(run, width / 2)
        let level = Swarm.within((along - left) / (-wide - left))
        let bed = (1 - Swarm.eased(level)) * 40 * sin((along + width / 2) * 0.02 + 1.2) + s.lane * Swarm.mix(20, tall, level)
            + sin(along * 0.045 - t * 3.2 + s.lane * 2) * 3.4
        // Then round in the pool, and down into the number.
        let turn = s.around + age * 1.25 * s.pace, poolX = cos(turn) * s.out * wide
        let poolY = sin(turn) * s.out * tall + sin(poolX * 0.045 - t * 3) * 2.6
        let arrived = Swarm.eased((run + wide * 0.82 - s.out * wide * 0.9 + 40) / 110)
        let down = Swarm.eased((t - runs - pools - s.lag * sinks * 0.4) / (sinks * 0.45))
        let x = Swarm.mix(Swarm.mix(run, poolX, arrived), s.place.x, down)
        let y = Swarm.mix(Swarm.mix(bed, poolY, arrived), s.place.y, down)
        let far = hypot(x - s.x, y - s.y)
        if s.flows, far > 0.02 { (s.dx, s.dy) = ((x - s.x) / far, (y - s.y) / far) }
        (s.x, s.y, s.flows) = (x, y, true)
        s.length = Swarm.mix(s.size, 1.6, down)
        s.strength = Swarm.within(age * 5) * (1 - Swarm.eased((t - runs - pools - sinks * 0.72) / (sinks * 0.28)))
    }
}
