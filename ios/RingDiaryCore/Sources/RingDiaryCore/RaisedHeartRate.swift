import Foundation

/// How long the day's heart rate was raised, for one line on the Activity card (docs/SCORES.md "Raised heart rate
/// and daily target"). It describes the readings and not their cause: a walk raises the heart rate, and so do
/// stairs, heat or excitement. Part of no score.
public struct RaisedHeartRate: Equatable, Sendable {
    /// Minutes at `raisedFrom` of the heart rate reserve and up, the high ones included.
    public let minutes: Int
    /// Minutes at `highFrom` and up.
    public let highMinutes: Int
    /// The minute of the day of the last reading: the minutes know nothing after it.
    public var lastMinute: Int? = nil

    /// Where moderate and vigorous effort usually begin, as shares of the heart rate reserve (docs/SCORES.md names the source).
    public static let raisedFrom = 0.40, highFrom = 0.60
    /// The same maximum for everyone, as Raavu doesn't ask for an age. A person's own can be higher or lower, so the
    /// minutes can be too few or too many.
    public static let maxHR = 185.0
    /// Readings typically further apart than this can't tell minutes from a single moment.
    public static let widestGap = 10
    /// The ring's shortest logging interval.
    static let shortestInterval = 5

    public struct Reading: Equatable, Sendable {
        public let minuteOfDay: Int
        public let bpm: Double

        public init(minuteOfDay: Int, bpm: Double) {
            self.minuteOfDay = minuteOfDay
            self.bpm = bpm
        }
    }

    /// Nil when the readings are too few or typically too far apart, as with the ring's usual one every 30 minutes.
    /// A reading stands for the time since the reading before it, but for no longer than the gap before that or the gap
    /// after it: one the ring missed makes a gap twice as wide. With neither to compare (gaps over `widestGap` don't count)
    /// it stands for `shortestInterval` at most. A gap over `widestGap` adds nothing, and so does time after the last reading.
    public static func compute(_ readings: [Reading], restingHR: Double) -> RaisedHeartRate? {
        guard restingHR.isFinite, restingHR > 0 else { return nil }
        var lowest: [Int: Double] = [:]   // one reading a minute, the lower of two
        for r in readings where r.bpm.isFinite && (35...220).contains(r.bpm) && (0..<1440).contains(r.minuteOfDay) {
            lowest[r.minuteOfDay] = min(r.bpm, lowest[r.minuteOfDay] ?? r.bpm)
        }
        let day = lowest.sorted { $0.key < $1.key }
        let gaps = zip(day, day.dropFirst()).map { $1.key - $0.key }   // gaps[i]: from day[i] to day[i + 1]
        guard !gaps.isEmpty, gaps.sorted()[(gaps.count - 1) / 2] <= widestGap else { return nil }
        let reserve = max(30, maxHR - restingHR)
        var raised = 0, high = 0
        for (i, sinceLast) in gaps.enumerated() where sinceLast <= widestGap {
            let beside = [i - 1, i + 1].filter(gaps.indices.contains).map { gaps[$0] }.filter { $0 <= widestGap }
            let minutes = min(sinceLast, beside.min() ?? shortestInterval)
            let share = (day[i + 1].value - restingHR) / reserve
            if share >= raisedFrom { raised += minutes }
            if share >= highFrom { high += minutes }
        }
        return RaisedHeartRate(minutes: raised, highMinutes: high, lastMinute: day.last?.key)
    }

    /// "Heart rate raised for 40 m, high for 20 m of it." Nil without a raised minute: nothing to point out.
    public var line: String? { line(soFar: false) }

    /// `soFar`: the day goes on, so the time of the last reading is named, as in "raised for 40 m by 09:55". A sync that
    /// reads only the steps makes the card's own "As of" newer than the heart rate.
    public func line(soFar: Bool) -> String? {
        guard minutes > 0 else { return nil }
        let until = (soFar ? lastMinute : nil).map { " by \(ClockText.minute($0))" } ?? ""
        let high = highMinutes > 0 ? ", high for \(DashboardWording.shortDuration(highMinutes)) of it" : ""
        return "Heart rate raised for \(DashboardWording.shortDuration(minutes))\(until)\(high)."
    }

    /// How the minutes are made, said where they are shown (App Store 1.4.1).
    public static let howMade = "The minutes are a rough estimate from the day's heart rate readings."
}
