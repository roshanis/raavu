// RingScores: the three daily scores (Sleep, Readiness, Activity), version 2.1.
// Source of truth: scores.py, described in docs/SCORES.md. Transparent heuristics, not the
// algorithm of any ring maker. Same arithmetic as the Mac, operation for operation.
// Version 2 changed only Readiness's HRV and resting heart rate contributors: the 7-night average
// against the person's normal range (`Scores.normalRange`), with a 14-day baseline while learning.
import Foundation
import RingTime

/// One contributor of a score, 0...100.
public struct ScorePart: Equatable, Sendable {
    public var name: String
    public var value: Int

    public init(name: String, value: Int) {
        self.name = name
        self.value = value
    }
}

/// A score (nil when every contributor is missing) and its contributors, in the Mac's order.
public struct Score: Equatable, Sendable {
    public var score: Int?
    public var parts: [ScorePart]

    public init(score: Int?, parts: [ScorePart]) {
        self.score = score
        self.parts = parts
    }

    public static let empty = Score(score: nil, parts: [])

    /// The contributor called `name`, if it was available.
    public func part(_ name: String) -> Int? { parts.first { $0.name == name }?.value }
}

/// Which nightly value a normal range is about (`scores.RANGE_KEYS`).
public enum NormalRangeKind: String, CaseIterable, Sendable {
    case hrv
    case restingHR = "resting_hr"

    /// The Readiness contributor it scores ("hrv", "resting_hr").
    public var partName: String { rawValue }
}

/// Where the 7-night average sits against the normal range, or why there is no status yet.
public enum NormalRangeState: String, Equatable, Sendable {
    case below, within, above
    /// Last night has a value, but there are not yet enough nights for a range.
    case learning
    /// No valid value last night (none, 0, negative or not finite).
    case missing

    /// Below, within or above: the range exists and scores the contributor.
    public var isEstablished: Bool { self == .below || self == .within || self == .above }
}

/// How a Readiness contributor was scored.
public enum ContributorMethod: String, Equatable, Sendable {
    /// The 7-night average against the normal range.
    case normalRange = "normal_range"
    /// While the range is learning, compare last night against the 14-day baseline.
    case fourteenDay = "14_day"
}

/// `scores.normal_range` (and, through `method`, readiness["ranges"][kind]).
public struct NormalRangeStatus: Equatable, Sendable {
    public var state: NormalRangeState
    /// Set by `Scores.readinessScore`; nil from `Scores.normalRange` alone, when the state is missing,
    /// or while learning without a 14-day baseline.
    public var method: ContributorMethod?
    /// Valid nights in the 7 (today included) and in the 28 before them.
    public var recentNights: Int
    public var baselineNights: Int
    /// The 7-night average and the edges of the range, in ms (HRV) or bpm. For HRV, `avg7` is the
    /// geometric mean of the nights.
    public var avg7: Double?
    public var low: Double?
    public var high: Double?
    /// The contributor's points, unrounded (the part is the rounded value).
    public var points: Double?
    /// The working scale (natural log for HRV): the 7-night mean, the baseline mean, its sample SD,
    /// and the half-width of the band.
    public var m7: Double?
    public var mean: Double?
    public var sd: Double?
    public var half: Double?

    public init(state: NormalRangeState, method: ContributorMethod? = nil, recentNights: Int, baselineNights: Int,
                avg7: Double? = nil, low: Double? = nil, high: Double? = nil, points: Double? = nil,
                m7: Double? = nil, mean: Double? = nil, sd: Double? = nil, half: Double? = nil) {
        self.state = state
        self.method = method
        self.recentNights = recentNights
        self.baselineNights = baselineNights
        self.avg7 = avg7
        self.low = low
        self.high = high
        self.points = points
        self.m7 = m7
        self.mean = mean
        self.sd = sd
        self.half = half
    }

