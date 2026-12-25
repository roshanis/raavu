//
// The Tree Ring picture (issue #88): up to a year of nights as the rings of a tree. One ring per night, the oldest in
// the middle. Its width is the night's sleep against the person's own middle night, its shade that morning's Readiness
// against their own middle score, and a stretch tagged Travel leaves a knot. Nothing here is a reading: the numbers
// that go in are turned into widths and shades relative to each other, so the picture holds no minutes and no score.
//
// The shape is worked out here, without UIKit, so that it can be tested; TreeRingPicture in the app draws it.
//

import Foundation

/// What the picture needs from one day.
public struct TreeNight: Equatable, Sendable {
    public var iso: String
    /// Minutes asleep in the night that ended on this day; nil without a night that has stages.
    public var asleep: Int?
    public var readiness: Int?
    /// The day before was tagged Travel: a day's tags go with the night after it.
    public var travel: Bool

    public init(iso: String, asleep: Int?, readiness: Int?, travel: Bool = false) {
        self.iso = iso
        self.asleep = asleep
        self.readiness = readiness
        self.travel = travel
    }
}

/// The rings in a circle of radius 1 around (0, 0).
public struct TreeRing: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public var x, y: Double
    }

    public struct Ring: Equatable, Sendable {
        /// How far out it ends, before the wobble: more than the ring before, 1 for the newest night.
        public var radius: Double
        /// Its share of the way from the middle to the bark.
        public var width: Double
        /// 0 is darkest (Readiness well below the person's middle score), 1 lightest.
        public var shade: Double
    }

    public struct Knot: Equatable, Sendable {
        public var radius: Double
        /// In radians.
        public var angle: Double
        public var size: Double
    }

    /// Fewer nights than this give no picture: a middle night needs some nights around it.
    public static let minimumNights = 14
    public static let maximumNights = 365
    static let maximumKnots = 6

    /// Oldest first.
    public let rings: [Ring]
    public let knots: [Knot]

    // MARK: From nights to rings

    /// Nil with fewer than `minimumNights` nights that have sleep stages. Only the last `maximumNights` are used.
    public init?(_ nights: [TreeNight]) {
        let travelled = Set(nights.filter(\.travel).compactMap { IsoDay.days($0.iso) })
        let slept = nights.filter { ($0.asleep ?? 0) > 0 }.sorted { $0.iso < $1.iso }.suffix(Self.maximumNights)
        guard slept.count >= Self.minimumNights else { return nil }
        let nights = Array(slept)
        let usualSleep = Double(max(1, UsualComparison.median(nights.compactMap(\.asleep))))
        let scores = nights.compactMap(\.readiness)
        let usualScore = scores.isEmpty ? 0 : Double(UsualComparison.median(scores))

        // A night 10 % longer than the middle one gets a ring 30 % wider, so ordinary differences can be seen.
        let widths = nights.map { night in
            min(2.1, max(0.35, 1 + 3 * (Double(night.asleep ?? 0) / usualSleep - 1)))
        }
        let total = widths.reduce(0, +)
        let core = nights.count < 60 ? 0.10 : 0.03
        var sum = 0.0
        rings = zip(nights, widths).map { night, width in
            sum += width
            let shade = night.readiness.map { min(1, max(0, 0.5 + (Double($0) - usualScore) / 40)) } ?? 0.5
            return Ring(radius: core + (1 - core) * sum / total, width: (1 - core) * width / total, shade: shade)
        }

        // Travel days next to each other are one knot, at the middle night of the stretch. A night without a ring in between
        // belongs to the trip only when its day is tagged Travel too.
        func isOneTrip(_ a: Int, _ b: Int) -> Bool {
            guard let from = IsoDay.days(nights[a].iso), let to = IsoDay.days(nights[b].iso), from < to else { return false }
            return (from...to).allSatisfy(travelled.contains)
        }
        var stretches: [ClosedRange<Int>] = []
        for i in nights.indices where nights[i].travel {
            if let last = stretches.last, last.upperBound == i - 1, isOneTrip(i - 1, i) {
                stretches[stretches.count - 1] = last.lowerBound...i
            } else {
                stretches.append(i...i)
            }
        }
        let longest = stretches.sorted { ($0.count, $0.lowerBound) > ($1.count, $1.lowerBound) }.prefix(Self.maximumKnots)
        let placed = rings
        knots = longest.sorted { $0.lowerBound < $1.lowerBound }.enumerated().map { n, stretch in
            let ring = placed[(stretch.lowerBound + stretch.upperBound) / 2]
            // The golden angle keeps any number of them apart. Near the middle a knot is smaller, near the bark too.
            let size = min(nights.count < 60 ? 0.05 : 0.036, ring.radius * 0.3, max(0.012, (1 - ring.radius) * 0.6))
            return Knot(radius: ring.radius, angle: (3.7 + 2.399963 * Double(n)).truncatingRemainder(dividingBy: 2 * .pi),
                        size: size)
        }
    }

    // MARK: From rings to lines

    /// How many slow waves make the outline of a ring uneven.
    private static let waves = 9
    private static let wobble = 0.045

    /// The outline of every ring, oldest first: closed lines of `points` points each. The same rings always give the
    /// same outlines. A wider ring pushes the ones outside it, and the lines bend around each knot.
    public func outlines(points: Int = 360) -> [[Point]] {
        var grain = Grain(), out: [[Point]] = []
        out.reserveCapacity(rings.count)
        for ring in rings {
            grain.grow()
            var line: [Point] = []
            line.reserveCapacity(points)
            for p in 0..<points {
                let angle: Double = 2 * .pi * Double(p) / Double(points)
                var r: Double = ring.radius * (1 + Self.wobble * grain.height(at: angle))
                for knot in knots {
                    let away: Double = abs(ring.radius - knot.radius) / knot.size
                    guard away < 12 else { continue }   // too far to bend by a visible amount
                    let turn: Double = atan2(sin(angle - knot.angle), cos(angle - knot.angle))
                    let along: Double = turn * knot.radius / (knot.size * 1.5)
                    let bend: Double = knot.size * 0.9 * exp(-along * along - away * 0.55)
                    r += ring.radius >= knot.radius ? bend : -bend
                }
                line.append(Point(x: cos(angle) * r, y: sin(angle) * r))
            }
            out.append(line)
        }
        return out
    }

    /// The uneven outline, changing a little from ring to ring.
    private struct Grain {
        var random = SeededRandom(state: 5)
        var phase: [Double] = [], height: [Double] = [], drift = [Double](repeating: 0, count: waves)

        init() {
            for k in 0..<waves {
                phase.append(random.next() * 2 * .pi)
                height.append((random.next() * 0.6 + 0.4) / pow(Double(k) + 1.3, 1.25))
            }
        }

        mutating func grow() {
            for k in 0..<waves {
                drift[k] += (random.next() - 0.5) * 0.035
                phase[k] += (random.next() - 0.5) * 0.012
            }
        }

        func height(at angle: Double) -> Double {
            var sum = 0.0
            for k in 0..<waves {
                let wave: Double = sin(Double(k + 1) * angle + phase[k])
                sum += (height[k] + drift[k] * 0.15) * wave
            }
            return sum
        }
    }

    /// SplitMix64: the same numbers in every run and on every phone.
    private struct SeededRandom {
        var state: UInt64

        /// From 0 up to 1.
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
        }
    }
}

