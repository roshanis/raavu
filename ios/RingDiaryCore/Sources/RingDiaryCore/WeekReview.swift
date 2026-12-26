import Foundation

// The weekly summary: the last full Monday-to-Sunday week against the 4 weeks before it. Pure rules on
// plain values, so they are tested on Linux without RingKit. It is not part of any score and changes
// none. Rules: docs/SCORES.md "Weekly summary". The words: WeekReviewWording.

/// One day as the weekly summary reads it, in plain values (RingDiaryCore does not depend on RingKit).
public struct WeekDay: Equatable, Sendable {
    public var iso: String                 // "2026-11-09"
    public var hasData: Bool
    public var sleep: Int?
    public var sleepOwnHours: Bool         // Sleep's timing was scored against the person's own usual hours
    public var sleepWithFixedHours: Int?   // the same night's Sleep score with fixed hours
    public var sleepCouldBe: ClosedRange<Int>? // and all it could be with the person's own, until those are known
    public var readiness: Int?
    public var readinessCalibrating: Bool
    public var readinessLearning: Bool     // either normal range was .learning that day
    public var readinessParts: Set<String> // what counted in Readiness, and how
    public var activity: Int?
    public var steps: Int?
    public var restingHR: Double?
    public var hrvNight: Double?
    public var nightMinutes: Int?          // the sleep record, start to end
    public var nightStartMinute: Int?      // minute of the day the night started
    public var nightEndMinute: Int?        // minute of the day it ended
    public var stageMinutes: [String: Int] // per stage name

    public init(iso: String, hasData: Bool, sleep: Int? = nil, sleepOwnHours: Bool = false,
                sleepWithFixedHours: Int? = nil, sleepCouldBe: ClosedRange<Int>? = nil, readiness: Int? = nil,
                readinessCalibrating: Bool = false, readinessLearning: Bool = false,
                readinessParts: Set<String> = [], activity: Int? = nil,
                steps: Int? = nil, restingHR: Double? = nil, hrvNight: Double? = nil, nightMinutes: Int? = nil,
                nightStartMinute: Int? = nil, nightEndMinute: Int? = nil, stageMinutes: [String: Int] = [:]) {
        self.iso = iso
        self.hasData = hasData
        self.sleep = sleep
        self.sleepOwnHours = sleepOwnHours
        self.sleepWithFixedHours = sleepWithFixedHours
        self.sleepCouldBe = sleepCouldBe
        self.readiness = readiness
        self.readinessCalibrating = readinessCalibrating
        self.readinessLearning = readinessLearning
        self.readinessParts = readinessParts
        self.activity = activity
        self.steps = steps
        self.restingHR = restingHR
        self.hrvNight = hrvNight
        self.nightMinutes = nightMinutes
        self.nightStartMinute = nightStartMinute
        self.nightEndMinute = nightEndMinute
        self.stageMinutes = stageMinutes
    }
}

/// One number of the summary: last week's shown value, the 4 weeks before, and how they compare.
public struct WeekFact: Equatable, Sendable {
    public enum Direction: Equatable, Sendable { case higher, lower, same }
    public var week: Int?          // shown value (score, minutes, bpm, ms, steps to 100)
    public var weekCount: Int      // days or nights that counted in the week
    public var before: Int?        // shown value of the 4 weeks before
    public var beforeCount: Int    // days or nights that counted before
    public var limit: Int?         // the "about the same" limit, when both values exist
    public var direction: Direction?   // nil unless both values exist
    public var difference: Int?        // abs(week - before) when both exist
    /// Readiness and Sleep only: a difference that is not there between days scored alike, so it is not named
    /// (`direction` and `difference` are nil).
    public var unlike = false
}

/// A day of the week and its Readiness, for the highest and lowest.
public struct WeekExtreme: Equatable, Sendable {
    public var iso: String
    public var value: Int
}

