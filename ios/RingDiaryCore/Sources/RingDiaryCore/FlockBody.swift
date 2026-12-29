// RingDiaryCore: the body of a loose flock of starlings at one moment (`Flock`). A real murmuration looks like one thing, with
// a clean edge: birds spread evenly over a sheet that bends, folds over itself and thins out, dark waves that run through it
// faster than it flies, and now and then a few birds that trail behind. So the birds have places in a body that follows its own
// head round a slow figure of eight, instead of deciding for themselves.
import Foundation

struct FlockBody: Sendable {
    /// A bird's place in the body, for good.
    struct Home: Sendable {
        /// 0 at the head, 1 at the tail.
        let along: Double
        /// -1 to 1, from one side to the other.
        let across: Double
        /// -1 to 1: a little ahead of its place or behind it, so that no rows are seen.
        let loose: Double
        /// One of the few that trail behind the others.
        let trails: Bool
        /// 0 at both ends of the body, 1 in the middle: there it moves the most.
        fileprivate let inside: Double
    }

    static func home(of bird: Int, _ random: inout Seeded) -> Home {
        // Evenly spread without rows: places left empty by chance would show as holes.
        let along = (0.5 + 0.754_877_666_2 * Double(bird + 1)).truncatingRemainder(dividingBy: 1)
        let across = 2 * (0.5 + 0.569_840_290_9 * Double(bird + 1)).truncatingRemainder(dividingBy: 1) - 1
        return Home(along: along, across: random.next() < 0.015 ? across * 1.25 : across, loose: random.next(-1, 1),
                    trails: random.next() < 0.11, inside: sin(.pi * along))
    }

    /// One place along the middle of the body: where it is, which way is sideways, which way it flies, and half its width.
    private struct Rib {
        var x = 0.0, y = 0.0, sideX = 0.0, sideY = 0.0, aheadX = 0.0, aheadY = 0.0, half = 0.0
    }

    /// Ribs from the head to the tail. The birds behind it have half as many more.
    private static let count = 48
    /// So many seconds after the head the tail comes by.
    private static let long = 2.9

    private let time: Double
    private let wide: Double
    private let ribs: [Rib]

    /// `wide`: the picture's width over its height, as `Flock` keeps it.
    init(time: Double, wide: Double) {
        self.time = time
        self.wide = wide
        var ribs = (0...(Self.count * 3 / 2)).map { i in
            let along = Double(i) / Double(Self.count), then = time - along * Self.long
            let here = Self.head(at: then, wide: wide), next = Self.head(at: then + 0.1, wide: wide)
            let x = next.x - here.x, y = next.y - here.y, length = max(hypot(x, y), 1e-9)
            return Rib(x: here.x, y: here.y, sideX: -y / length, sideY: x / length, aheadX: x / length, aheadY: y / length,
                       half: along <= 1 ? Self.half(along, at: time) : 0)
        }
        // In a sharp bend the ribs would cross at once: they turn a little at a time.
        for _ in 0..<2 {
            for i in 1..<(ribs.count - 1) {
                ribs[i].sideX = (ribs[i - 1].sideX + 2 * ribs[i].sideX + ribs[i + 1].sideX) / 4
                ribs[i].sideY = (ribs[i - 1].sideY + 2 * ribs[i].sideY + ribs[i + 1].sideY) / 4
            }
        }
        self.ribs = ribs
    }

    /// A figure of eight that is never quite the same.
    private static func head(at time: Double, wide: Double) -> (x: Double, y: Double) {
        let q = time * 0.56 + 0.9
        return ((0.66 * sin(q) + 0.05 * sin(q * 2.7)) * wide,
                0.3 * sin(2 * q + 0.7 * sin(q * 0.31) + 0.5) + 0.08 * sin(q * 0.73))
    }

    /// Round at the head, thin at the tail, with a waist that wanders along it.
    private static func half(_ along: Double, at time: Double) -> Double {
        let head = min(1, along / 0.3), tail = Swarm.within((along - 0.3) / 0.7)
        let round = (1 - (1 - head) * (1 - head)).squareRoot(), thin = pow(1 - tail, 0.8)
        let waist = 1 + 0.42 * sin(2 * .pi * along * 1.05 - time * 1.25 + 0.4)
        return 0.39 * round * (0.12 + 0.88 * thin) * waist + 0.015
    }

    func place(of home: Home) -> (x: Double, y: Double) {
        // Folds: slow waves that cross the body bunch the birds up in dark bands and leave thin air between them.
        let one = 5.2 * home.along + 2.1 * home.across - time * 2.4, two = 3.4 * home.across - 6.3 * home.along - time * 1.3 + 1
        let across = home.across + 0.16 * sin(two) + 0.064 * sin(one * 2 + 1) + 0.35 * home.inside * sin(3.1 * home.along - 0.9 * time)
        let along: Double, half: Double?
        if home.trails {
            // Right behind the tail, or a little farther back, in a group that gets longer and shorter.
            along = 1 + 0.09 * sin(time * 0.7 + 1) + home.along * (0.26 + 0.1 * sin(time * 1.1))
            half = 0.15 * pow(sin(.pi * pow(0.04 + 0.92 * home.along, 0.7)), 0.7) * (1 + 0.35 * sin(5 * home.along - 1.9 * time))
        } else {
            along = Swarm.within(home.along + 0.068 * home.inside * sin(one * 1.5))
            half = nil
        }
        let at = along * Double(Self.count), i = min(ribs.count - 2, max(0, Int(at))), share = at - Double(i)
        let a = ribs[i], b = ribs[i + 1]
        let side = across * (half ?? Swarm.mix(a.half, b.half, share)), ahead = home.loose * 0.05
        let x = Swarm.mix(a.x, b.x, share) + Swarm.mix(a.sideX, b.sideX, share) * side + Swarm.mix(a.aheadX, b.aheadX, share) * ahead
        let y = Swarm.mix(a.y, b.y, share) + Swarm.mix(a.sideY, b.sideY, share) * side + Swarm.mix(a.aheadY, b.aheadY, share) * ahead
        return (Self.kept(x, inside: 0.97 * wide), Self.kept(y, inside: 0.95))
    }

    /// 0 to 1: how much of its wing a bird shows. One bird after the other turns, faster than the flock flies: that is the dark
    /// wave.
    func turn(of home: Home) -> Double {
        let wave = 0.5 + 0.5 * sin(2 * .pi * (home.along * 1.25 + home.across * 0.22) - time * 4.2)
        return wave * wave * wave * wave
    }

    /// Unchanged in the middle, and never past `edge`: no bird flies over the words above or below the picture.
    private static func kept(_ x: Double, inside edge: Double) -> Double {
        let free = edge * 0.7, over = abs(x) - free
        guard over > 0 else { return x }
        return (x < 0 ? -1 : 1) * (free + (edge - free) * tanh(over / (edge - free)))
    }
}
