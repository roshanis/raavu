// RingDiaryCore: the shower of sparkles over the Activity card on a day well past its step target
// (`DynamicDailyTarget.isWellPast`): when it plays, and where each sparkle is at any moment. Plain arithmetic, so
// every frame can be tested without a phone.
import Foundation

public enum SparkleShower {
    /// The one day it last played on ("2026-12-27"), in the app's settings. No list of days, and no count.
    public static let playedDayKey = "display.sparkle-shower-day"

    /// How long one shower takes, in seconds: every sparkle has landed or faded by then.
    public static let seconds = 2.5
    public static let count = 60

    /// A shower starts once its `Moment` has stayed the same this long, in seconds: the page that a sync brings can
    /// push the line out of sight in the same update, and the day's one shower would fall unseen.
    public static let settles = 0.3

    /// What the card shows at one moment, and whether anyone sees it.
    public struct Moment: Equatable, Sendable {
        /// The card's day, "2026-12-27".
        public var day: String
        public var isToday: Bool
        /// The small sparkle's line stands under the bar: never on a day the app says to take it easy (promise S12).
        public var wellPast: Bool
        public var reduceMotion: Bool
        /// The line is in sight, with nothing in front of it (App lock, another tab, a sheet).
        public var inSight: Bool
        /// The page holds all of the last sync. Part way through a sync it can lack the older days, and with them
        /// the advice to take it easy.
        public var complete: Bool

        public init(day: String, isToday: Bool, wellPast: Bool, reduceMotion: Bool, inSight: Bool, complete: Bool) {
            self.day = day
            self.isToday = isToday
            self.wellPast = wellPast
            self.reduceMotion = reduceMotion
            self.inSight = inSight
            self.complete = complete
        }

        private var allowed: Bool { wellPast && isToday && !reduceMotion && !day.isEmpty }

        /// Whether it starts now: once a day, when someone sees it. A day that comes again after a flight west has
        /// had its shower (`CheckInFirst.noted`).
        public func starts(playedDay: String) -> Bool {
            allowed && inSight && complete && CheckInFirst.noted(day, was: playedDay) != playedDay
        }

        /// Whether a shower that started on `playedDay` goes on. It ends at once when the page turns to another day,
        /// a sync brings advice to take it easy or a target that the steps aren't well past, or Reduce Motion is
        /// turned on.
        public func goesOn(playedDay: String) -> Bool { allowed && day == playedDay }
    }

    /// One sparkle at one moment. `x` and `y` are shares of the card's width and height (`y` 0 at the top).
    public struct Sparkle: Equatable, Sendable {
        /// 0 up to `count`, the same sparkle in every frame.
        public let number: Int
        public let x: Double
        public let y: Double
        /// Its width and height, in points.
        public let size: Double
        /// In degrees.
        public let turn: Double
        /// 0 to 1.
        public let opacity: Double
        /// 0 or 1: which of the card's two colours.
        public let tint: Int
    }

    /// The sparkles in the air `elapsed` seconds after the start: none before it, and none from `seconds` on. The
    /// same every time, so a picture and a test see what the phone shows.
    public static func sparkles(at elapsed: Double) -> [Sparkle] {
        guard elapsed.isFinite, elapsed >= 0, elapsed < seconds else { return [] }
        return (0..<count).compactMap { sparkle($0, at: elapsed) }
    }

    /// Numbers from 0 to 1 that spread evenly over the sparkles and look unordered: multiples of an irrational
    /// number, without their whole part.
    private static func spread(_ i: Int, _ irrational: Double) -> Double {
        (Double(i + 1) * irrational).truncatingRemainder(dividingBy: 1)
    }

    private static func sparkle(_ i: Int, at elapsed: Double) -> Sparkle? {
        let start = 0.9 * spread(i, 0.569_840_290_998)
        let life = 1.2 + 0.4 * spread(i, 0.414_213_562_373)
        let t = (elapsed - start) / life
        guard t >= 0, t < 1 else { return nil }
        let phase = spread(i, 0.732_050_807_569)
        let reach = 0.7 + 0.35 * spread(i, 0.236_067_977_500)
        let sway = 0.03 * sin(2 * .pi * (phase + t))
        let twinkle = 0.8 + 0.2 * sin(2 * .pi * (phase + 2 * t))
        return Sparkle(number: i,
                       x: 0.03 + 0.94 * spread(i, 0.754_877_666_247) + sway,
                       y: -0.04 + reach * (0.4 * t + 0.6 * t * t),
                       size: (9 + 11 * spread(i, 0.645_751_311_065)) * twinkle,
                       turn: 90 * phase + 60 * t,
                       opacity: min(1, t / 0.1) * min(1, (1 - t) / 0.35),
                       tint: i % 3 == 2 ? 1 : 0)
    }
}