public struct WeekReview: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case readiness, sleep, activity, asleep, restingHR, hrv, steps
    }
    public var weekStart: String
    public var weekEnd: String
    public var daysWithData: Int
    public var facts: [Kind: WeekFact]
    public var readinessLeftOut: Int        // days with a score left out (calibrating or learning)
    public var regularity: Int?             // from SleepBalance at weekEnd, as given to `compute`
    public var regularityNights: Int        // as given to `compute`
    public var bedtimeMinute: Int?
    public var wakeTimeMinute: Int?
    public var goalDays: Int?
    public var highestReadiness: WeekExtreme?
    public var lowestReadiness: WeekExtreme?
    public var enoughDays: Bool { daysWithData >= Self.minWeekDays }

    public static let weekDays = 7
    public static let windowDays = 35
    public static let minWeekDays = 4
    public static let minBeforeDays = 14
    public static let shortestNight = 180
    public static let longestNight = 960
    public static let noiseFactor = 2.0
    public static let scoreFloor = 3
    public static let asleepFloor = 20
    public static let restingHRFloor = 2
    public static let hrvFloor = 3
    public static let stepsFloorMin = 100
    public static let stepsFloorShare = 10      // percent of the earlier value
    public static let stepsRounding = 100
    public static let stepGoal = 10_000         // the same as DashboardWording.stepGoal

    /// The stages that make up time asleep, the same sum as Last night's "time asleep".
    static let asleepStages = ["light", "deep", "rem"]

    // MARK: days and weeks

    /// The last Sunday before `today` ("2026-11-16" -> "2026-11-15"): Monday gives yesterday and Sunday
    /// gives 7 days ago. Nil for a text that is not a day, or when that Sunday would be before the year 1.
    public static func weekEnd(today: String) -> String? {
        guard let t = IsoDay.days(today) else { return nil }
        return IsoDay.iso(t - (IsoDay.weekday(days: t) + 1))
    }

    /// The day 6 days before `weekEnd` (the week's Monday when `weekEnd` is a Sunday), or nil for a text
    /// that is not a day or a result before the year 1.
    public static func weekStart(weekEnd: String) -> String? {
        guard let e = IsoDay.days(weekEnd) else { return nil }
        return IsoDay.iso(e - (weekDays - 1))
    }

    // MARK: "about the same"

    /// The limit under which the two shown numbers are "about the same": the larger of the kind's floor
    /// and `noiseFactor` x the sample standard deviation of `beforeValues` x sqrt(1/weekCount + 1/n),
    /// where n is the number of `beforeValues`, rounded up (for steps, up to a multiple of 100). `before` is
    /// the shown value of the 4 weeks before; the steps floor is `stepsFloorShare` percent of it
    /// (whole steps, rounded down) when that is more than `stepsFloorMin`.
    public static func limit(kind: Kind, before: Int, beforeValues: [Double], weekCount: Int) -> Int {
        let floor: Int
        switch kind {
        case .readiness, .sleep, .activity: floor = scoreFloor
        case .asleep: floor = asleepFloor
        case .restingHR: floor = restingHRFloor
        case .hrv: floor = hrvFloor
        case .steps: floor = max(stepsFloorMin, before * stepsFloorShare / 100)
        }
        guard weekCount > 0, !beforeValues.isEmpty else { return floor }
        let noise = noiseFactor * sampleSD(beforeValues)
            * (1 / Double(weekCount) + 1 / Double(beforeValues.count)).squareRoot()
        let allowance = kind == .steps
            ? wholeNumber((noise / Double(stepsRounding)).rounded(.up)) * stepsRounding
            : wholeNumber(noise.rounded(.up))
        return max(floor, allowance)
    }

    // MARK: the summary

    /// Works out the week that ends on `weekEnd`: what counts, the averages, and the comparison with the
    /// 4 weeks before. It does not pick the week (`weekEnd(today:)` does) and does not decide when the
    /// week is ready (`isSettled`). `days` may be in any order and may skip days without data. An entry
    /// whose `iso` is not a valid day is ignored, and so is a day outside the 35. A day listed twice is
    /// read once, from its first entry. `regularity` and `regularityNights` are passed in and kept as given.
    public static func compute(weekEnd: String, days: [WeekDay], regularity: Int?,
                               regularityNights: Int) -> WeekReview {
        var review = WeekReview(weekStart: weekStart(weekEnd: weekEnd) ?? "", weekEnd: weekEnd, daysWithData: 0,
                                facts: [:], readinessLeftOut: 0, regularity: regularity,
                                regularityNights: regularityNights, bedtimeMinute: nil, wakeTimeMinute: nil,
                                goalDays: nil, highestReadiness: nil, lowestReadiness: nil)
        // Each day by how many days it lies before the week end: 0 to 6 the week, 7 to 34 the 4 weeks before.
        var byBack: [Int: WeekDay] = [:]
        if let end = IsoDay.days(weekEnd) {
            for d in days {
                guard let n = IsoDay.days(d.iso) else { continue }
                let back = end - n
                guard back >= 0, back < windowDays, byBack[back] == nil else { continue }
                byBack[back] = d
            }
        }
        let week = (0..<weekDays).compactMap { byBack[$0] }
        let before = (weekDays..<windowDays).compactMap { byBack[$0] }

        review.daysWithData = week.filter(\.hasData).count
        for kind in Kind.allCases {
            review.facts[kind] = fact(kind, week: week.compactMap { value(kind, $0) },
                                      before: before.compactMap { value(kind, $0) })
        }
        for (kind, holds) in [(Kind.readiness, holdsBetweenLikeDays), (.sleep, holdsWithOneWayOfScoring)] {
            guard let shown = review.facts[kind], !holds(shown, week, before) else { continue }
            review.facts[kind]?.direction = nil
            review.facts[kind]?.difference = nil
            review.facts[kind]?.unlike = true
        }
        review.readinessLeftOut = week.filter {
            $0.readiness != nil && ($0.readinessCalibrating || $0.readinessLearning)
        }.count

        // Usual bedtime and wake time: the middle of the valid nights, bedtimes counted from 12:00 and
        // wake times from 18:00, so midnight does not split them.
        let nights = week.filter { isValidNight($0) && $0.nightStartMinute != nil && $0.nightEndMinute != nil }
        if nights.count >= minWeekDays {
            review.bedtimeMinute = middleClock(nights.map { $0.nightStartMinute! }, anchor: 720)
            review.wakeTimeMinute = middleClock(nights.map { $0.nightEndMinute! }, anchor: 1080)
        }

        if review.facts[.steps]?.week != nil {
            review.goalDays = week.filter { ($0.steps ?? 0) >= stepGoal }.count
        }

        // Highest and lowest Readiness among the days that count; a tie goes to the earlier day.
        let ready = week.compactMap { d in value(.readiness, d).map { WeekExtreme(iso: d.iso, value: wholeNumber($0)) } }
            .sorted { $0.iso < $1.iso }
        if ready.count >= minWeekDays {
            var high = ready[0], low = ready[0]
            for e in ready.dropFirst() {
                if e.value > high.value { high = e }
                if e.value < low.value { low = e }
            }
            if high.value > low.value {
                review.highestReadiness = high
                review.lowestReadiness = low
            }
        }
        return review
    }

    /// One fact from the unrounded values that counted in the week and in the 4 weeks before.
    static func fact(_ kind: Kind, week w: [Double], before b: [Double]) -> WeekFact {
        let shownWeek = w.count >= minWeekDays ? shown(kind, mean(w)) : nil
        let shownBefore = b.count >= minBeforeDays ? shown(kind, mean(b)) : nil
        var out = WeekFact(week: shownWeek, weekCount: w.count, before: shownBefore, beforeCount: b.count,
                           limit: nil, direction: nil, difference: nil)
        if let wv = shownWeek, let bv = shownBefore {
            let l = limit(kind: kind, before: bv, beforeValues: b, weekCount: w.count)
            let d = wv - bv
            out.limit = l
            out.difference = abs(d)
            out.direction = abs(d) < l ? .same : (d > 0 ? .higher : .lower)
        }
        return out
    }

    /// Whether Readiness moved the same way, and at least half as much, between days with the same parts: a score without last night's sleep can be
    /// 12 points higher for the same night. The parts are those of most of the week's days, and both sides need as many
    /// of those days as an average needs.
    static func holdsBetweenLikeDays(_ shown: WeekFact, week: [WeekDay], before: [WeekDay]) -> Bool {
        guard let direction = shown.direction else { return true }
        let week = week.filter { value(.readiness, $0) != nil }, before = before.filter { value(.readiness, $0) != nil }
        // At least 4 of 7 days, so no other parts can have as many. The person's own sleep hours and temperature swing
        // (`ScoreBasis`) aren't asked for: they are mostly known after 14 nights, before the ranges that every day here
        // has. Sleep times that settle only later can still give a difference (issue 210).
        let counts = Dictionary(grouping: week, by: \.readinessParts).mapValues(\.count)
        guard let parts = counts.first(where: { $0.value >= minWeekDays })?.key else { return false }
        if (week + before).allSatisfy({ $0.readinessParts == parts }) { return true }
        func values(_ days: [WeekDay]) -> [Double] { days.filter { $0.readinessParts == parts }.compactMap { value(.readiness, $0) } }
        return shows(direction, shown.difference ?? 0, in: fact(.readiness, week: values(week), before: values(before)))
    }

    /// The same for Sleep, where fixed hours and the person's own can score the same night differently (issue 234). When
    /// some of these nights had one and some the other, the difference has to show with one way of scoring for all of them.
    static func holdsWithOneWayOfScoring(_ shown: WeekFact, week: [WeekDay], before: [WeekDay]) -> Bool {
        guard let direction = shown.direction, let difference = shown.difference else { return true }
        let nights = (week + before).filter { value(.sleep, $0) != nil }
        guard Set(nights.map(\.sleepOwnHours)).count > 1 else { return true }
        func scored(_ inWeek: (WeekDay) -> Double?, _ earlier: (WeekDay) -> Double?) -> WeekFact {
            fact(.sleep, week: week.compactMap(inWeek), before: before.compactMap(earlier))
        }
        func fixed(_ day: WeekDay) -> Double? { day.sleepWithFixedHours.map(Double.init) }
        func own(_ day: WeekDay) -> Double? { day.sleepOwnHours ? value(.sleep, day) : nil }
        let allFixed = scored(fixed, fixed)
        if shows(direction, difference, in: allFixed) { return true }

        // Or with the own hours for all nights, whatever those that had fixed ones could have scored: `gap` puts the week
        // at its lowest and the 4 weeks before at their highest, or the other way round.
        func atEnd(_ lowest: Bool) -> (WeekDay) -> Double? {
            { day in
                guard value(.sleep, day) != nil else { return nil }
                let could = day.sleepCouldBe ?? 0...100
                return own(day) ?? Double(lowest ? could.lowerBound : could.upperBound)
            }
        }
        func gap(weekLowest: Bool) -> WeekFact { scored(atEnd(weekLowest), atEnd(!weekLowest)) }
        // The limit moves with the scores, so "about the same" at both ends doesn't prove it in between. Under the lowest
        // limit there is, it does.
        if direction == .same { return [true, false].allSatisfy { (gap(weekLowest: $0).difference ?? scoreFloor) < scoreFloor } }

        // One way for all nights can shrink a real difference until it is too small to name. Half of it has to be left.
        let isHigher = direction == .higher
        func halfIsLeft(_ fair: WeekFact) -> Bool {
            guard let now = fair.week, let then = fair.before else { return false }
            return 2 * (isHigher ? now - then : then - now) >= difference
        }
        if halfIsLeft(gap(weekLowest: isHigher)) { return true }
        // With fixed hours the nights with the own hours have to show it by themselves too.
        return halfIsLeft(allFixed) && shows(direction, difference, in: scored(own, own))
    }

    /// Whether `fair`, made from days scored alike, moved the same way and at least half as much.
    private static func shows(_ direction: WeekFact.Direction, _ difference: Int, in fair: WeekFact) -> Bool {
        fair.direction == direction && (direction == .same || 2 * (fair.difference ?? 0) >= difference)
    }

    /// The value a day or night gives `kind`, or nil when it does not count.
    static func value(_ kind: Kind, _ d: WeekDay) -> Double? {
        switch kind {
        case .readiness:
            guard let r = d.readiness, !d.readinessCalibrating, !d.readinessLearning else { return nil }
            return Double(r)
        case .sleep:
            return d.sleep.map(Double.init)
        case .activity:
            // Only on a day whose steps count: 0 steps means the ring was not worn.
            guard let a = d.activity, let s = d.steps, s > 0 else { return nil }
            return Double(a)
        case .asleep:
            guard isValidNight(d) else { return nil }
            let asleep = asleepStages.reduce(0) { $0 + (d.stageMinutes[$1] ?? 0) }
            return asleep > 0 ? Double(asleep) : nil
        case .restingHR:
            guard let v = d.restingHR, v.isFinite, v > 0 else { return nil }
            return v
        case .hrv:
            guard let v = d.hrvNight, v.isFinite, v > 0 else { return nil }
            return v
        case .steps:
            guard let s = d.steps, s > 0 else { return nil }
            return Double(s)
        }
    }

    /// A sleep record from `shortestNight` to `longestNight` minutes long, both ends included.
    static func isValidNight(_ d: WeekDay) -> Bool {
        guard let m = d.nightMinutes else { return false }
        return m >= shortestNight && m <= longestNight
    }

    /// The shown value of a mean: whole numbers, steps to the nearest `stepsRounding`.
    static func shown(_ kind: Kind, _ mean: Double) -> Int {
        kind == .steps ? roundHalfAway(mean / Double(stepsRounding)) * stepsRounding : roundHalfAway(mean)
    }

    /// The middle of `minutes` (minutes of the day) counted from `anchor`: the lower of the two middle
    /// values for an even count, as sleep balance's median. Back as a minute of the day.
    static func middleClock(_ minutes: [Int], anchor: Int) -> Int {
        let from = minutes.map { (($0 - anchor) % 1440 + 1440) % 1440 }.sorted()
        return (from[(from.count - 1) / 2] + anchor) % 1440
    }

    // MARK: when the week is ready

    /// Whether the week that ends on `weekEnd` is ready: a complete full pull at or after 00:00 on the
    /// day after the week end, or the day-before steps read in whole on that day, or a stored settled
    /// week end on or after this one. 00:00 is in `calendar`'s time zone.
    public static func isSettled(weekEnd: String, lastFullSync: Date?, yesterdaysStepsReadAt: Date?,
                                 settledWeekEnd: String?, calendar: Calendar) -> Bool {
        guard let end = IsoDay.days(weekEnd) else { return false }
        if let stored = settledWeekEnd, let s = IsoDay.days(stored), s >= end { return true }
        guard let next = IsoDay.startOfDay(end + 1, calendar: calendar),
              let after = IsoDay.startOfDay(end + 2, calendar: calendar) else { return false }
        if let full = lastFullSync, full >= next { return true }
        if let read = yesterdaysStepsReadAt, read >= next, read < after { return true }
        return false
    }
}

