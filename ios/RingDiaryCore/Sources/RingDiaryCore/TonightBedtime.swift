import Foundation

// TonightBedtime: the "Tonight's bedtime" line on the Last night card, under Sleep debt and regularity, on
// today's page only. It is the wake-up time chosen in Settings minus the sleep need that Sleep debt is
// measured against, rounded down to 5 minutes, so the night it leaves on the clock is never shorter than
// the need. Like every time in the app it is clock time: on the night the clocks go forward an hour, the
// night it leaves is an hour shorter, in the ring's record and in Sleep debt too (an hour longer when they
// go back). It is arithmetic on numbers the app already has, not advice. Sleep debt does not move it: long
// nights do not pay debt back (SleepBalance), so it adds no "payback". It is left out rather than point a
// different way from another bedtime line on the page (`line`). It is not part of any score, and the Mac's
// dashboard does not show it. Rules in docs/SCORES.md "Sleep debt and regularity".

public enum TonightBedtime {
    public static let title = "Tonight's bedtime"

    /// What the rest of today's page says about tonight's bedtime.
    public enum Advice: Equatable, Sendable {
        /// Nothing.
        case none
        /// An earlier night than last night: the morning note's "An earlier night tonight may help.", or a
        /// Sleep card held back by a short night, low REM or a late or irregular bedtime.
        case earlier
        /// The morning note's "Going to bed around your usual time tonight may help."
        case usualTime
    }

    /// Sleep debt of this many minutes or more is moderate or high, and its line says early nights help.
    public static let debtSaysEarlier = 120

    public struct Line: Equatable, Sendable {
        /// Minutes after midnight, 0 to 1439.
        public var minute: Int
        /// "23:50"
        public var value: String
        /// The line under it: the need and the wake-up time it is counted back from.
        public var caption: String

        public init(minute: Int, value: String, caption: String) {
            self.minute = minute
            self.value = value
            self.caption = caption
        }

        /// What VoiceOver reads after the title: the time, then the line.
        public var accessibilityValue: String { "\(value). \(caption)" }
    }

    /// The bedtime as minutes after midnight: `wakeMinute` minus `needMinutes`, across midnight when it
    /// has to be, rounded down to 5 minutes.
    public static func minute(wakeMinute: Int, needMinutes: Int) -> Int {
        let bed = ((wakeMinute - needMinutes) % 1440 + 1440) % 1440
        return bed - bed % 5
    }

    /// The line, or nil when it is not shown:
    /// - `wakeMinute` is nil: not today's page (the app passes the wake-up time from Settings only for today);
    /// - `debtMinutes` is nil: fewer than 4 of the last 7 nights, when Sleep debt above it says it needs more;
    /// - `bodySignals`: the day has the morning note's body-signals sentence, when the note leaves out its own
    ///   bedtime suggestion too;
    /// - `advice` is `.usualTime`: the note already speaks of tonight's bedtime, as the usual one;
    /// - another line says to go to bed earlier (`advice` is `.earlier`, or Sleep debt is moderate or high)
    ///   and the time is not earlier than last night's bedtime, `lastBedISO` (the start of last night's
    ///   sleep record, "2026-11-16T23:40"; with no record there is nothing to compare, and it shows).
    public static func line(wakeMinute: Int?, needMinutes: Int, debtMinutes: Int?, bodySignals: Bool,
                            advice: Advice, lastBedISO: String?) -> Line? {
        guard let wakeMinute, let debtMinutes, !bodySignals, advice != .usualTime,
              needMinutes > 0, needMinutes < 1440 else { return nil }
        let wake = (wakeMinute % 1440 + 1440) % 1440
        let bed = minute(wakeMinute: wake, needMinutes: needMinutes)
        if advice == .earlier || debtMinutes >= debtSaysEarlier, let last = clockMinute(lastBedISO) {
            // Both counted from noon, so 23:30 is earlier than 00:30.
            guard fromNoon(bed) < fromNoon(last) else { return nil }
        }
        let caption = "The \(DashboardWording.shortDuration(needMinutes)) sleep need, counted back from the "
            + "\(AutoSyncPolicy.clock(wake)) wake-up time in Ring tab > Settings."
        return Line(minute: bed, value: AutoSyncPolicy.clock(bed), caption: caption)
    }

    /// The minute of the day of a wall-clock time, "2026-11-16T23:40" is 1420, or nil.
    static func clockMinute(_ iso: String?) -> Int? {
        guard let hm = WallClock.clock(iso), let h = Int(hm.prefix(2)), let m = Int(hm.suffix(2)) else {
            return nil
        }
        return h * 60 + m
    }

    /// Minutes since the last noon: 12:00 is 0, 23:30 is 690 and 00:30 is 750.
    static func fromNoon(_ minute: Int) -> Int {
        ((minute - 720) % 1440 + 1440) % 1440
    }
}
