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
    /// A sync pulls the level down for a while, and afterwards it comes back. This is longer than a sync
    /// takes: a fall over more time is battery used, not a dip.
    public static let dipSeconds = 20 * 60
    /// A ring in use has used up by then what a dip gives back, so a later rise is a charge. Both times are
    /// choices, not measured on a ring.
    public static let recoverySeconds = 6 * 3600
    /// The projection uses intervals whose midpoint is at most this old.
    public static let windowSeconds = 48 * 3600
    /// Fewer hours of valid intervals than this give no estimate: a sync reads the level twice, and one
    /// percent less a minute later is 60% an hour.
    public static let projectionMinHours = 3.0
    /// The projection warns at this level or below...
    public static let warnPercent = 25
    /// ...or with fewer than this many hours left.
    public static let warnHours = 12.0
    /// A reading older than this says nothing about the level now (`isLow`). A choice, not something measured.
    public static let lowMaxAgeSeconds = 12 * 3600
    /// The link logger's interval.
    public static let sampleMinutes = 5

    struct Interval {
        var midSeconds: Int     // seconds since 1970 of the naive clock
        var used: Int
        var hours: Double
    }

    /// A reading of a stretch: seconds since 1970 of the naive clock, and the level.
    private typealias Level = (seconds: Int, percent: Int)

    /// `_stretches`: the valid readings between two charges, as one list per stretch, without the readings
    /// of a sync's dip: a fall within `dipSeconds` that is back within `recoverySeconds`, at no more than the
    /// level before it. A rise that isn't such a recovery is a charge between two syncs. In a stretch the
    /// time goes up and the level never does.
    private static func stretches(_ readings: [BatteryReading]) -> [[Level]] {
        var out: [[Level]] = []
        var stretch: [Level] = []
        var lastCharge: Int?
        for r in Py.stableSorted(readings, by: \.second) {
            let t = Int(r.second.secondsSince1970)
            var valid: Int?
            if r.charging == true {
                lastCharge = t
            } else if let p = r.percent, p >= minPercent, lastCharge.map({ t - $0 >= afterChargeSeconds }) ?? true {
                valid = p
            }
            if let last = stretch.last, valid == nil || t == last.seconds {
                out.append(stretch)
                stretch = []
            }
            guard let percent = valid else { continue }
            if let low = stretch.last, percent > low.percent {
                if let before = stretch.lastIndex(where: { $0.percent >= percent }),
                   low.seconds - stretch[before].seconds <= dipSeconds, t - low.seconds <= recoverySeconds {
                    stretch.removeSubrange((before + 1)...)
                } else {
                    out.append(stretch)
                    stretch = []
                }
            }
            stretch.append((seconds: t, percent: percent))
        }
        if !stretch.isEmpty { out.append(stretch) }
        return out.map(settled)
    }

    /// `_settled`: a stretch without the fall of its last 20 minutes, which may be a dip that no later
    /// reading shows yet.
    private static func settled(_ stretch: [Level]) -> [Level] {
        guard let end = stretch.last?.seconds,
              let before = stretch.first(where: { end - $0.seconds <= dipSeconds })?.percent else { return stretch }
        return stretch.filter { $0.percent >= before }
    }

    /// `_intervals`: (midpoint, % used, hours) between the consecutive readings of each stretch.
    static func intervals(_ readings: [BatteryReading]) -> [Interval] {
        stretches(readings).flatMap { stretch in
            zip(stretch, stretch.dropFirst()).map { a, b in
                Interval(midSeconds: a.seconds + Py.floorDiv(b.seconds - a.seconds, 2), used: a.percent - b.percent,
                         hours: Double(b.seconds - a.seconds) / 3600)
            }
        }
    }

    /// The reading the projection and "Charge soon" go by: max(readings, key=time), the first of the latest
    /// when two sources stored one at the same second.
    static func newest(_ readings: [BatteryReading]) -> BatteryReading? {
        var last: BatteryReading?
        for r in readings where last == nil || r.second > last!.second { last = r }
        return last
    }

    /// `battery_stats.projection`: readings after `now` are left out, so a page for an earlier day
    /// does not use them. No rate and no time left before the intervals add up to `projectionMinHours`, or
    /// while the rate would be 0 and the latest reading is lower than the last one counted.
    public static func projection(_ readings: [BatteryReading], now: WallMinute) -> BatteryProjection {
        let nowSecond = WallSecond(minute: now)
        let known = readings.filter { $0.second <= nowSecond }
        let nowSeconds = now.minutesSince1970 * 60
        let recent = intervals(known).filter { nowSeconds - $0.midSeconds <= windowSeconds }
        let last = newest(known)
        let hours = Py.sum(recent.map(\.hours))
        // No estimate, but a low last reading still says "Charge soon".
        let none = BatteryProjection(ratePercentPerHour: nil, hoursLeft: nil, daysLeft: nil,
                                     warn: shouldWarn(last, hoursLeft: nil))
        guard Py.round(hours, 6) >= projectionMinHours, let lastPercent = last?.percent else { return none }
        let used = Py.sum(recent.map(\.used)).double
        let rate = Py.round(used / hours, 2)
        if rate == 0, let counted = stretches(known).last?.last, lastPercent < counted.percent { return none }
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

    /// Whether the ring should be charged before the next try, for the line after a sync that stopped early: `newest`, the newest
    /// reading of the ring in use, is at `warnPercent` or below, wasn't taken on the charger and is at most `lowMaxAgeSeconds` old.
    /// False without a level, and for a reading later than `now` (the phone's clock was set back since). The phone's own rule, not in
    /// `battery_stats.py`.
    public static func isLow(_ newest: BatteryReading?, now: WallSecond) -> Bool {
        guard let newest, let percent = newest.percent, newest.charging != true else { return false }
        let age = now.secondsSince1970 - newest.second.secondsSince1970
        return percent <= warnPercent && (0...Int64(lowMaxAgeSeconds)).contains(age)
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
