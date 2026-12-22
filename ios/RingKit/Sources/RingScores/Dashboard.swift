// RingScores: what the Mac's dashboard shows besides the three scores, for the phone's dashboard:
// which days have data, each day's stage totals and sleep window, the series "through the day", and
// the battery section.
// Source of truth: build_dashboard.py (build_data and _intraday) and battery_stats.py.
import RingTime

/// Minutes of one sleep stage in a night.
public struct StageTotal: Equatable, Sendable {
    public var stage: String
    public var minutes: Int

    public init(stage: String, minutes: Int) {
        self.stage = stage
        self.minutes = minutes
    }
}

/// One day of the dashboard: one entry of `build_data`'s "days" (without the intraday series, which
/// `DayIntraday` holds, so a phone can read them only for the day on screen).
public struct DashboardDay: Equatable, Sendable {
    /// Sleep, activity and readiness with their contributors, the day's metrics and the hypnogram.
    public var scores: DailyScores
    /// The three one-line summaries.
    public var insights: Insights
    /// Each vital over the 14 days before (`day_baseline`).
    public var baseline: DayBaseline
    /// Minutes per stage, in the order the stages first appear in the night (`stage_totals`).
    public var stageTotals: [StageTotal]
    /// Whether the day has any reading or a night (`build_data`'s `has`).
    public var hasData: Bool
    /// The status line under Readiness's "hrv" and "resting_hr" contributors (`build_data`'s
    /// `range_text`, from `Scores.rangeText`), by part name; a kind without a line is left out.
    public var rangeText: [String: String]
    /// The morning note's body rule for the day (`NoteFacts.bodySignals`), the same one Readiness's line
    /// takes. Phone only: the iPhone leaves out its bedtime line on such a day, as the note leaves out its
    /// own bedtime suggestion.
    public var bodySignals: Bool
    /// The morning note's bedtime suggestion for the day (`NoteFacts.suggestion`). Phone only: `bedtimeHint`
    /// reads it.
    public var noteSuggestion: String
    /// The early-warning nudge for the day (`BodyDrift.compute`), or nil. Phone only.
    public var drift: BodyDrift?

    public init(scores: DailyScores, insights: Insights, baseline: DayBaseline, stageTotals: [StageTotal],
                hasData: Bool, rangeText: [String: String] = [:], bodySignals: Bool = false,
                noteSuggestion: String = "none", drift: BodyDrift? = nil) {
        self.scores = scores
        self.insights = insights
        self.baseline = baseline
        self.stageTotals = stageTotals
        self.hasData = hasData
        self.rangeText = rangeText
        self.bodySignals = bodySignals
        self.noteSuggestion = noteSuggestion
        self.drift = drift
    }

    public var date: RingDay { scores.date }

    /// The night that ended on this day (`sleep_window` is its start and end).
    public var night: SleepRecord? { scores.metrics.sleep }

    /// What the morning note and the Sleep line say about tonight's bedtime (`Scores.bedtimeHint`), for the
    /// iPhone's bedtime line. Phone only.
    public var bedtimeHint: BedtimeHint {
        Scores.bedtimeHint(noteSuggestion: noteSuggestion, sleep: scores.sleep, sleepRecord: night)
    }

    /// Days the dashboard covers, today included (`build_data`'s `days`).
    public static let defaultDays = 30

    /// One day as `build_data` builds it. Readiness's line takes the morning note's body rule for the
    /// day (`_note_body_signals`).
    public static func compute(day: RingDay, metricsFor: (RingDay) -> DayMetrics) -> DashboardDay {
        let daily = Scores.daily(day: day, metricsFor: metricsFor)
        let facts = MorningNote.compute(today: day, metricsFor: metricsFor).facts
        let body = facts.bodySignals
        let drift = BodyDrift.compute(day: day, metricsFor: metricsFor)
        // The early-warning nudge also says take it easy, so it caps Readiness's line too (promise S12).
        return DashboardDay(scores: daily,
                            insights: Scores.insights(daily, sleepRecord: daily.metrics.sleep,
                                                      bodySignals: body || drift != nil),
                            baseline: DayBaseline.compute(day: day, metricsFor: metricsFor),
                            stageTotals: stageTotals(daily.metrics.sleep?.stages ?? []),
                            hasData: hasData(daily),
                            rangeText: rangeTexts(daily.readiness),
                            bodySignals: body, noteSuggestion: facts.suggestion,
                            drift: drift)
    }

    /// `{k: scores.range_text(k, ranges[k])}` without the kinds that have no line.
    public static func rangeTexts(_ r: ReadinessScore) -> [String: String] {
        var out: [String: String] = [:]
        for kind in NormalRangeKind.allCases {
            if let text = Scores.rangeText(kind, r.ranges?[kind]) { out[kind.partName] = text }
        }
        return out
    }