// MARK: helpers

extension WeekReview {
    /// The nearest whole number, an exact half away from zero (72.5 -> 73), as the app rounds every
    /// shown number (`DashboardWording.number`).
    static func roundHalfAway(_ x: Double) -> Int {
        wholeNumber(x.rounded(.toNearestOrAwayFromZero))
    }

    /// `x` as an Int without trapping, for a corrupt or absurd value: 0 when `x` is not finite, otherwise
    /// `x` held to plus or minus 1e15, its fraction dropped. WeekReview turns every Double into an Int here.
    static func wholeNumber(_ x: Double) -> Int {
        guard x.isFinite else { return 0 }
        return Int(min(max(x, -1e15), 1e15))
    }

    /// The plain mean; 0 for no values.
    static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    /// The sample standard deviation (divided by n - 1); 0 for fewer than 2 values.
    static func sampleSD(_ values: [Double]) -> Double {
        guard values.count >= 2 else { return 0 }
        let m = mean(values)
        let squares = values.reduce(0) { $0 + ($1 - m) * ($1 - m) }
        return (squares / Double(values.count - 1)).squareRoot()
    }
}

/// "YYYY-MM-DD" days as whole days since 1970-01-01, with integer arithmetic (the same algorithm as
/// RingKit's RingCalendar), so no day number or weekday depends on the phone's calendar, locale or first
/// weekday. `startOfDay` takes only the time zone from the calendar it is given.
enum IsoDay {
    static let minDay = daysFromCivil(year: 1, month: 1, day: 1)
    static let maxDay = daysFromCivil(year: 9999, month: 12, day: 31)

