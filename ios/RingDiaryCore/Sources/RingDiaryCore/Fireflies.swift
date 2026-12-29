// RingDiaryCore: a swarm of fireflies that rises out of the dark, wanders and gathers into a thin moon. Then they go out one
// by one, and the night page is as dark and still as it was.
import Foundation

public struct Fireflies: Sendable {
    public struct Firefly: Sendable {
        /// Points from the middle of the moon.
        public fileprivate(set) var x: Double
        public fileprivate(set) var y: Double
        /// Points a second.
        public fileprivate(set) var vx = 0.0
        public fileprivate(set) var vy = 0.0
        /// 0 to 1.
        public fileprivate(set) var light = 0.0
        /// One of the few with a glow around it.
        public let bright: Bool

        fileprivate let home: SwarmPlace, place: SwarmPlace
        fileprivate let a: Double, b: Double, pace: Double, lag: Double, pull: Double
        /// When it wakes and in which order it goes out; how often it lights up, and from when.
        fileprivate let wake: Double, out: Double, every: Double, from: Double
    }

    static let flies = 5.0, gathers = 4.5, stays = 9.0, fades = 14.0
    /// All dark, in seconds after the start.
    public static let seconds = flies + gathers + stays + fades
    static let bright = 46

    public private(set) var all: [Firefly]
    private var time = 0.0
    private let width: Double
    private let height: Double

    /// `width` and `height`: the picture's, in points. `moon`: half the moon's height.
    public init(width: Double, height: Double, moon: Double, count: Int = 720, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        let width = Swarm.side(width), height = Swarm.side(height), moon = Swarm.side(moon)
        (self.width, self.height) = (width, height)
        all = (0..<max(0, count)).map { i in
            Firefly(x: random.next(-0.47, 0.47) * width, y: random.next(0.28, 0.47) * height, bright: i < Self.bright,
                    home: SwarmPlace(x: random.next(-1, 1), y: random.next(-1, 1)), place: Self.inTheMoon(moon, &random),
                    a: random.next(0, 2 * .pi), b: random.next(0, 2 * .pi), pace: random.next(0.7, 1.3), lag: random.next(),
                    pull: random.next(1.6, 3.4), wake: random.next(0, 3.5), out: random.next(), every: random.next(2.6, 5.2),
                    from: random.next(0, 6))
        }
    }

    /// In the round moon, outside a second circle set to one side.
    private static func inTheMoon(_ size: Double, _ random: inout Seeded) -> SwarmPlace {
        for _ in 0..<200 {
            let x = random.next(-1, 1), y = random.next(-1, 1)
            if x * x + y * y <= 1, (x - 0.42) * (x - 0.42) + (y + 0.2) * (y + 0.2) >= 0.86 {
                return SwarmPlace(x: x * size, y: y * size)
            }
        }
        return SwarmPlace(x: -0.7 * size, y: 0.3 * size)
    }

    /// The next picture, `seconds` after the last one.
    public mutating func fly(_ seconds: Double) {
        Swarm.steps(seconds) { step in
            time += step
            let time = time, width = width, height = height
            all.withUnsafeMutableBufferPointer { all in
                for i in all.indices { Self.advance(&all[i], by: step, time: time, width: width, height: height) }
            }
        }
    }

    private static func advance(_ f: inout Firefly, by dt: Double, time t: Double, width: Double, height: Double) {
        let q = t * f.pace, turn = 0.5 * sin(t * 0.17), up = Swarm.eased((t - f.wake) / 4.5), tall = height / 416
        var x = sin(t * 0.23) * width * 0.06 + (f.home.x * cos(turn) - f.home.y * sin(turn)) * width * 0.34
        x += sin(q * 0.5 + f.a) * 22 + sin(q * 1.3 + f.b) * 6
        let cloud = 30 + sin(t * 0.31) * 16 + (f.home.y * cos(turn) + f.home.x * sin(turn)) * 74 + sin(f.home.x * 2.4 + t * 0.45) * 20
        var y = Swarm.mix(height * 0.44, cloud * tall, up)
        y += (sin(q * 0.7 + f.b) * 14 + sin(q * 1.7 + f.a) * 4) * tall
        let near = Swarm.eased((t - flies - f.lag * gathers * 0.55) / (gathers * 0.45))
        x = Swarm.mix(x, f.place.x + sin(q * 0.6 + f.a) * 1.2, near)
        y = Swarm.mix(y, f.place.y + cos(q * 0.5 + f.b) * 1.2, near)
        let dx = x - f.x, dy = y - f.y, side = 0.35 * (1 - near)
        let pull = f.pull * (1 + near), rest = 2 * pull.squareRoot() * 0.85
        f.vx += (pull * (dx - dy * side) - rest * f.vx) * dt
        f.vy += (pull * (dy + dx * side) - rest * f.vy) * dt
        f.x += f.vx * dt
        f.y += f.vy * dt

        let phase = ((t + f.from) / f.every).truncatingRemainder(dividingBy: 1)
        let pulse = Swarm.eased(phase < 0.25 ? phase / 0.25 : 1 - (phase - 0.25) / 0.75)
        let awake = Swarm.eased((t - f.wake) / 1.5)
        let on = 1 - Swarm.eased((t - flies - gathers - stays - f.out * fades * 0.85) / (fades * 0.15))
        f.light = min(1, awake * on * ((0.22 + 0.78 * pulse) * (1 - 0.25 * near) + 0.3 * near))
    }
}