    /// `build_data`'s list: the `count` calendar days up to `today`, oldest first, leaving out days
    /// without data. Today is always kept, so the page has a day to show.
    public static func days(through today: RingDay, count: Int = defaultDays,
                            metricsFor: (RingDay) -> DayMetrics) -> [DashboardDay] {
        var out: [DashboardDay] = []
        for back in stride(from: count - 1, through: 0, by: -1) {
            guard let day = today.adding(days: -back) else { continue }
            let entry = compute(day: day, metricsFor: metricsFor)
            if entry.hasData || back == 0 { out.append(entry) }
        }
        return out
    }

    /// A recorded step count of zero is still a scored day. Missing slots have no count.
    public static func hasData(_ s: DailyScores) -> Bool {
        let m = s.metrics
        if let steps = m.steps, steps >= 0 { return true }
        let ints: [Int?] = [m.distanceM, m.activeHours]
        let doubles: [Double?] = [m.restingHR, m.hrvNight, m.tempNight, m.spo2Night, m.stressDay]
        return ints.contains { $0 != nil && $0 != 0 } || doubles.contains { $0 != nil && $0 != 0 }
            || !s.hypnogram.isEmpty
    }

    /// `totals[stg] = totals.get(stg, 0) + m`, keeping the order in which each stage first appears. A stage
    /// of 0 minutes or below is left out, as in the scores (S3).
    public static func stageTotals(_ stages: [SleepStage]) -> [StageTotal] {
        var out: [StageTotal] = []
        for s in stages where s.minutes > 0 {
            if let i = out.firstIndex(where: { $0.stage == s.stage }) {
                out[i].minutes += s.minutes
            } else {
                out.append(StageTotal(stage: s.stage, minutes: s.minutes))
            }
        }
        return out
    }
}

/// `build_dashboard._intraday`: the series for one day, from 18:00 the evening before to midnight
/// after, and the day's steps per clock hour and calories.
public struct DayIntraday: Equatable, Sendable {
    public var day: RingDay
    /// 18:00 the evening before (inclusive).
    public var start: WallMinute
    /// Midnight after the day (exclusive).
    public var end: WallMinute
    public var hr: [Sample]
    public var hrv: [Sample]
    public var spo2: [Sample]
    public var stress: [Sample]
    public var temp: [Sample]
    /// Steps per clock hour 0...23 of the day itself, or nil when the day has no step reading.
    public var stepsHourly: [Int]?
    /// The day's calories in kcal (`scores.kcal` of their sum), or nil without a reading.
    public var kcal: Double?

    public init(day: RingDay, start: WallMinute, end: WallMinute, hr: [Sample] = [], hrv: [Sample] = [],
                spo2: [Sample] = [], stress: [Sample] = [], temp: [Sample] = [], stepsHourly: [Int]? = nil,
                kcal: Double? = nil) {
        self.day = day
        self.start = start
        self.end = end
        self.hr = hr
        self.hrv = hrv
        self.spo2 = spo2
        self.stress = stress
        self.temp = temp
        self.stepsHourly = stepsHourly
        self.kcal = kcal
    }

    /// Hours of the evening before that the series start with.
    public static let eveningHours = 6

    public static func compute(day: RingDay, series: SeriesReader) -> DayIntraday {
        let day0 = day.midnight
        guard let t0 = day0.adding(minutes: -eveningHours * 60), let t1 = day0.adding(days: 1) else {
            return DayIntraday(day: day, start: day0, end: day0)
        }
        var hourly = [Int](repeating: 0, count: 24)
        var haveSteps = false
        for s in series("steps", day0, t1) {
            // hourly[t.hour] += int(v): int() truncates toward zero
            if let v = Py.toInt(s.value) { hourly[s.time.hour] += v }
            haveSteps = true
        }
        let kc = series("calories", day0, t1).map(\.value)
        return DayIntraday(day: day, start: t0, end: t1,
                           hr: series("hr", t0, t1), hrv: series("hrv", t0, t1), spo2: series("spo2", t0, t1),
                           stress: series("stress", t0, t1), temp: series("temp", t0, t1),
                           stepsHourly: haveSteps ? hourly : nil,
                           kcal: kc.isEmpty ? nil : Scores.kcal(smallCalories: Py.sum(kc)))
    }

    /// The overnight heart rate the Mac's "Overnight heart rate" card draws: with a night, the readings
    /// from the start of the hour the night began to its end (inclusive); without one, the readings of
    /// the day before 09:00.
    public func overnightHR(night: SleepRecord?) -> [Sample] {
        if let night {
            let hourStart = night.start.adding(minutes: -night.start.minute) ?? night.start
            return hr.filter { $0.time >= hourStart && $0.time <= night.end }
        }
        return hr.filter { $0.time.ringDay == day && $0.time.hour < 9 }
    }

