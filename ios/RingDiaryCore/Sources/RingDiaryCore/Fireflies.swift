// RingDiaryCore: a swarm of fireflies that rises out of the dark as one long body, which slowly bends and folds while waves of
// light run through it, and gathers into a thin moon. Then they go out one by one, and the night page is as dark and still as it
// was.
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

        fileprivate let home: SwarmBody.Home, place: SwarmPlace
        fileprivate let a: Double, b: Double, pace: Double, lag: Double, pull: Double
        /// In which order it goes out; how often it lights up in the moon, and from when.
        fileprivate let out: Double, every: Double, from: Double
    }

    static let flies = 5.0, gathers = 4.5, stays = 9.0, fades = 14.0
    /// All dark, in seconds after the start.
    public static let seconds = flies + gathers + stays + fades
    static let bright = 44

    public private(set) var all: [Firefly]
    private var time = 0.0
    private let width: Double
    private let height: Double

    /// `width` and `height`: the picture's, in points. `moon`: half the moon's height.
    public init(width: Double, height: Double, moon: Double, count: Int = 1_800, seed: UInt64 = 7) {
        var random = Seeded(state: seed)
        let width = Swarm.side(width), height = Swarm.side(height), moon = Swarm.side(moon)
        (self.width, self.height) = (width, height)
        let now = Self.body(at: 0, width: width, height: height)
        all = (0..<max(0, count)).map { i in
            let home = SwarmBody.home(of: i, trail: 0.09, &random), at = now.place(of: home)
            return Firefly(x: at.x * height / 2, y: at.y * height / 2, bright: i < Self.bright, home: home,
                           place: Self.inTheMoon(moon, &random), a: random.next(0, 2 * .pi), b: random.next(0, 2 * .pi),
                           pace: random.next(0.7, 1.3), lag: 0.6 * home.along + 0.4 * random.next(), pull: random.next(2.2, 4.2),
                           out: random.next(), every: random.next(2.6, 5.2), from: random.next(0, 6))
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
        time += Swarm.missed(seconds)
        Swarm.steps(seconds) { step in
            time += step
            let time = time, unit = height / 2
            // Once all of them are in the moon there is no body to work out.
            let body = time < Self.flies + Self.gathers + 0.1 ? Self.body(at: time, width: width, height: height) : nil
            all.withUnsafeMutableBufferPointer { all in
                for i in all.indices { Self.advance(&all[i], by: step, time: time, body: body, unit: unit) }
            }
        }
    }

    /// Up out of the dark below the picture, then slowly from side to side.
    private static func body(at time: Double, width: Double, height: Double) -> SwarmBody {
        let half = height > 0 ? min(2, max(0.6, width / height)) : 1
        return SwarmBody(time: time, long: 4.2, pace: 0.55, edge: SwarmPlace(x: 0.97 * half, y: .infinity)) { then in
            let q = then * 0.42 - 0.9, low = 1 - Swarm.eased((then + 1.6) / 4)
            return SwarmPlace(x: (0.62 * sin(q) + 0.05 * sin(q * 2.7)) * half, y: 0.34 * sin(2 * q + 0.6) - 0.05 + 1.7 * low)
        } half: { along in 0.36 * SwarmBody.round(along, waist: time * 0.55) + 0.02 }
    }

    private static func advance(_ f: inout Firefly, by dt: Double, time t: Double, body: SwarmBody?, unit: Double) {
        let q = t * f.pace, near = Swarm.eased((t - flies - f.lag * gathers * 0.55) / (gathers * 0.45))
        var x = f.place.x + sin(q * 0.6 + f.a) * 1.2, y = f.place.y + cos(q * 0.5 + f.b) * 1.2, wave = 0.0
        if let body {
            let at = body.place(of: f.home)
            x = Swarm.mix(at.x * unit + sin(q * 1.3 + f.b) * 1.5, x, near)
            y = Swarm.mix(at.y * unit + sin(q * 1.7 + f.a) * 1.5, y, near)
            wave = body.turn(of: f.home)
        }
        let dx = x - f.x, dy = y - f.y, loose = Swarm.within(1 - near * 6), side = 0.35 * (1 - near) * (1 - loose)
        let pull = Swarm.mix(f.pull * (1 + near), 24, loose), rest = 2 * pull.squareRoot() * Swarm.mix(0.85, 1, loose)
        f.vx += (pull * (dx - dy * side) - rest * f.vx) * dt
        f.vy += (pull * (dy + dx * side) - rest * f.vy) * dt
        f.x += f.vx * dt
        f.y += f.vy * dt

        let phase = ((t + f.from) / f.every).truncatingRemainder(dividingBy: 1)
        let pulse = Swarm.eased(phase < 0.25 ? phase / 0.25 : 1 - (phase - 0.25) / 0.75)
        let on = 1 - Swarm.eased((t - flies - gathers - stays - f.out * fades * 0.85) / (fades * 0.15))
        // In the air waves of light run through them; in the moon each lights up by itself.
        let air = 0.2 + 0.1 * pulse + 0.7 * wave, moon = 0.52 + 0.5 * pulse
        // Dark at the foot of the picture, where words stand. Each lights up at a height of its own, so that the swarm comes out
        // of the dark and not out of an edge.
        let high = Swarm.eased((0.82 - 0.5 * f.out - f.y / max(1, unit)) / 0.18)
        f.light = min(1, on * Swarm.eased(t / 1.5) * Swarm.mix(air * high, moon, near))
    }
}