/// The words around the picture.
public enum TreeRingWording {
    public static let title = "Your tree ring"
    public static let explanation = "One ring for every night with sleep stages, up to a year, with the oldest in the middle. "
        + "A wide ring is a night longer than your own middle night, a narrow one a shorter night. "
        + "A light ring is a morning with a Readiness above your middle score, a dark one below it. "
        + "Days in a row that you tagged Travel leave a knot, for the \(TreeRing.maximumKnots) longest trips at most."
    public static let privacy = "The picture has no numbers, dates or names in it. It is drawn on this phone and goes nowhere unless you share it."
    public static let open = "Show your tree ring"
    public static let share = "Share picture"
    public static let shareTall = "Share as wallpaper"
    public static let reading = "Drawing your nights…"
    public static let failed = "The picture couldn't be drawn. Try again in a moment."

    /// Before there are enough nights: "Your picture starts at 14 nights. You have 5."
    public static func early(_ nights: Int) -> String {
        "Your picture starts at \(TreeRing.minimumNights) nights. You have \(nights)."
    }

    /// What VoiceOver says for the picture.
    public static func spoken(_ tree: TreeRing) -> String {
        let knots = tree.knots.isEmpty ? "" : tree.knots.count == 1 ? " and one knot for travel" : " and \(tree.knots.count) knots for travel"
        return "A cut through a tree with \(tree.rings.count) rings, one for each night\(knots)."
    }
}