    /// The lowest reading (the first of equals), as the Mac marks it.
    public static func lowest(_ samples: [Sample]) -> Sample? {
        var best: Sample?
        for s in samples where best == nil || s.value < best!.value { best = s }
        return best
    }
}

/// One point of the battery chart: a minute and the level then.
public struct BatteryLevel: Equatable, Sendable {
    public var time: WallMinute
    public var percent: Double

    public init(time: WallMinute, percent: Double) {
        self.time = time
        self.percent = percent
    }
}

/// The dashboard's battery section (`build_data`'s battery, battery_label, battery_proj and
/// battery_rates, plus the phone's Nights list from `battery_stats.nights`), without the Mac's link hours.
public struct BatteryOverview: Equatable, Sendable {
    /// One point per minute, oldest first: the last reading of the minute in (time as stored, source)
    /// order, so a later second wins whatever its source, and within one stored time the last source name.
    public var levels: [BatteryLevel]
    /// `battery_stats.level_label` of the last known level in the window. The Mac's page goes on to the
    /// last sync's level when the window has none (`build_data`); this stays "unknown" then.
    public var label: String
    /// The last known level in the window; nil when it has none (no fallback to the last sync, see `label`).
    public var lastPercent: Int?
    public var projection: BatteryProjection
    /// Drain between readings whose midpoint is in the window.
    public var drainRates: [DrainRate]
    /// The nights whose evening reading is in the window, oldest first (`BatteryStats.nights`).
    public var nights: [BatteryNight]
    /// The latest reading in the window up to now: whether the ring said it was charging (nil when the
    /// reading did not say) and its minute. Phone only, for the evening charge reminder (issue 146): the
    /// state comes from the reading itself, never from the label's text.
    public var lastCharging: Bool?
    public var lastReadingTime: WallMinute?
    /// "Charge soon" holds for the last point of `levels` itself: the warning's reading (`BatteryStats.newest`)
    /// has that minute and that level, and no reading stored at that time says the ring was charging. When two sources stored different
    /// levels at the same time the chart shows the last and the warning goes by the first; then this is
    /// false, so the chart never says "charge soon" beside a level the warning is not about.
    public var chargeSoonAtLastLevel: Bool

    public init(levels: [BatteryLevel], label: String, lastPercent: Int?, projection: BatteryProjection,
                drainRates: [DrainRate], nights: [BatteryNight] = [], lastCharging: Bool? = nil,
                lastReadingTime: WallMinute? = nil, chargeSoonAtLastLevel: Bool = false) {
        self.levels = levels
        self.label = label
        self.lastPercent = lastPercent
        self.projection = projection
        self.drainRates = drainRates
        self.nights = nights
        self.lastCharging = lastCharging
        self.lastReadingTime = lastReadingTime
        self.chargeSoonAtLastLevel = chargeSoonAtLastLevel
    }

    /// `readings` is the whole battery_log in (ts, source) order; `fallback` the stored "battery"
    /// samples from `since`, used only when no reading is in the window (databases from before the
    /// battery log). Readings after `now` are left out everywhere.
    public static func compute(readings: [BatteryReading], since: WallMinute, now: WallMinute,
                               fallback: [Sample] = []) -> BatteryOverview {
        let nowSecond = WallSecond(minute: now), sinceSecond = WallSecond(minute: since)
        let known = readings.filter { $0.second <= nowSecond }
        let hist = known.filter { $0.second >= sinceSecond }
        var levels: [BatteryLevel] = []
        if !hist.isEmpty {
            // by_ts[t] = pct, then sorted by time: the last reading of a minute wins
            for r in hist {
                guard let p = r.percent else { continue }
                if let last = levels.last, last.time == r.time {
                    levels[levels.count - 1].percent = Double(p)
                } else {
                    levels.append(BatteryLevel(time: r.time, percent: Double(p)))
                }
            }
        } else {
            levels = fallback.filter { $0.time >= since && $0.time <= now }
                .map { BatteryLevel(time: $0.time, percent: $0.value) }
        }
        let last = hist.last(where: { $0.percent != nil })?.percent
        let rates = BatteryStats.drainRates(known).filter { $0.midpoint >= sinceSecond }
        let nights = BatteryStats.nights(known).filter { $0.start >= since }
        let projection = BatteryStats.projection(known, now: now)
        let warned = BatteryStats.newest(known)
        let sameReading = levels.last.map { $0.time == warned?.time && $0.percent == warned?.percent.map(Double.init) } ?? false
        // Any reading stored at that same time may be the one that says so, also one without a level.
        let charging = known.contains { $0.second == warned?.second && $0.charging == true }
        return BatteryOverview(levels: levels, label: BatteryStats.levelLabel(last), lastPercent: last,
                               projection: projection, drainRates: rates,
                               nights: nights, lastCharging: hist.last?.charging, lastReadingTime: hist.last?.time,
                               chargeSoonAtLastLevel: projection.warn && sameReading && !charging)
    }
}
