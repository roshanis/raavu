// RingHealth: the log of the ring clock sets the phone made. Each entry is the wall second written to the
// ring's clock and the phone's UTC offset recorded with it, except at most one seed entry: 12:00:00 of the
// day of the last set from before the log existed (`ClockSetLog.seed`). Pure functions over the log's
// texts; the app keeps the texts in its own UserDefaults under `ClockSetLog.key`.
// Source of truth: docs/PROTOCOL.md §4 (the ring keeps a naive wall clock; history is relative to the
// wall time last written) and RingTime's `WallSecond`.
import RingTime

/// One clock set: the wall second the phone wrote to the ring (noon of its day for the seed entry), and the
/// phone's UTC offset recorded with it.
///
/// Text form: "YYYY-MM-DDTHH:MM:SS|-21600". Exactly:
/// - the wall second as 19 ASCII characters, a date that exists (0001-01-01 to 9999-12-31), hour 00 to 23,
///   minute and second 00 to 59 (the form `WallSecond.iso` writes);
/// - one "|";
/// - the offset in seconds: a sign, "+" or "-", always present, then 1 to 5 ASCII digits with no leading
///   zero; zero is "+0" ("-0" is refused);
/// - an offset from -64800 to +64800 (18 hours either way, the range Foundation's
///   `TimeZone(secondsFromGMT:)` takes). Any whole number of seconds in that range is taken.
/// Nothing before, between or after: no spaces, no line break, no other character.
public struct ClockSet: Hashable, Sendable {
    /// The largest offset, either way, in seconds.
    public static let maxOffset = 64800

    /// The wall second written to the ring's clock (noon of its day for the seed entry).
    public let wall: WallSecond
    /// The phone's UTC offset in seconds recorded with the set (negative west of Greenwich).
    public let secondsFromGMT: Int

    /// The real moment of the set, in seconds since 1970-01-01 00:00:00 UTC: the wall second read as UTC,
    /// less the offset.
    public var moment: Int64 { wall.secondsSince1970 - Int64(secondsFromGMT) }

    /// Nil when the offset is outside -64800...64800, so every value has a text that reads back.
    public init?(wall: WallSecond, secondsFromGMT: Int) {
        guard secondsFromGMT >= -ClockSet.maxOffset, secondsFromGMT <= ClockSet.maxOffset else { return nil }
        self.wall = wall
        self.secondsFromGMT = secondsFromGMT
    }

    /// Reads the text form above. Anything else gives nil.
    public init?(text: String) {
        let b = Array(text.utf8)
        // 19 for the wall second, 1 for "|", 1 for the sign, 1 to 5 digits.
        guard b.count >= 22, b.count <= 26, b[19] == 0x7C,
              let wall = WallSecond(iso: String(decoding: b[0..<19], as: UTF8.self)) else { return nil }
        let sign = b[20]
        guard sign == 0x2B || sign == 0x2D else { return nil }
        let digits = b[21...]
        guard digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        guard digits.count == 1 || digits.first != 0x30 else { return nil }   // no leading zero
        let magnitude = digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        guard !(sign == 0x2D && magnitude == 0) else { return nil }        // zero is "+0"
        self.init(wall: wall, secondsFromGMT: sign == 0x2D ? -magnitude : magnitude)
    }

    /// "YYYY-MM-DDTHH:MM:SS|-21600"; `ClockSet(text:)` reads it back to the same value.
    public var text: String {
        wall.iso + "|" + (secondsFromGMT < 0 ? "-" : "+") + String(secondsFromGMT.magnitude)
    }
}

/// The log of clock sets as the app stores it: an array of `ClockSet` texts, oldest first. A set that was
/// written but that the ring never answered (it may have taken it or not) is kept too, as its text with "?"
/// after it, until the answer settles it; one whose answer never comes stays. `parse` leaves those out, as an
/// older app does; `parseUnsure` gives them.
public enum ClockSetLog {
    /// The app's UserDefaults key for the log.
    public static let key = "ringsync.clock-sets"
    /// How many entries the log keeps: the newest 200.
    public static let keep = 200

    /// The log with `set` added at the end, then cut to its last `keep` entries. The texts already there
    /// keep their order and are not changed or checked (`parse` skips any that do not read).
    public static func appending(_ set: ClockSet, to texts: [String]) -> [String] {
        Array((texts + [set.text]).suffix(keep))
    }

    /// The entries that read as a `ClockSet`, in the log's order. Texts that do not read are dropped.
    public static func parse(_ texts: [String]) -> [ClockSet] {
        texts.compactMap { ClockSet(text: $0) }
    }

    /// The text of a set the ring may have taken.
    public static func unsureText(_ set: ClockSet) -> String { set.text + "?" }

    /// The sets the ring may have taken, in the log's order.
    public static func parseUnsure(_ texts: [String]) -> [ClockSet] {
        texts.compactMap { $0.hasSuffix("?") ? ClockSet(text: String($0.dropLast())) : nil }
    }

    /// How far back a ring's readings can go: its seven days, and one for a date off the phone's.
    public static let ringHoldsDays = 8

    /// A mark for a ring whose zone was not known until a clock set: "<" and the latest date it can have shown
    /// before that, as "<YYYY-MM-DD". An older app drops it, as `parse` does.
    public static func unknownText(through day: RingDay) -> String { "<" + day.iso }

    /// The days each mark covers: that date and the `ringHoldsDays` before it.
    public static func parseUnknown(_ texts: [String]) -> [ClosedRange<RingDay>] {
        texts.compactMap { text in
            guard text.hasPrefix("<"), let last = RingDay(iso: String(text.dropFirst())) else { return nil }
            return (last.adding(days: -ringHoldsDays) ?? last)...last
        }
    }

    /// The one entry made from the two keys the app kept before this log existed (the day of the last
    /// clock set as "YYYY-MM-DD", and the phone's UTC offset then): 12:00:00 of that day with that offset.
    /// Nil when either is missing, the day does not read, or the offset is out of range.
    public static func seed(lastSetDay: String?, lastSetOffset: Int?) -> ClockSet? {
        guard let text = lastSetDay, let offset = lastSetOffset, let day = RingDay(iso: text),
              let noon = WallMinute(day: day, hour: 12, minute: 0),
              let wall = WallSecond(minute: noon, second: 0) else { return nil }
        return ClockSet(wall: wall, secondsFromGMT: offset)
    }

    /// The log after one clock set: `entry` added at the end, as `appending` does. When the log is empty,
    /// the entry `seed` makes from the two older keys goes in first, but only when its real moment is before
    /// the entry's. A set with a new offset on the morning of the stored day would otherwise come before the
    /// noon seed in real time, and the old offset would then cover the time from noon to the next set.
    public static func recording(_ entry: ClockSet, to texts: [String], lastSetDay: String?,
                                 lastSetOffset: Int?) -> [String] {
        var log = texts
        if log.isEmpty, let first = ClockSetLog.seed(lastSetDay: lastSetDay, lastSetOffset: lastSetOffset),
           first.moment < entry.moment {
            log = appending(first, to: log)
        }
        return appending(entry, to: log)
    }
}
