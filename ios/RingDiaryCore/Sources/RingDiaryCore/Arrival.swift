// RingDiaryCore: what flies into the first thing on Today at each time of day: starlings into the morning's Readiness,
// butterflies into the afternoon's steps, water into the evening's, fireflies into the night page's moon. Each plays once,
// and the number shows only once they are done. Plain rules, so all of it can be tested without a phone.
import Foundation

public enum Arrival: String, CaseIterable, Sendable {
    case starlings, butterflies, water, fireflies

    public init(_ moment: TodayMoment.Moment) {
        switch moment {
        case .morning: self = .starlings
        case .day: self = .butterflies
        case .evening: self = .water
        case .night: self = .fireflies
        }
    }

    /// A page may still be moving when its number comes, so they wait this long first: by then the view knows whether the
    /// number is in sight. In seconds.
    public static let settles = 0.1
    /// Words under a number that is out of sight wait this long for it, in seconds: whoever scrolls up to it sees them first.
    public static let wordsWait = 0.5

    /// How long the number (at night the moon) waits from when they know it, in seconds.
    public var lands: Double {
        switch self {
        case .starlings: Flock.Flight.number.lands
        case .butterflies: Butterflies.lands
        case .water: Water.lands
        case .fireflies: Fireflies.seconds
        }
    }

    /// When nothing moves any more.
    public var seconds: Double {
        switch self {
        case .starlings: Flock.Flight.number.seconds
        case .butterflies: Butterflies.seconds
        case .water: Water.seconds
        case .fireflies: Fireflies.seconds
        }
    }

    /// The last one that played ("2026-12-29 2"), in the app's settings. No list of days, and no count.
    public static let playedKey = "display.arrival-played"

    /// The day an arrival belongs to, at one moment of the clock: after midnight and until the wake-up time still the evening
    /// before, as for the tags. The page and the moment on it (`TodayMoment`) hold the same clock, so a night page that stays
    /// open past the wake-up time keeps its day. Nil while the page is another day's than the clock's.
    public static func day(page: String, clockDay: String, minuteOfDay: Int, wakeMinute: Int) -> String? {
        guard page == clockDay else { return nil }
        return TagComparison.tagDay(page: page, today: clockDay, minuteOfDay: minuteOfDay, wakeMinute: wakeMinute).day
    }

    /// The time since the last picture, cut so that every swarm flies all of it (`Swarm.longestGap`): the number shows by the
    /// clock, so after a picture that came late they have to be where the clock says. Of a very long time they fly the last six
    /// seconds: enough to get from anywhere to their places. The rest is the first piece, and only their clock goes on in it
    /// (`Swarm.missed`), for a day at the most.
    public static func pieces(of gap: Double) -> [Double] {
        guard gap.isFinite, gap > 0 else { return [] }
        let gap = min(gap, 86_400)
        let flown = min(gap, 6), whole = Int(flown / Swarm.longestGap)
        let rest = flown - Double(whole) * Swarm.longestGap
        return (gap > flown ? [gap - flown] : []) + [Double](repeating: Swarm.longestGap, count: whole) + (rest > 1e-9 ? [rest] : [])
    }

    /// What a page shows, and whether anyone sees it.
    public struct Moment: Equatable, Sendable {
        /// The day it belongs to, "2026-12-29" (`Arrival.day`).
        public var day: String
        public var part: TodayMoment.Moment
        /// The number is known. Always so on the night page, which has none.
        public var known: Bool
        /// Last night is still being read: the starlings are in the air already, and gather when the number comes.
        public var reading: Bool
        /// Neither Reduce Motion nor Low Power Mode is on.
        public var moves: Bool
        /// It is in sight, with nothing in front of it (App lock, another tab, a sheet).
        public var inSight: Bool

        public init(day: String, part: TodayMoment.Moment, known: Bool, reading: Bool = false, moves: Bool, inSight: Bool) {
            self.day = day
            self.part = part
            self.known = known
            self.reading = reading
            self.moves = moves
            self.inSight = inSight
        }

        /// What `playedKey` holds from the moment they gather.
        public var stamp: String { "\(day) \(TodayMoment.Moment.allCases.firstIndex(of: part) ?? 0)" }

        /// The number stays away until they have landed: from the page's first picture on, also while something is still in
        /// front of it. Never when nothing would play.
        public func waits(played: String) -> Bool {
            guard moves, !day.isEmpty, hasReason else { return false }
            let last = played.split(separator: " ")
            guard last.count == 2, let before = Int(last[1]) else { return true }
            // A day that comes again after a flight west has had its own (`CheckInFirst.noted`).
            guard CheckInFirst.noted(day, was: String(last[0])) == last[0] else { return true }
            return last[0] == day && before < TodayMoment.Moment.allCases.firstIndex(of: part) ?? 0
        }

        public func starts(played: String) -> Bool { inSight && waits(played: played) }

        /// Whether one that is in the air goes on. Out of sight it is over at once: whoever comes back sees the number.
        public func goesOn(since start: Moment) -> Bool {
            moves && inSight && day == start.day && part == start.part && hasReason
        }

        /// A number to fly into, or in the morning one that is on its way.
        private var hasReason: Bool { known || (reading && part == .morning) }
    }
}
