import Foundation

/// How long the day's heart rate was raised, for one line on the Activity card (docs/SCORES.md "Raised heart rate
/// and daily target"). It describes the readings and not their cause: a walk raises the heart rate, and so do
/// stairs, heat or excitement. Part of no score.
public struct RaisedHeartRate: Equatable, Sendable {
    /// Minutes at `raisedFrom` of the heart rate reserve and up, the high ones included.
    public let minutes: Int
    /// Minutes at `highFrom` and up.
    public let highMinutes: Int

    /// Where moderate and vigorous effort usually begin, as shares of the heart rate reserve.
    public static let raisedFrom = 0.40, highFrom = 0.60
    /// The fixed maximum: Raavu doesn't ask for an age.
    public static let maxHR = 185.0
    /// Readings typically further apart than this can't tell minutes from a single moment.
    public static let widestGap = 10

    public struct Reading: Equatable, Sendable {
        public let minuteOfDay: Int
        public let bpm: Double

        public init(minuteOfDay: Int, bpm: Double) {
            self.minuteOfDay = minuteOfDay
            self.bpm = bpm
        }
    }

    /// Nil when the readings are too few or too far apart, as with the ring's usual one every 30 minutes. A reading
    /// stands for the time until the next one, but never for longer than the day's typical gap, so an hour without
    /// the ring adds nothing.
    public static func compute(_ readings: [Reading], restingHR: Double) -> RaisedHeartRate? {
        guard restingHR.isFinite else { return nil }
        let day = readings.filter { $0.bpm.isFinite && (35...220).contains($0.bpm) && (0..<1440).contains($0.minuteOfDay) }
            .sorted { $0.minuteOfDay < $1.minuteOfDay }
        let toNext = zip(day, day.dropFirst()).map { $1.minuteOfDay - $0.minuteOfDay }
        let gaps = toNext.filter { $0 > 0 }.sorted()
        guard !gaps.isEmpty, gaps[gaps.count / 2] <= widestGap else { return nil }
        let typical = gaps[gaps.count / 2]
        let reserve = max(30, maxHR - restingHR)
        var raised = 0, high = 0
        for (reading, gap) in zip(day, toNext + [1440 - (day.last?.minuteOfDay ?? 0)]) {
            let share = (reading.bpm - restingHR) / reserve
            if share >= raisedFrom { raised += min(gap, typical) }
            if share >= highFrom { high += min(gap, typical) }
        }
        return RaisedHeartRate(minutes: raised, highMinutes: high)
    }

    /// "Heart rate raised for 38 m, high for 12 m of it." Nil without a raised minute: nothing to point out.
    public var line: String? {
        guard minutes > 0 else { return nil }
        let high = highMinutes > 0 ? ", high for \(DashboardWording.shortDuration(highMinutes)) of it" : ""
        return "Heart rate raised for \(DashboardWording.shortDuration(minutes))\(high)."
    }

    /// How the minutes are made, said where they are shown (App Store 1.4.1).
    public static let howMade = "The minutes are a rough estimate from the day's heart rate readings."
}