    /// "2026-11-16" -> its day number, or nil for a text that is not exactly a valid day.
    static func days(_ iso: String) -> Int? {
        let b = Array(iso.utf8)
        guard b.count == 10, b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
              let y = digits(b, 0, 4), let m = digits(b, 5, 2), let d = digits(b, 8, 2),
              y >= 1, m >= 1, m <= 12, d >= 1, d <= daysInMonth(year: y, month: m) else { return nil }
        return daysFromCivil(year: y, month: m, day: d)
    }

    /// A day number as "2026-11-16", or nil outside the years 1 to 9999.
    static func iso(_ days: Int) -> String? {
        guard days >= minDay, days <= maxDay else { return nil }
        let c = civil(days)
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    /// Monday 0 to Sunday 6, or nil for a text that is not a day.
    static func weekday(_ iso: String) -> Int? {
        days(iso).map { weekday(days: $0) }
    }

    /// Monday 0 to Sunday 6. 1970-01-01 was a Thursday.
    static func weekday(days: Int) -> Int {
        ((days + 3) % 7 + 7) % 7
    }

    /// 00:00 of a day in `calendar`'s time zone (its first moment, should a clock change skip midnight).
    /// The day is read as a Gregorian date whatever calendar is given.
    static func startOfDay(_ days: Int, calendar: Calendar) -> Date? {
        guard days >= minDay, days <= maxDay else { return nil }
        let c = civil(days)
        var g = Calendar(identifier: .gregorian)
        g.timeZone = calendar.timeZone
        guard let midday = g.date(from: DateComponents(year: c.year, month: c.month, day: c.day,
                                                        hour: 12)) else { return nil }
        return g.startOfDay(for: midday)
    }

    static func digits(_ b: [UInt8], _ start: Int, _ count: Int) -> Int? {
        var v = 0
        for i in start..<(start + count) {
            guard b[i] >= 0x30, b[i] <= 0x39 else { return nil }
            v = v * 10 + Int(b[i] - 0x30)
        }
        return v
    }

    static func isLeapYear(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = floorDiv(y, 400)
        let yearOfEra = y - era * 400
        let shiftedMonth = month > 2 ? month - 3 : month + 9
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    static func civil(_ days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = floorDiv(z, 146_097)
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}

