// RingScores: battery drain, the "time left" projection and link hours.
// Source of truth: battery_stats.py (docs/ACCURACY.md, "Battery"). Pure functions.
import RingTime

/// One battery reading: when, the level in percent (nil when unknown) and whether it was charging
/// (nil when unknown). The time is kept to the second, as `battery_stats.py` reads it: rows recovered
/// from early logs carry seconds, every other row is at second 0. Lengths of time, the order of
/// readings, the 30 minutes after a charge and "not after now" go by the second; the minute the app
/// shows is `time`.
public struct BatteryReading: Equatable, Sendable {
    public var second: WallSecond
    public var percent: Int?
    public var charging: Bool?

    /// The minute of `second`.
    public var time: WallMinute { second.minute }

    public init(second: WallSecond, percent: Int?, charging: Bool?) {
        self.second = second
        self.percent = percent
        self.charging = charging
    }

    /// A reading at second 0 of `time`.
    public init(time: WallMinute, percent: Int?, charging: Bool?) {
        self.init(second: WallSecond(minute: time), percent: percent, charging: charging)
    }
}

/// `battery_stats.projection`: battery used per hour over the last 48 hours and the time left.
public struct BatteryProjection: Equatable, Sendable {
    public var ratePercentPerHour: Double?
    public var hoursLeft: Double?
    public var daysLeft: Double?
    /// "Charge soon": the latest reading is 25% or less, or under 12 hours are left
    /// (`BatteryStats.shouldWarn`). A full ring at 4.7% an hour (21 hours left) does not warn.
    public var warn: Bool

    public init(ratePercentPerHour: Double?, hoursLeft: Double?, daysLeft: Double?, warn: Bool) {
        self.ratePercentPerHour = ratePercentPerHour
        self.hoursLeft = hoursLeft
        self.daysLeft = daysLeft
        self.warn = warn
    }

    public static let unavailable = BatteryProjection(ratePercentPerHour: nil, hoursLeft: nil, daysLeft: nil, warn: false)
}

public enum BatteryStats {
    /// Readings under this level are left out (the gauge is unreliable near empty).
    public static let minPercent = 10
    /// A pair starting this soon after a charging reading is left out.
    public static let afterChargeSeconds = 30 * 60
    /// The projection uses intervals whose midpoint is at most this old.
    public static let windowSeconds = 48 * 3600
    /// Fewer hours of valid intervals than this give no estimate: a sync reads the level twice, and one
    /// percent less a minute later is 60% an hour.
    public static let projectionMinHours = 3.0
    /// The projection warns at this level or below...
    public static let warnPercent = 25
    /// ...or with fewer than this many hours left.
    public static let warnHours = 12.0
    /// The link logger's interval.
    public static let sampleMinutes = 5

    struct Interval {
        var midSeconds: Int     // seconds since 1970 of the naive clock
        var used: Int
        var hours: Double
    }

    /// `_intervals`: (midpoint, % used, hours) between valid consecutive readings.
    static func intervals(_ readings: [BatteryReading]) -> [Interval] {
        var out: [Interval] = []
        var lastCharge: Int?
        let rs = Py.stableSorted(readings, by: \.second)
        guard rs.count >= 2 else { return out }
        for k in 0..<(rs.count - 1) {
            let a = rs[k], b = rs[k + 1]
            let c0 = a.charging == true, c1 = b.charging == true
            let t0 = Int(a.second.secondsSince1970), t1 = Int(b.second.secondsSince1970)
            if c0 { lastCharge = t0 }
            guard !c0, !c1, let p0 = a.percent, let p1 = b.percent, p0 >= minPercent, p1 >= minPercent else { continue }
            if let lc = lastCharge, t0 - lc < afterChargeSeconds { continue }
            let hours = Double(t1 - t0) / 3600
            if hours <= 0 || p1 > p0 { continue }
            out.append(Interval(midSeconds: t0 + Py.floorDiv(t1 - t0, 2), used: p0 - p1, hours: hours))
        }
        return out
    }

    /// The reading the projection and "Charge soon" go by: max(readings, key=time), the first of the latest
    /// when two sources stored one at the same second.
    static func newest(_ readings: [BatteryReading]) -> BatteryReading? {
        var last: BatteryReading?
        for r in readings where last == nil || r.second > last!.second { last = r }
        return last
    }

    /// `battery_stats.projection`: readings after `now` are left out, so a page for an earlier day
    /// does not use them. No rate and no time left before the intervals add up to `projectionMinHours`.
    public static func projection(_ readings: [BatteryReading], now: WallMinute) -> BatteryProjection {
        let nowSecond = WallSecond(minute: now)
        let known = readings.filter { $0.second <= nowSecond }
        let nowSeconds = now.minutesSince1970 * 60
        let recent = intervals(known).filter { nowSeconds - $0.midSeconds <= windowSeconds }
        let last = newest(known)
        let hours = Py.sum(recent.map(\.hours))
        guard Py.round(hours, 6) >= projectionMinHours, let lastPercent = last?.percent else {
            // No estimate, but a low last reading still says "Charge soon".
            return BatteryProjection(ratePercentPerHour: nil, hoursLeft: nil, daysLeft: nil,
                                     warn: shouldWarn(last, hoursLeft: nil))
        }
        let used = Py.sum(recent.map(\.used)).double
        let rate = Py.round(used / hours, 2)
        let left: Double? = rate > 0 ? Py.round(Double(lastPercent) / rate, 1) : nil
        return BatteryProjection(ratePercentPerHour: rate, hoursLeft: left,
                                 daysLeft: left.map { Py.round($0 / 24, 1) },
                                 warn: shouldWarn(last, hoursLeft: left))
    }

    /// `battery_stats.should_warn`: "Charge soon" when the latest reading is at `warnPercent` or below,
    /// or fewer than `warnHours` are left. False without a reading.
    public static func shouldWarn(_ last: BatteryReading?, hoursLeft: Double?) -> Bool {
        guard let percent = last?.percent else { return false }
        return percent <= warnPercent || (hoursLeft.map { $0 < warnHours } ?? false)
    }

    /// `battery_stats.level_label`: "unknown", "very low" (5% or less) or "55%".
    public static func levelLabel(_ percent: Int?) -> String {
        guard let percent else { return "unknown" }
        return percent <= 5 ? "very low" : "\(percent)%"
    }

    /// `battery_stats.link_hours_per_day`: link samples every five minutes (1 linked, 0 not, nil
    /// unknown and counted neither way) to hours linked per day, in day order.
    public static func linkHoursPerDay(_ samples: [(time: WallMinute, linked: Int?)]) -> [(day: RingDay, hours: Double)] {
        var hours: [RingDay: Double] = [:]
        let step = Double(sampleMinutes) / 60
        for s in samples {
            let d = s.time.ringDay
            if hours[d] == nil { hours[d] = 0.0 }
            if s.linked == 1 { hours[d]! += step }
        }
        return hours.keys.sorted().map { (day: $0, hours: Py.round(hours[$0]!, 2)) }
    }
}