    /// Nights learned so far, out of `Scores.rangeLearnNights`; nil once the nights before the last 7 are enough. Every
    /// recorded night of the 35 counts, so the number grows each morning from the first night (the baseline alone
    /// would sit at 0 for the whole first week). It stays below the whole until the baseline has its nights.
    public var learnedNights: Int? {
        guard baselineNights < Scores.rangeMinBaseline else { return nil }
        return min(recentNights + baselineNights, Scores.rangeLearnNights - 1)
    }
}

/// Readiness's two normal ranges.
public struct ReadinessRanges: Equatable, Sendable {
    public var hrv: NormalRangeStatus
    public var restingHR: NormalRangeStatus

    public init(hrv: NormalRangeStatus, restingHR: NormalRangeStatus) {
        self.hrv = hrv
        self.restingHR = restingHR
    }

    public subscript(kind: NormalRangeKind) -> NormalRangeStatus {
        get { kind == .hrv ? hrv : restingHR }
        set { if kind == .hrv { hrv = newValue } else { restingHR = newValue } }
    }

    /// The nights learned so far, of the two readings the one with more; nil once either has the nights for its
    /// range, and before the first.
    public var learnedNights: Int? {
        guard let hrv = hrv.learnedNights, let resting = restingHR.learnedNights, max(hrv, resting) > 0 else { return nil }
        return max(hrv, resting)
    }
}

/// Readiness, with whether it is still calibrating and how many nights the baseline has.
public struct ReadinessScore: Equatable, Sendable {
    public var score: Int?
    public var parts: [ScorePart]
    /// No body-signal baseline yet (resting heart rate, night HRV and night temperature all missing).
    public var calibrating: Bool
    /// Days of the 14 before with a resting heart rate.
    public var nights: Int
    /// HRV and resting heart rate against their normal ranges; nil only when `readinessScore` was
    /// called without ranges (Python's `ranges=None`).
    public var ranges: ReadinessRanges?

    public init(score: Int?, parts: [ScorePart], calibrating: Bool, nights: Int, ranges: ReadinessRanges? = nil) {
        self.score = score
        self.parts = parts
        self.calibrating = calibrating
        self.nights = nights
        self.ranges = ranges
    }

    public func part(_ name: String) -> Int? { parts.first { $0.name == name }?.value }
}

/// `scores.baseline`: the mean of each value over the days before, once seen on at least
/// `Scores.minBaselineNights` of them.
public struct Baseline: Equatable, Sendable {
    public var restingHR: Double?
    public var hrvNight: Double?
    public var tempNight: Double?
    public var steps: Double?
    /// Largest valid night count for any one eligible signal.
    public var nights: Int

    public init(restingHR: Double? = nil, hrvNight: Double? = nil, tempNight: Double? = nil,
                steps: Double? = nil, nights: Int = 0) {
        self.restingHR = restingHR
        self.hrvNight = hrvNight
        self.tempNight = tempNight
        self.steps = steps
        self.nights = nights
    }
}

/// `scores.daily`: everything for one day.
public struct DailyScores: Equatable, Sendable {
    public var date: RingDay
    /// The day's inputs (the Mac's "metrics" are these without `sleep`).
    public var metrics: DayMetrics
    public var sleep: Score
    public var activity: Score
    public var readiness: ReadinessScore
    /// The night's stages, for the sleep chart.
    public var hypnogram: [SleepStage]
    /// The person's own yardsticks that are known by now and take the place of a fixed one. For comparing days; no
    /// score reads this.
    public var ownYardsticks: Set<OwnYardstick> = []
    /// This day's Readiness with only some of `ownYardsticks` in use and fixed ones for the rest, for each such set: what
    /// an earlier day's way of scoring would have made of it. With all of them it is the score itself.
    public var readinessWithOnly: [Set<OwnYardstick>: Int] = [:]
    /// The same for the Sleep score, which only `sleepHours` can change: with fixed hours and, once they are known, with
    /// the person's own.
    public var sleepWithOnly: [Set<OwnYardstick>: Int] = [:]
    /// The same with yardsticks that aren't known yet: the lowest and the highest score this day could have with them,
    /// wherever the person's own will be.
    public var readinessCouldBe: [Set<OwnYardstick>: ClosedRange<Int>] = [:]
    public var sleepCouldBe: [Set<OwnYardstick>: ClosedRange<Int>] = [:]

