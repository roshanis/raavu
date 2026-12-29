// RingDiaryCore: the body of a swarm at one moment. Real starlings in the air look like one thing with a clean edge: birds
// spread evenly over a sheet that bends, folds over itself and thins out, waves that run through it faster than it flies, and
// now and then a few that trail behind. So each of a swarm has its place in a body that follows its own head, instead of
// deciding for itself. The starlings, the butterflies, the water and the fireflies each have their own way, length and speed.
import Foundation

struct SwarmBody: Sendable {
    /// A place in the body, for good.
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

    /// `trail`: how many trail behind the others, 0 to 1.
    static func home(of one: Int, trail: Double, _ random: inout Seeded) -> Home {
        // Evenly spread without rows: places left empty by chance would show as holes.
        let along = (0.5 + 0.754_877_666_2 * Double(one + 1)).truncatingRemainder(dividingBy: 1)
        let across = 2 * (0.5 + 0.569_840_290_9 * Double(one + 1)).truncatingRemainder(dividingBy: 1) - 1
        return Home(along: along, across: random.next() < 0.015 ? across * 1.25 : across, loose: random.next(-1, 1),
                    trails: random.next() < trail, inside: sin(.pi * along))
    }

    /// One place along the middle of the body: where it is, which way is sideways, which way it flies, and half its width.
    private struct Rib {
        var x = 0.0, y = 0.0, sideX = 0.0, sideY = 0.0, aheadX = 0.0, aheadY = 0.0, half = 0.0
    }

    /// Ribs from the head to the tail. Those that trail behind it have half as many more.
    private static let count = 48

    /// The body's own clock, for what runs through it.
    private let time: Double
    private let folds: Double
    private let edge: SwarmPlace
    private let ribs: [Rib]

    /// `head`: where the head is at any time, in units of half the picture's height; the rest comes the same way after it, the
    /// tail `long` seconds later. `half`: half the width, by the place along the body. `pace`: how fast waves run through it,
    /// against the starlings'. `folds`: how deep they are. `edge`: nobody gets past it.
    init(time: Double, long: Double, pace: Double = 1, folds: Double = 1, edge: SwarmPlace, head: (Double) -> SwarmPlace,
         half: (Double) -> Double) {
        self.time = time * pace
        self.folds = folds
        self.edge = edge
        var ribs = (0...(Self.count * 3 / 2)).map { i in
            let along = Double(i) / Double(Self.count), then = time - along * long
            let here = head(then), next = head(then + 0.1)
            let x = next.x - here.x, y = next.y - here.y, length = max(hypot(x, y), 1e-9)
            return Rib(x: here.x, y: here.y, sideX: -y / length, sideY: x / length, aheadX: x / length, aheadY: y / length,
                       half: along <= 1 ? half(along) : 0)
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

    /// Round at the head, thin at the tail, with a waist that wanders along it. 1 is the widest without the waist.
    static func round(_ along: Double, waist time: Double) -> Double {
        let head = min(1, along / 0.3), tail = Swarm.within((along - 0.3) / 0.7)
        let round = (1 - (1 - head) * (1 - head)).squareRoot(), thin = pow(1 - tail, 0.8)
        return round * (0.12 + 0.88 * thin) * (1 + 0.42 * sin(2 * .pi * along * 1.05 - time * 1.25 + 0.4))
    }

    func place(of home: Home) -> SwarmPlace {
        // Folds: slow waves that cross the body bunch them up in dense bands and leave thin air between them.
        let one = 5.2 * home.along + 2.1 * home.across - time * 2.4, two = 3.4 * home.across - 6.3 * home.along - time * 1.3 + 1
        let across = home.across + folds
            * (0.16 * sin(two) + 0.064 * sin(one * 2 + 1) + 0.35 * home.inside * sin(3.1 * home.along - 0.9 * time))
        let along: Double, half: Double?
        if home.trails {
            // Right behind the tail, or a little farther back, in a group that gets longer and shorter.
            along = 1 + 0.09 * sin(time * 0.7 + 1) + home.along * (0.26 + 0.1 * sin(time * 1.1))
            half = 0.15 * pow(sin(.pi * pow(0.04 + 0.92 * home.along, 0.7)), 0.7) * (1 + 0.35 * sin(5 * home.along - 1.9 * time))
        } else {
            along = Swarm.within(home.along + folds * 0.068 * home.inside * sin(one * 1.5))
            half = nil
        }
        let at = along * Double(Self.count), i = min(ribs.count - 2, max(0, Int(at))), share = at - Double(i)
        let a = ribs[i], b = ribs[i + 1]
        let side = across * (half ?? Swarm.mix(a.half, b.half, share)), ahead = home.loose * 0.05
        let x = Swarm.mix(a.x, b.x, share) + Swarm.mix(a.sideX, b.sideX, share) * side + Swarm.mix(a.aheadX, b.aheadX, share) * ahead
        let y = Swarm.mix(a.y, b.y, share) + Swarm.mix(a.sideY, b.sideY, share) * side + Swarm.mix(a.aheadY, b.aheadY, share) * ahead
        return SwarmPlace(x: Self.kept(x, inside: edge.x), y: Self.kept(y, inside: edge.y))
    }

    /// 0 to 1: how far one has turned. One after the other turns, faster than the swarm flies: that is the wave that is seen.
    func turn(of home: Home) -> Double {
        let wave = 0.5 + 0.5 * sin(2 * .pi * (home.along * 1.25 + home.across * 0.22) - time * 4.2)
        return wave * wave * wave * wave
    }

    /// Unchanged in the middle, and never past `edge`: nothing flies over the words above or below the picture.
    private static func kept(_ x: Double, inside edge: Double) -> Double {
        let free = edge * 0.7, over = abs(x) - free
        guard over > 0 else { return x }
        return (x < 0 ? -1 : 1) * (free + (edge - free) * tanh(over / (edge - free)))
    }
}
