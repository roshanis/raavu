// RingDiaryCore: when the starlings rise from the step bar on a day well past its step target
// (`DynamicDailyTarget.isWellPast`). Where each bird is comes from `Flock`.
import Foundation

public enum StepBirds {
    /// The one day they last flew on ("2026-12-27"), in the app's settings. No list of days, and no count. The name is from
    /// 0.7.2, when sparkles fell instead: they had their turn on that day.
    public static let playedDayKey = "display.sparkle-shower-day"

    public static let flight = Flock.Flight.steps
    public static let count = 2_400

    /// They rise once their `Moment` has stayed the same this long, in seconds: the page that a sync brings can push the
    /// line out of sight in the same update, and the day's one flight would go unseen.
    public static let settles = 0.3

    /// What the card shows at one moment, and whether anyone sees it.
    public struct Moment: Equatable, Sendable {
        /// The card's day, "2026-12-27".
        public var day: String
        public var isToday: Bool
        /// The line "Well past the day's target" stands under the bar: never on a day the app says to take it easy (promise S12).
        public var wellPast: Bool
        /// Neither Reduce Motion nor Low Power Mode is on.
        public var moves: Bool
        /// The line is in sight, with nothing in front of it (App lock, another tab, a sheet).
        public var inSight: Bool
        /// The page holds all of the last sync. Part way through a sync it can lack the older days, and with them
        /// the advice to take it easy.
        public var complete: Bool

        public init(day: String, isToday: Bool, wellPast: Bool, moves: Bool, inSight: Bool, complete: Bool) {
            self.day = day
            self.isToday = isToday
            self.wellPast = wellPast
            self.moves = moves
            self.inSight = inSight
            self.complete = complete
        }

        private var allowed: Bool { wellPast && isToday && moves && !day.isEmpty }

        /// Whether they rise now: once a day, when someone sees it. A day that comes again after a trip west has had
        /// its flight (`CheckInFirst.noted`).
        public func starts(playedDay: String) -> Bool {
            allowed && inSight && complete && CheckInFirst.noted(day, was: playedDay) != playedDay
        }

        /// Whether a flight that started on `playedDay` goes on. Scrolled away or covered it is only not drawn (`SwarmView`),
        /// and its time runs on. It ends at once when the page turns to another day,
        /// a sync brings advice to take it easy or a target that the steps aren't well past, or Reduce Motion or
        /// Low Power Mode is turned on.
        public func goesOn(playedDay: String) -> Bool { allowed && day == playedDay }
    }
}