    public init(date: RingDay, metrics: DayMetrics, sleep: Score, activity: Score,
                readiness: ReadinessScore, hypnogram: [SleepStage]) {
        self.date = date
        self.metrics = metrics
        self.sleep = sleep
        self.activity = activity
        self.readiness = readiness
        self.hypnogram = hypnogram
    }
}

/// What a score measures a night against once 14 nights are known, in place of a fixed value.
public enum OwnYardstick: String, CaseIterable, Sendable {
    /// `Scores.usualSleepMidpoint` in place of midnight to 04:00, in the Sleep score's timing.
    case sleepHours = "sleep_hours"
    /// `Scores.tempTolerance` in place of `Scores.tempTolDefault`.
    case temperature
}

public enum Scores {
    /// A value needs this many days in the window before it has a baseline.
    public static let minBaselineNights = 3
    /// Days of steps before activity balance counts (`scores.STEPS_MIN_BASELINE_DAYS`): a week's usual, so
    /// one or two quiet first days don't make a normal walk look like a big jump.
    public static let stepsMinBaselineDays = 7
    /// Days before the day that the Readiness baseline uses.
    public static let lookbackDays = 14

    // MARK: the normal range (scores.RANGE_*; docs/SCORES.md "Normal range")

    /// The 7-night window: the day itself and the 6 before.
    public static let rangeRecentDays = 7
    /// The baseline window: the 28 days before the 7-night window.
    public static let rangeBaselineDays = 28
    /// Valid nights needed in the 7 (last night one of them).
    public static let rangeMinRecent = 3
    /// Valid nights needed in the 28.
    public static let rangeMinBaseline = 21
    /// Nights worn, one a day, until the range is ready (`scores.RANGE_LEARN_NIGHTS`): the 7-night window
    /// plus the baseline's minimum. The "Learning your usual range" line counts towards it.
    public static let rangeLearnNights = rangeRecentDays + rangeMinBaseline
    /// Half-width of the band in sample standard deviations.
    public static let rangeBandSD = 0.5
    /// Smallest half-width: on the log scale for HRV, in bpm for resting heart rate.
    public static let rangeFloorHRV = 0.03
    public static let rangeFloorRestingHR = 1.0
    /// Points lost per half-width outside the band.
    public static let rangeSlope = 20.0
    /// Resting heart rate gets full 100 points up to 2 half-widths below its normal range.
    public static let rangeLowRHRGrace = 2.0
    /// Gentle taper per half-width beyond 2 half-widths below the normal range for resting heart rate.
    public static let rangeLowRHRSlope = 10.0

    // MARK: personal sleep timing & skin temperature variability

    public static let sleepTimingWindowDays = 28
    public static let sleepTimingMinNights = 14
    public static let sleepTimingMinLen = 180
    public static let sleepTimingMaxLen = 16 * 60
    public static let sleepTimingMaxSDMin = 180.0
    public static let sleepTimingGraceMin = 45.0
    public static let sleepTimingSlope = 30.0

    public static let tempRangeWindowDays = 28
    public static let tempRangeMinNights = 14
    public static let tempTolMin = 0.15
    public static let tempTolMax = 0.50
    public static let tempTolDefault = 0.20
    public static let tempRampSpan = 0.80

