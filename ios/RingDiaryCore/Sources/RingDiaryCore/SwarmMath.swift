// RingDiaryCore: what the flock, the butterflies, the water and the fireflies share: chance that is the same on every
// phone, soft starts and ends, and the places a number is made of.
import Foundation

/// A place in a picture, from its middle; `y` grows downwards.
public struct SwarmPlace: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Without places that aren't numbers: nothing can fly there.
    static func real(_ places: [SwarmPlace]) -> [SwarmPlace] { places.filter { $0.x.isFinite && $0.y.isFinite } }

    /// Where something is drawn in a picture of one byte a pixel (0 clear, 255 full), row by row: a number, to be filled
    /// by a swarm. In pixels from its middle.
    public static func drawn(in picture: [UInt8], width: Int) -> [SwarmPlace] {
        guard width > 0, picture.count >= width else { return [] }
        let height = picture.count / width
        return (0..<width * height).compactMap { i in
            guard picture[i] >= 128 else { return nil }
            return SwarmPlace(x: Double(i % width) + 0.5 - Double(width) / 2, y: Double(i / width) + 0.5 - Double(height) / 2)
        }
    }

    /// The place for one of a swarm: spread evenly over all of them, however many there are of either. Not for an empty list.
    static func one(of places: [SwarmPlace], for i: Int) -> SwarmPlace {
        places[min(places.count - 1, Int((Double(i + 1) * 0.618_033_988_75).truncatingRemainder(dividingBy: 1) * Double(places.count)))]
    }
}

/// The same numbers on every phone, from one seed (SplitMix64).
struct Seeded {
    var state: UInt64

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
    }

    mutating func next(_ low: Double, _ high: Double) -> Double { low + (high - low) * next() }
}

enum Swarm {
    /// The longest gap between two pictures that is moved through. After a longer one (the app was away) all go on from
    /// where they were.
    static let longestGap = 0.25
    static let step = 1.0 / 60
    /// To make up for a picture that came late: a spring still follows such steps, and they take a third of the time.
    static let longStep = 1.0 / 20

    /// What a longer gap than that adds to a swarm's clock alone. What is due by then is due, and the others move on to it.
    static func missed(_ seconds: Double) -> Double { seconds.isFinite ? max(0, seconds - longestGap) : 0 }

    /// Cuts the time since the last picture into steps that a spring can follow.
    static func steps(_ seconds: Double, _ step: (Double) -> Void) {
        guard seconds.isFinite, seconds > 0 else { return }
        let long = seconds < longestGap ? Self.step : longStep
        var left = min(seconds, longestGap)
        while left > 1e-9 {
            let next = min(left, long)
            left -= next
            step(next)
        }
    }

    /// The side of a picture, also of one that has no size yet, or none that is a number.
    static func side(_ x: Double) -> Double { x.isFinite ? min(4_000, max(0, x)) : 0 }

    static func within(_ x: Double) -> Double { min(1, max(0, x)) }

    /// 0 to 1 with a soft start and end.
    static func eased(_ x: Double) -> Double {
        let x = within(x)
        return x * x * (3 - 2 * x)
    }

    /// 0 for a long time before 0, then the time itself, with a soft change from one to the other: `soft` seconds.
    static func after(_ x: Double, soft: Double) -> Double { x > 30 * soft ? x : soft * log(1 + exp(x / soft)) }

    static func mix(_ a: Double, _ b: Double, _ share: Double) -> Double { a + (b - a) * share }
}
