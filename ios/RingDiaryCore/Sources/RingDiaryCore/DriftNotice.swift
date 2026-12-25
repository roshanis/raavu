import Foundation

/// The optional notification for the early-warning nudge (#109 follow-up; the nudge itself is `BodyDrift` in
/// RingScores, rules in docs/SCORES.md "Early-warning nudge"). Off unless switched on in Ring tab > Settings. At most
/// one notification for each run of nights off the person's usual, and only at a waking hour. The words name
/// no reading, no number and no condition, so nothing personal shows on a locked screen.
public enum DriftNotice {
    public static let idPrefix = "drift-"
    /// The notification's category identifier: a tap opens Today, where the nudge's card is.
    public static let category = "drift-notice"
    /// The most nights the nudge counts (`BodyDrift.lookBackNights` in RingScores): a run that long may have
    /// begun earlier than its count says.
    public static let maxCountedNights = 14
    public static let title = "Raavu"
    /// Neutral on purpose: on a locked screen it says nothing about a change (Codex's review).
    public static let body = "Open the app to see your overnight summary."
    /// The switch in Ring tab > Settings and its footer.
    public static let switchLabel = "Early-warning notice"
    public static let footer =
        "One notification when at least two of your resting heart rate, HRV and skin temperature have been off "
        + "your own usual for 3 nights or more, at most once until your nights settle again. It says only \"Open "
        + "the app to see your overnight summary.\" Off unless you turn it on."
    /// No notification before the wake time or from this minute of the day on (21:00).
    public static let lastMinute = 21 * 60

    /// The notification's identifier for wake day `day` ("2026-12-13").
    public static func id(day: String) -> String { idPrefix + day }

    /// Only a count below the cap reveals the actual start. Once a later run is known,
    /// forget the previous run's receipt even if permission is denied or submission fails.
    public static func previousRunEnded(day: String, nights: Int?, lastNotifiedDay: String?) -> Bool {
        guard let nights, (3..<maxCountedNights).contains(nights),
              let today = IsoDay.days(day), let last = lastNotifiedDay.flatMap({ IsoDay.days($0) }) else {
            return false
        }
        return last < today - (nights - 1)
    }

    /// Whether to post the notification now. `day` is today's wake day, `nights` the nudge's nights in a row
    /// ending with last night (nil when there is no nudge), `lastNotifiedDay` the wake day of the last one sent,
    /// `minuteOfDay` the phone's local time and `wakeMinute` the wake time from Settings.
    public static func shouldNotify(on: Bool, day: String, nights: Int?, lastNotifiedDay: String?,
                                    minuteOfDay: Int, wakeMinute: Int, snapshotDay: String?) -> Bool {
        guard on, day == snapshotDay, IsoDay.days(day) != nil,
              let nights, (3...maxCountedNights).contains(nights) else { return false }
        guard minuteOfDay >= wakeMinute, minuteOfDay < lastMinute else { return false }
        guard lastNotifiedDay.flatMap({ IsoDay.days($0) }) != nil else { return true }
        return previousRunEnded(day: day, nights: nights, lastNotifiedDay: lastNotifiedDay)
    }

    /// One notice at a time, and the day is saved only once iOS has taken the notice. `begin` says whether to
    /// send now (false while another read's notice is still being handed to iOS); `finish` gives the day to save
    /// as the last one sent, or nil when iOS refused it, so the run can still get its notice at a later read.
    public struct Sending: Sendable, Equatable {
        public private(set) var inFlightDay: String?

        public init() {}

        public mutating func begin(day: String) -> Bool {
            guard inFlightDay == nil else { return false }
            inFlightDay = day
            return true
        }

        public mutating func finish(added: Bool) -> String? {
            defer { inFlightDay = nil }
            return added ? inFlightDay : nil
        }
    }
}