    /// A missing body reading must stay missing in scores, calibration and nudges.
    /// A recorded zero step count is valid and never goes through this filter.
    static func bodyValue(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    // MARK: helpers (scores._clamp, _combine, _ramp)

    static func clamp(_ x: Double, _ lo: Double = 0.0, _ hi: Double = 100.0) -> Double {
        // max(lo, min(hi, x)): Python keeps the first of equal values
        let m = x < hi ? x : hi
        return lo < m ? m : lo
    }

    /// 0 at `zero`, 100 at `full` (either direction).
    static func ramp(_ x: Double, _ zero: Double, _ full: Double) -> Double {
        if full == zero { return 100.0 }
        return clamp((x - zero) / (full - zero) * 100)
    }

    /// `_ramp` with int arguments: `(x - zero) / (full - zero)` is Python's int true division.
    static func ramp(_ x: Int, _ zero: Int, _ full: Int) -> Double {
        if full == zero { return 100.0 }
        return clamp(Double(x - zero) / Double(full - zero) * 100)
    }

    /// Weighted mean of the available contributors, weights renormalised; nil when none is available.
    static func combine(_ parts: [(String, PyNum?, Int)]) -> Score {
        let avail = parts.compactMap { p in p.1.map { (p.0, $0, p.2) } }
        if avail.isEmpty { return .empty }
        let tw = avail.reduce(0) { $0 + $1.2 }
        let total = Py.sum(avail.map { $0.1.times($0.2) })
        let score = Py.roundToInt(total.double / Double(tw))
        let rounded = avail.map { ScorePart(name: $0.0, value: roundPart($0.1)) }
        return Score(score: score, parts: rounded)
    }

    private static func roundPart(_ v: PyNum) -> Int {
        switch v {
        case .int(let i): return i
        case .float(let f): return Py.roundToInt(f) ?? 0
        }
    }

    // MARK: the scores

    /// Stage minutes by stage name, in first-seen order.
    static func stageMinutes(_ stages: [SleepStage]) -> [String: Int] {
        var mins: [String: Int] = [:]
        for s in stages where s.minutes > 0 { mins[s.stage, default: 0] += s.minutes }   // 0 or below: left out (S3)
        return mins
    }

    /// Light + deep + REM minutes (unknown codes are not counted as sleep).
    static func asleepMinutes(_ mins: [String: Int]) -> Int {
        (mins["light"] ?? 0) + (mins["deep"] ?? 0) + (mins["rem"] ?? 0)
    }

    /// Whole minute of day (0...1439) of the midpoint between sleep start and end.
    public static func sleepMidpointMinute(_ sl: SleepRecord) -> Int {
        let midSeconds = sl.start.minutesSince1970 * 60 + 30 * sl.end.minutes(since: sl.start)
        return Py.floorMod(Py.floorDiv(midSeconds, 60), 1440)
    }

    /// `scores.usual_sleep_midpoint`: circular median midpoint (0...1439) of usable prior nights
    /// (up to 28 nights, 3 to 16 hours, recognized sleep). Cuts the 24-hour clock at the middle of
    /// the longest empty gap, unwraps onto a linear arc, checks sample SD <= 180 min, and returns
    /// the median. Returns nil while learning (< 14 nights) or when sleep times are scattered.
    public static func usualSleepMidpoint(_ sleeps: [SleepRecord?]) -> Int? {
        var mids: [Int] = []
        for sl in sleeps.prefix(sleepTimingWindowDays) {
            guard let sl, !sl.stages.isEmpty else { continue }
            let asleep = asleepMinutes(stageMinutes(sl.stages))
            guard asleep > 0 else { continue }
            let lengthMin = sl.end.minutes(since: sl.start)
            guard lengthMin >= sleepTimingMinLen, lengthMin <= sleepTimingMaxLen else { continue }
            mids.append(sleepMidpointMinute(sl))
        }
        guard mids.count >= sleepTimingMinNights else { return nil }
        let ordered = mids.sorted()
        var bestGap = (1440 - ordered[ordered.count - 1]) + ordered[0]
        var cut = Py.mod(Double(ordered[ordered.count - 1]) + Double(bestGap) / 2.0, 1440.0)
        for i in 0..<(ordered.count - 1) {
            let gap = ordered[i + 1] - ordered[i]
            if gap > bestGap {
                bestGap = gap
                cut = Double(ordered[i]) + Double(gap) / 2.0
            }
        }
        let unwrapped = ordered.map { Py.mod(Double($0) - cut, 1440.0) }.sorted()
        let meanU = Py.sum(unwrapped) / Double(unwrapped.count)
        let sd = (Py.sum(unwrapped.map { ($0 - meanU) * ($0 - meanU) }) / Double(unwrapped.count - 1)).squareRoot()
        guard sd <= sleepTimingMaxSDMin else { return nil }
        let n = unwrapped.count
        let medU = n % 2 == 1 ? unwrapped[n / 2] : (unwrapped[n / 2 - 1] + unwrapped[n / 2]) / 2.0
        return Py.floorMod(Py.roundToInt(Py.mod(cut + medU, 1440.0)) ?? 0, 1440)
    }

    /// `scores.temp_tolerance`: personal full-marks skin-temperature half-width (deg C) from up to
    /// 28 prior nights' sample SD, leaving out outlier nights more than 2 SD from the median (e.g. fever
    /// or travel), clamped to [tempTolMin, tempTolMax]; falls back to tempTolDefault until
    /// tempRangeMinNights exist.
    public static func tempTolerance(_ temps: [Double?]) -> Double {
        let xs = temps.prefix(tempRangeWindowDays).compactMap(bodyValue)
        guard xs.count >= tempRangeMinNights else { return tempTolDefault }
        let mean0 = Py.sum(xs) / Double(xs.count)
        let sd0 = (Py.sum(xs.map { ($0 - mean0) * ($0 - mean0) }) / Double(xs.count - 1)).squareRoot()
        let ordered = xs.sorted()
        let n = ordered.count
        let med = n % 2 == 1 ? ordered[n / 2] : (ordered[n / 2 - 1] + ordered[n / 2]) / 2.0
        let trimmed = xs.filter { abs($0 - med) <= 2.0 * sd0 }
        let sd: Double
        if trimmed.count >= tempRangeMinNights {
            let mean = Py.sum(trimmed) / Double(trimmed.count)
            sd = (Py.sum(trimmed.map { ($0 - mean) * ($0 - mean) }) / Double(trimmed.count - 1)).squareRoot()
        } else {
            sd = sd0
        }
        let hi = sd > tempTolMin ? sd : tempTolMin
        return hi < tempTolMax ? hi : tempTolMax
    }

    /// `scores.sleep_score`: needs a record with stages. With `usualMidpoint`, timing scores
    /// regularity around the person's own 28-night circular midpoint; otherwise uses 00:00-04:00.
    public static func sleepScore(_ sl: SleepRecord?, usualMidpoint: Int? = nil) -> Score {
        guard let sl, !sl.stages.isEmpty else { return .empty }
        let mins = stageMinutes(sl.stages)
        let asleep = asleepMinutes(mins)
        guard asleep > 0 else { return .empty }
        let awake = mins["awake"] ?? 0
        let span = Double(sl.end.minutes(since: sl.start) * 60) / 60   // total_seconds() / 60
        let inBed = max(span, Double(asleep + awake), 1)
        let total: PyNum = (420...540).contains(asleep) ? .int(100)
            : .float(asleep < 420 ? ramp(asleep, 240, 420) : ramp(asleep, 720, 540))
        let midMinuteOfDay = sleepMidpointMinute(sl)
        let timing: PyNum
        if let usualMidpoint {
            let rawDiff = abs(midMinuteOfDay - usualMidpoint)
            let distMin = Double(min(rawDiff, 1440 - rawDiff))
            timing = distMin <= sleepTimingGraceMin ? .int(100)
                : .float(clamp(100 - ((distMin - sleepTimingGraceMin) / 60.0) * sleepTimingSlope))
        } else {
            let midH = Py.mod(Double(midMinuteOfDay / 60) + Double(midMinuteOfDay % 60) / 60 + 12, 24) - 12
            timing = (0 <= midH && midH <= 4) ? .int(100)
                : .float(clamp(100 - min(abs(midH), abs(midH - 4)) * 30))
        }
        let denominator = Double(max(asleep, 1))
        return combine([
            ("total", total, 35),
            ("efficiency", .float(ramp(Double(asleep) / inBed, 0.70, 0.90)), 15),
            ("deep", .float(ramp(Double(mins["deep"] ?? 0) / denominator, 0.05, 0.16)), 15),
            ("rem", .float(ramp(Double(mins["rem"] ?? 0) / denominator, 0.08, 0.20)), 15),
            ("restfulness", .float(ramp(awake, 90, 15)), 10),
            ("timing", timing, 10),
        ])
    }

    /// `scores.activity_score`.
    public static func activityScore(_ m: DayMetrics) -> Score {
        combine([
            // S3: a negative count is no reading; 0 is a real count.
            ("steps", m.steps.flatMap { $0 >= 0 ? PyNum.float(ramp($0, 0, 10000)) : nil }, 60),
            ("movement", m.activeHours.map { PyNum.float(ramp($0, 0, 10)) }, 40),
        ])
    }

    /// `scores._range_value`: the night's value on the working scale, or nil for a missing night.
    /// `log` only ever sees a finite value above 0.
    static func rangeValue(_ kind: NormalRangeKind, _ v: Double?) -> Double? {
        guard let v = bodyValue(v) else { return nil }
        return kind == .hrv ? log(v) : v
    }

    /// `scores._natural`: the working scale back to ms or bpm.
    static func natural(_ kind: NormalRangeKind, _ x: Double) -> Double {
        kind == .hrv ? exp(x) : x
    }

    /// `scores.normal_range`: `nights[i]` is the night's raw value (`hrvNight` or `restingHR`) of the
    /// day i days before the scored day, i = 0 ... 34. A shorter list counts the missing tail as
    /// missing nights; anything after index 34 is ignored. `method` is left nil.
    public static func normalRange(_ kind: NormalRangeKind, nights: [Double?]) -> NormalRangeStatus {
        let total = rangeRecentDays + rangeBaselineDays
        let xs: [Double?] = (0..<total).map { $0 < nights.count ? rangeValue(kind, nights[$0]) : nil }
        let recent = xs[0..<rangeRecentDays].compactMap { $0 }
        let base = xs[rangeRecentDays..<total].compactMap { $0 }
        var out = NormalRangeStatus(state: .missing, recentNights: recent.count, baselineNights: base.count)
        guard xs[0] != nil else { return out }
        guard recent.count >= rangeMinRecent, base.count >= rangeMinBaseline else {
            out.state = .learning
            return out
        }
        let m7 = Py.sum(recent) / Double(recent.count)
        let mean = Py.sum(base) / Double(base.count)
        let sd = (Py.sum(base.map { ($0 - mean) * ($0 - mean) }) / Double(base.count - 1)).squareRoot()
        // Python's max(a, b) keeps a unless b is larger; equal values are the same number here
        let floor = kind == .hrv ? rangeFloorHRV : rangeFloorRestingHR
        let wide = rangeBandSD * sd
        let half = floor > wide ? floor : wide
        let lo = mean - half
        let hi = mean + half
        let state: NormalRangeState = m7 < lo ? .below : (m7 > hi ? .above : .within)
        let points: Double
        if kind == .hrv && state == .below {
            points = clamp(100.0 - rangeSlope * ((lo - m7) / half))
        } else if kind == .restingHR && state == .above {
            points = clamp(100.0 - rangeSlope * ((m7 - hi) / half))
        } else if kind == .restingHR && state == .below {
            let dist = (lo - m7) / half
            points = dist <= rangeLowRHRGrace
                ? 100.0
                : clamp(100.0 - rangeLowRHRSlope * (dist - rangeLowRHRGrace))
        } else {
            points = 100.0
        }
        out.state = state
        out.points = points
        out.m7 = m7
        out.mean = mean
        out.sd = sd
        out.half = half
        out.avg7 = natural(kind, m7)
        out.low = natural(kind, lo)
        out.high = natural(kind, hi)
        return out
    }

    /// `scores.readiness_score`. `sleep` is the day's Sleep score; `previousSteps` the day before's steps.
    /// With `ranges`, an established range (below, within, above) scores its contributor, a missing
    /// night leaves it out, and a learning or absent range uses the 14-day comparison.
    public static func readinessScore(today: DayMetrics, baseline: Baseline, sleep: Int?,
                                      previousSteps: Int?, ranges: ReadinessRanges? = nil,
                                      tempTolerance: Double? = nil) -> ReadinessScore {
        var temp: PyNum?
        if let t = bodyValue(today.tempNight), let b = bodyValue(baseline.tempNight) {
            let tol = tempTolerance ?? tempTolDefault
            temp = .float(ramp(abs(t - b), tol + tempRampSpan, tol))
        }
        var balance: PyNum?
        if let prev = previousSteps, prev > 0, let b = baseline.steps, b != 0 {   // 0 steps = ring not worn; below 0: left out (S3)
            let ratio = Double(prev) / b
            if 0.6 <= ratio && ratio <= 1.5 {
                balance = .int(100)
            } else {
                let deviation = ratio < 0.6 ? (0.6 - ratio) : (ratio - 1.5)
                balance = .float(clamp(100 - deviation * 60))
            }
        }
        var restingPart: PyNum?
        if let value = bodyValue(today.restingHR), let usual = bodyValue(baseline.restingHR) {
            restingPart = .float(clamp(85 + (usual - value) / 3 * 15))
        }
        // S10. A 12.5% drop costs 15 points at any baseline, preserving the 40 to 35 ms example.
        var hrvPart: PyNum?
        if let value = bodyValue(today.hrvNight), let usual = bodyValue(baseline.hrvNight) {
            hrvPart = .float(clamp(85 + (value / usual - 1) * 120))
        }
        var outRanges: ReadinessRanges?
        if var r = ranges {
            func apply(_ status: inout NormalRangeStatus, _ part: inout PyNum?) {
                switch status.state {
                case .below, .within, .above: part = status.points.map { PyNum.float($0) }
                case .missing: part = nil   // none, 0, negative or not finite: left out, as in version 1
                case .learning: break
                }
                if status.state.isEstablished {
                    status.method = ContributorMethod.normalRange
                } else if status.state == .learning && part != nil {
                    status.method = ContributorMethod.fourteenDay
                } else {
                    status.method = nil
                }
            }
            apply(&r.hrv, &hrvPart)
            apply(&r.restingHR, &restingPart)
            outRanges = r
        }
        let hasOvernight = restingPart != nil || hrvPart != nil || temp != nil || sleep != nil
        let out = hasOvernight ? combine([
            ("resting_hr", restingPart, 25),
            ("hrv", hrvPart, 25),
            ("temperature", temp, 15),
            ("sleep", sleep.map { PyNum.int($0) }, 25),
            ("activity_balance", balance, 10),
        ]) : .empty
        let calibrating = [baseline.restingHR, baseline.hrvNight, baseline.tempNight].allSatisfy { bodyValue($0) == nil }
        return ReadinessScore(score: out.score, parts: out.parts, calibrating: calibrating, nights: baseline.nights,
                              ranges: outRanges)
    }

    /// `scores.baseline`: the mean of each value over `history` (the days before, newest first).
    public static func baseline(_ history: [DayMetrics]) -> Baseline {
        func floatMean(_ xs: [Double]) -> Double? {
            xs.count >= minBaselineNights ? Py.mean(xs) : nil
        }
        let resting = history.compactMap { bodyValue($0.restingHR) }
        let steps = history.compactMap(\.steps).filter { $0 >= 0 }
        let hrv = history.compactMap { bodyValue($0.hrvNight) }
        let temperature = history.compactMap { bodyValue($0.tempNight) }
        return Baseline(
            restingHR: floatMean(resting),
            hrvNight: floatMean(hrv),
            tempNight: floatMean(temperature),
            steps: steps.count >= stepsMinBaselineDays ? Py.sum(steps).double / Double(steps.count) : nil,
            nights: max(resting.count, hrv.count, temperature.count))
    }

    /// `scores.daily`: all three scores for `day`. `metricsFor` gives `DayMetrics` for any day (the
    /// app reads them from its database); the 14 days before are the baseline, and the day with the 34
    /// before it are the normal-range windows. Reads `day` and the max(lookback, 34) days before it.
    public static func daily(day: RingDay, lookback: Int = lookbackDays,
                             metricsFor: (RingDay) -> DayMetrics) -> DailyScores {
        let m = metricsFor(day)
        let span = rangeRecentDays + rangeBaselineDays   // 35: the day and the 34 before
        let older = (1...max(lookback, span - 1)).compactMap { day.adding(days: -$0) }.map(metricsFor)
        let used = lookback >= 1 ? Array(older.prefix(lookback)) : []
        let nights = [m] + Array(older.prefix(span - 1))
        let ranges = ReadinessRanges(hrv: normalRange(.hrv, nights: nights.map(\.hrvNight)),
                                     restingHR: normalRange(.restingHR, nights: nights.map(\.restingHR)))
        let usualMid = usualSleepMidpoint(Array(older.prefix(sleepTimingWindowDays)).map(\.sleep))
        let tTol = tempTolerance(Array(older.prefix(tempRangeWindowDays)).map(\.tempNight))
        let sl = sleepScore(m.sleep, usualMidpoint: usualMid)
        let base = baseline(used)
        func readiness(sleep: Int?, tolerance: Double) -> ReadinessScore {
            readinessScore(today: m, baseline: base, sleep: sleep, previousSteps: used.first?.steps,
                           ranges: ranges, tempTolerance: tolerance)
        }
        var out = DailyScores(
            date: m.date, metrics: m, sleep: sl, activity: activityScore(m),
            readiness: readiness(sleep: sl.score, tolerance: tTol), hypnogram: m.sleep?.stages ?? [])

        // Which of the person's own yardsticks are in use, and this day's Readiness as an earlier day would have scored it.
        if usualMid != nil { out.ownYardsticks.insert(.sleepHours) }
        if older.prefix(tempRangeWindowDays).compactMap({ bodyValue($0.tempNight) }).count >= tempRangeMinNights {
            out.ownYardsticks.insert(.temperature)
        }
        let fixedHours = usualMid == nil ? sl.score : sleepScore(m.sleep).score
        out.sleepWithOnly[[]] = fixedHours
        if usualMid != nil { out.sleepWithOnly[[.sleepHours]] = sl.score }
        // Own hours that aren't known yet can lie as far from this night as can be, or right at it.
        let middle = m.sleep.map(sleepMidpointMinute)
        let farthest = usualMid == nil ? sleepScore(m.sleep, usualMidpoint: middle.map { ($0 + 720) % 1440 }).score : sl.score
        let nearest = usualMid == nil ? sleepScore(m.sleep, usualMidpoint: middle).score : sl.score
        if usualMid == nil, let farthest, let nearest, farthest <= nearest { out.sleepCouldBe[[.sleepHours]] = farthest...nearest }
        for only in [[], [.sleepHours], [.temperature], [.sleepHours, .temperature]] as [Set<OwnYardstick>] {
            let ownHours = only.contains(.sleepHours), ownSwing = only.contains(.temperature)
            if only.isSubset(of: out.ownYardsticks) {
                out.readinessWithOnly[only] = readiness(sleep: ownHours ? sl.score : fixedHours,
                                                        tolerance: ownSwing ? tTol : tempTolDefault).score
                continue
            }
            func atSwing(_ unknown: Double) -> Double {
                !ownSwing ? tempTolDefault : out.ownYardsticks.contains(.temperature) ? tTol : unknown
            }
            if let least = readiness(sleep: ownHours ? farthest : fixedHours, tolerance: atSwing(tempTolMin)).score,
               let most = readiness(sleep: ownHours ? nearest : fixedHours, tolerance: atSwing(tempTolMax)).score, least <= most {
                out.readinessCouldBe[only] = least...most
            }
        }
        return out
    }

    /// `scores.kcal`: the ring's small calories to kcal, one decimal.
    public static func kcal(smallCalories: Double?) -> Double? {
        smallCalories.map { Py.round($0 / 1000, 1) }
    }

    /// "7h 05m".
    public static func hm(_ minutes: Int) -> String {
        "\(Py.floorDiv(minutes, 60))h \(Py.pad2(Py.floorMod(minutes, 60)))m"
    }
}
