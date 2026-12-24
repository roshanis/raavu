import Foundation
import RingDiaryCore
import RingKit

// What the dashboard cards draw, made from RingKit's dashboard reads inside PhoneRingStore (off the
// main thread) and handed to the screen as plain values. Times are turned into chart positions here
// once (see DashboardDates), so the views only lay things out.

/// One point of a chart.
struct ChartPoint: Identifiable, Sendable, Equatable {
    let id: Int
    let time: Date
    let value: Double
    /// The wall-clock minute, "2026-11-16T03:10", for wording.
    let iso: String
    /// Points with the same segment are joined by a line; a gap of more than 90 minutes starts a new
    /// one, so a chart never draws a line across missing readings (see DashboardDates.points).
    var segment: Int = 0
}

extension DailyScores {
    /// What Readiness rests on (`ScoreBasis`): the parts that counted, HRV and resting heart rate marked when they were
    /// scored against the normal range and not the 14 days before, and the person's own yardsticks.
    var readinessBasis: ScoreBasis {
        let methods = ["hrv": readiness.ranges?.hrv.method, "resting_hr": readiness.ranges?.restingHR.method]
        return ScoreBasis(
            parts: Set(readiness.parts.map {
                (methods[$0.name] ?? nil) == ContributorMethod.normalRange ? ScoreBasis.rangePart($0.name) : $0.name
            }),
            own: Set(ownYardsticks.map(\.rawValue)),
            scoreWithOnly: Dictionary(uniqueKeysWithValues: readinessWithOnly.map { (Set($0.key.map(\.rawValue)), $0.value) }))
    }
}

/// One score card: the score, its contributors and the one-line reason.
struct ScoreBlock: Sendable, Equatable {
    struct Part: Identifiable, Sendable, Equatable {
        var id: String { name }
        let name: String
        let value: Int
    }

    let score: Int?
    let parts: [Part]
    let insight: String
    /// A line under a contributor, by part name: Readiness's HRV and resting heart rate against the
    /// normal range ("Within your usual range · 7-night average 45.2 ms (usual 42.1–48.3)").
    let notes: [String: String]
    /// The "How Readiness works" disclosure at the bottom of the card: its title and paragraphs.
    let methodTitle: String?
    let method: [String]
    /// Contributors the insight names as outside their normal range (`Scores.flaggedParts`): always
    /// among the rows shown above "All contributors".
    let flagged: [String]
    /// Readiness only: how much of the score rests on readings, when part of its weight had none
    /// (`ScoreConfidence.readiness`).
    let confidence: ScoreConfidence?
    /// Readiness only: what it rests on (`DailyScores.readinessBasis`).
    let basis: ScoreBasis?

    init(score: Int?, parts: [ScorePart], insight: String, notes: [String: String] = [:],
         methodTitle: String? = nil, method: [String] = [], flagged: [String] = [],
         confidence: ScoreConfidence? = nil, basis: ScoreBasis? = nil) {
        self.score = score
        self.parts = parts.map { Part(name: $0.name, value: $0.value) }
        // The reason arrives worded ("7h 05m asleep."): shown with the phone's own gap ("7 h 05 m").
        self.insight = Wording.spacedDurations(insight)
        self.notes = notes
        self.methodTitle = methodTitle
        self.method = method
        self.flagged = flagged
        self.confidence = confidence
        self.basis = basis
    }
}

/// Last night: the hypnogram's stages and their totals.
struct NightBlock: Sendable, Equatable {
    struct Span: Identifiable, Sendable, Equatable {
        let id: Int
        let stage: String
        let start: Date
        let end: Date
        let minutes: Int
    }

    let startISO: String
    let endISO: String
    let start: Date
    let end: Date
    let spans: [Span]
    /// Minutes per stage name.
    let totals: [String: Int]
    /// Light + deep + REM.
    let asleep: Int
}

/// A night's start and end as stored times.
struct NightTimes: Sendable, Equatable {
    let startISO: String
    let endISO: String
}

/// What the "Correct the sleep times" sheet offers for a night.
struct SleepTimeChoices: Sendable, Equatable {
    let starts: [WallMinute]
    let ends: [WallMinute]
    /// The times the page shows now.
    let start: WallMinute
    let end: WallMinute
    let recordedStart: WallMinute
    let recordedEnd: WallMinute
}

/// One vital: the value, the person's 14-day average, and how they compare, worked out once here (off the main
/// thread) so the Vitals card and the strip under Today's score rings always say the same thing.
struct VitalBlock: Identifiable, Sendable, Equatable {
    var id: String { kind.rawValue }
    let kind: VitalKind
    let value: Double?
    let mean: Double?
    let sd: Double?
    /// The Vitals card's line: "3 bpm below your 14-day average 55".
    let comparison: VitalComparison
    /// The strip's tiny line: "↓3", "↑2", "same" (as the 14-day average), or nil (no value, or still
    /// calibrating).
    let short: String?

    init(kind: VitalKind, value: Double?, mean: Double?, sd: Double?) {
        self.kind = kind
        self.value = value
        self.mean = mean
        self.sd = sd
        comparison = VitalComparison.compare(kind, value: value, mean: mean, sd: sd)
        short = VitalComparison.short(kind, value: value, mean: mean)
    }

    /// The one VoiceOver sentence for this vital, also "Yours" on its explainer card. Worded when shown, in the
    /// units on screen, because the units can change while the day stays loaded.
    func spoken(_ units: UnitSystem) -> String {
        VitalComparison.spoken(kind, value: value, mean: mean, sd: sd, units: units)
    }
}

/// Everything the cards show for the chosen day.
struct DayPage: Sendable, Equatable {
    let iso: String
    let sleep: ScoreBlock
    let readiness: ScoreBlock
    let activity: ScoreBlock
    let calibrating: Bool
    let nights: Int
    let night: NightBlock?
    let overnightHR: [ChartPoint]
    let lowestHR: ChartPoint?
    let vitals: [VitalBlock]
    /// The vitals strip under the score rings: resting heart rate, HRV, skin temperature and blood
    /// oxygen, the same blocks as `vitals` (not read twice).
    var stripVitals: [VitalBlock] {
        VitalKind.strip.compactMap { kind in vitals.first { $0.kind == kind } }
    }
    let steps: Int?
    let distanceM: Int?
    let activeHours: Int?
    let kcal: Double?
    let hourly: [Int]?
    /// The day's own stress, HRV and skin temperature readings (00:00 to midnight after), the same rows
    /// as the Mac's "Through the day" chart. Only the overnight heart rate reaches back to 18:00.
    let stress: [ChartPoint]
    let hrv: [ChartPoint]
    let temp: [ChartPoint]
    /// The day's own heart rate readings (00:00 to midnight after), for the Activity card's cardio load
    /// line only; no chart draws them.
    let dayHR: [ChartPoint]
    /// The day's midnight and the midnight after: the "Through the day" charts' range.
    let windowStart: Date
    let windowEnd: Date
    /// Sleep debt and regularity over the 7 nights up to this day; set by the store after the page is
    /// built (nil in sample pages and when the read failed).
    var balance: SleepBalance? = nil
    /// The ring's own times of a night whose times the person corrected; set by the store.
    var recordedNight: NightTimes? = nil
    /// Today's page only: the hourly steps of the 14 days before, for the step pace line; set by the store.
    var stepHistory: [HourlyStepDay]? = nil
    /// The morning note's body rule for this day (`DashboardDay.bodySignals`): no bedtime line then.
    let bodySignals: Bool
    /// What the morning note and the Sleep card say about tonight's bedtime (`DashboardDay.bedtimeHint`), for
    /// the bedtime line.
    let bedtimeHint: BedtimeHint
    /// The early-warning nudge for this day (`DashboardDay.drift`), or nil.
    let drift: BodyDrift?

    init(_ d: DashboardDay, intraday i: DayIntraday) {
        let s = d.scores
        let m = s.metrics
        iso = d.date.iso
        sleep = ScoreBlock(score: s.sleep.score, parts: s.sleep.parts, insight: d.insights.sleep)
        readiness = ScoreBlock(score: s.readiness.score, parts: s.readiness.parts, insight: d.insights.readiness,
                               notes: d.rangeText, methodTitle: DashboardWording.readinessMethodTitle,
                               method: DashboardWording.readinessMethod,
                               flagged: Scores.flaggedParts(s.readiness.ranges),
                               confidence: ScoreConfidence.readiness(score: s.readiness.score,
                                                                     parts: s.readiness.parts,
                                                                     calibrating: s.readiness.calibrating),
                               basis: s.readinessBasis)
        activity = ScoreBlock(score: s.activity.score, parts: s.activity.parts, insight: DashboardWording.activityInsight(d.insights.activity))
        calibrating = s.readiness.calibrating
        nights = s.readiness.nights
        if let n = d.night, let start = DashboardDates.date(n.start), let end = DashboardDates.date(n.end) {
            var spans: [NightBlock.Span] = []
            for (k, st) in n.stages.enumerated() {
                guard let a = DashboardDates.date(st.start) else { continue }
                spans.append(NightBlock.Span(id: k, stage: st.stage, start: a,
                                             end: a.addingTimeInterval(Double(st.minutes) * 60), minutes: st.minutes))
            }
            var totals: [String: Int] = [:]
            for t in d.stageTotals { totals[t.stage] = t.minutes }
            night = NightBlock(startISO: n.start.iso, endISO: n.end.iso, start: start, end: end, spans: spans,
                               totals: totals,
                               asleep: (totals["light"] ?? 0) + (totals["deep"] ?? 0) + (totals["rem"] ?? 0))
        } else {
            night = nil
        }
        let overnight = i.overnightHR(night: d.night)
        let hrPoints = DashboardDates.points(overnight)
        overnightHR = hrPoints
        lowestHR = DayIntraday.lowest(overnight).flatMap { low in hrPoints.first { $0.iso == low.time.iso } }
        let b = d.baseline
        vitals = [
            VitalBlock(kind: .restingHR, value: m.restingHR, mean: b.restingHR?.mean, sd: b.restingHR?.sd),
            VitalBlock(kind: .hrv, value: m.hrvNight, mean: b.hrvNight?.mean, sd: b.hrvNight?.sd),
            VitalBlock(kind: .temperature, value: m.tempNight, mean: b.tempNight?.mean, sd: b.tempNight?.sd),
            VitalBlock(kind: .spo2, value: m.spo2Night, mean: b.spo2Night?.mean, sd: b.spo2Night?.sd),
            VitalBlock(kind: .stress, value: m.stressDay, mean: b.stressDay?.mean, sd: b.stressDay?.sd),
        ]
        steps = m.steps
        distanceM = m.distanceM
        activeHours = m.activeHours
        kcal = i.kcal
        hourly = i.stepsHourly
        // The Mac's dayChart keeps only readings dated on the chosen day (`t.slice(0,10) === day`).
        let day = d.date
        let inDay = { (series: [Sample]) in DashboardDates.points(series.filter { $0.time.ringDay == day }) }
        stress = inDay(i.stress)
        hrv = inDay(i.hrv)
        temp = inDay(i.temp)
        dayHR = inDay(i.hr)
        let midnight = DashboardDates.date(day.midnight) ?? Date(timeIntervalSince1970: 0)
        windowStart = midnight
        windowEnd = midnight.addingTimeInterval(86_400)
        bodySignals = d.bodySignals
        bedtimeHint = d.bedtimeHint
        drift = d.drift
    }
}

/// One day of the trend charts. The trends are drawn against one label per day with data, as the
/// Mac draws them ("9 Nov"), so a "7 days" chart is the last 7 days with data, labelled as such.
struct TrendDay: Identifiable, Sendable, Equatable {
    var id: String { iso }
    let iso: String
    /// "9 Nov", in the phone's order.
    let label: String
    let sleep: Int?
    let readiness: Int?
    /// What Readiness rests on (`DailyScores.readinessBasis`).
    let readinessBasis: ScoreBasis
    /// Readiness by its parts, for Ask Raavu.
    let askReadiness: AskReadiness?
    var activity: Int?
    let restingHR: Double?
    let hrv: Double?
    let temp: Double?
    let spo2: Double?
    let stress: Double?
    let steps: Int?
    /// The length of the night that ended on this day, start to end of the sleep record (Daily tags).
    let nightMinutes: Int?
    /// Sleep record start/end minutes of day (0..<1440) and asleep minutes (light + deep + REM), for weekend sleep comparison.
    let bedtimeMinute: Int?
    let wakeMinute: Int?
    let asleepMinutes: Int?
    /// The 14-day range (mean ± 1 SD of the 14 days before), once there is a 14-day average.
    let restingBand: ClosedRange<Double>?
    let hrvBand: ClosedRange<Double>?
    let tempBand: ClosedRange<Double>?

    init(_ d: DashboardDay) {
        let m = d.scores.metrics
        iso = d.date.iso
        label = DashboardWording.shortDate(d.date.iso)
        sleep = d.scores.sleep.score
        readiness = d.scores.readiness.score
        readinessBasis = d.scores.readinessBasis
        askReadiness = ScorePoints.compute(score: d.scores.readiness.score,
                                           parts: d.scores.readiness.parts.map { (name: $0.name, value: $0.value) })
            .map { AskReadiness(points: $0, basis: d.scores.readinessBasis) }
        activity = d.scores.activity.score
        restingHR = m.restingHR
        hrv = m.hrvNight
        temp = m.tempNight
        spo2 = m.spo2Night
        stress = m.stressDay
        steps = m.steps
        nightMinutes = d.night?.lengthMinutes
        bedtimeMinute = d.night?.start.minuteOfDay
        wakeMinute = d.night?.end.minuteOfDay
        let stageMap = Dictionary(d.stageTotals.map { ($0.stage, $0.minutes) }, uniquingKeysWith: { _, last in last })
        let asleepTotal = (stageMap["light"] ?? 0) + (stageMap["deep"] ?? 0) + (stageMap["rem"] ?? 0)
        asleepMinutes = asleepTotal > 0 ? asleepTotal : nil
        restingBand = TrendDay.band(d.baseline.restingHR)
        hrvBand = TrendDay.band(d.baseline.hrvNight)
        tempBand = TrendDay.band(d.baseline.tempNight)
    }

    static func band(_ s: BaselineStat?) -> ClosedRange<Double>? {
        guard let s else { return nil }
        let sd = max(s.sd, 0.0001)
        return (s.mean - sd)...(s.mean + sd)
    }
}

/// One day as the weekly summary reads it (RingDiaryCore's WeekDay, which does not know RingKit): plain
/// field copies, each argument on its own line and named like its source, so a test can check the pairs
/// (tests/test_week_review_docs.py). Readiness counts as learning when its HRV or resting heart rate
/// range was learning that day, and on a day without ranges (scored on version 1, like a learning day);
/// a range in the "missing" state does not.
extension WeekDay {
    init(_ d: DashboardDay) {
        let m = d.scores.metrics
        self.init(
            iso: d.date.iso,
            hasData: d.hasData,
            sleep: d.scores.sleep.score,
            readiness: d.scores.readiness.score,
            readinessCalibrating: d.scores.readiness.calibrating,
            readinessLearning: d.scores.readiness.ranges.map { $0.hrv.state == .learning || $0.restingHR.state == .learning } ?? true,
            readinessParts: d.scores.readinessBasis.parts,
            activity: d.scores.activity.score,
            steps: m.steps,
            restingHR: m.restingHR,
            hrvNight: m.hrvNight,
            nightMinutes: d.night?.lengthMinutes,
            nightStartMinute: d.night?.start.minuteOfDay,
            nightEndMinute: d.night?.end.minuteOfDay,
            stageMinutes: Dictionary(d.stageTotals.map { ($0.stage, $0.minutes) }, uniquingKeysWith: +)
        )
    }
}

/// One row of the battery card's Nights list: the night that ended on the morning of `id`.
struct BatteryNightItem: Identifiable, Sendable, Equatable {
    /// The morning's day, "2026-11-17".
    let id: String
    /// The two readings' wall-clock minutes (the clock of the device that took them), "2026-11-16T22:41".
    let start: String
    let end: String
    let startPercent: Int
    let endPercent: Int
    /// % per hour, or nil with a `reason` ("charging", "rose", "after-charge", "low", "short").
    let rate: Double?
    let reason: String?
}

/// The battery card.
struct BatteryPage: Sendable, Equatable {
    let levels: [ChartPoint]
    let label: String
    let lastPercent: Int?
    /// The latest battery reading's own wall-clock minute, for its age (`WallMinute.age`). Never worked
    /// out from `levels`: their `time` is a chart coordinate, the wall clock read as UTC.
    let lastReading: WallMinute?
    /// Whether the latest reading in the window said the ring was charging (nil: it did not say), and that
    /// reading's minute, for the evening charge reminder (`SmartNudgePolicy.chargingConfirmed`).
    let lastCharging: Bool?
    let lastChargingReading: WallMinute?
    let rate: Double?
    let hoursLeft: Double?
    let daysLeft: Double?
    let warn: Bool
    /// The warning is about the level chart's last point (`BatteryOverview.chargeSoonAtLastLevel`).
    let chargeSoonAtLastLevel: Bool
    let drain: [ChartPoint]
    /// From the first reading to the last (at least an hour), so the level and drain charts share one
    /// time axis.
    let span: ClosedRange<Date>
    /// The most recent `nightsShown` nights, newest first.
    let nights: [BatteryNightItem]
    static let nightsShown = 7

    /// How old the latest battery reading is at `now`, in minutes, with both read on the ring's wall
    /// clock in the phone's time zone (`WallMinute.age`); nil without a reading.
    func minutesSinceLastReading(now: Date) -> Int? {
        lastReading.flatMap { $0.age(at: now, timeZone: .current) }
    }

    /// Whether the ring is known to be charging at `now` (issue 146): the latest reading said so and is
    /// fresh. Unknown or old gives false.
    func chargingConfirmed(now: Date) -> Bool {
        SmartNudgePolicy.chargingConfirmed(latestCharging: lastCharging,
                                           minutesSinceReading: lastChargingReading.flatMap {
                                               $0.age(at: now, timeZone: .current)
                                           })
    }

    init(_ b: BatteryOverview) {
        let dated = b.levels.compactMap { l in DashboardDates.date(l.time).map { (time: $0, value: l.percent, iso: l.time.iso) } }
        let points = zip(dated, BatteryWording.levelPoints(dated.map { (time: $0.time, value: $0.value) })).enumerated().map {
            ChartPoint(id: $0, time: $1.1.time, value: $1.1.value, iso: $1.0.iso, segment: $1.1.segment)
        }
        levels = points
        chargeSoonAtLastLevel = b.chargeSoonAtLastLevel
        label = b.label
        lastPercent = b.lastPercent
        lastReading = b.levels.map(\.time).max()
        lastCharging = b.lastCharging
        lastChargingReading = b.lastReadingTime
        rate = b.projection.ratePercentPerHour
        hoursLeft = b.projection.hoursLeft
        daysLeft = b.projection.daysLeft
        warn = b.projection.warn
        drain = b.drainRates.enumerated().compactMap { k, r in
            DashboardDates.date(r.midpoint.minute).map {
                ChartPoint(id: k, time: $0.addingTimeInterval(Double(r.midpoint.second)), value: r.percentPerHour,
                           iso: r.midpoint.minute.iso)
            }
        }
        nights = b.nights.suffix(BatteryPage.nightsShown).reversed().map {
            BatteryNightItem(id: $0.day.iso, start: $0.start.iso, end: $0.end.iso, startPercent: $0.startPercent,
                             endPercent: $0.endPercent, rate: $0.percentPerHour, reason: $0.reason)
        }
        let times = (levels + drain).map(\.time)
        let first = times.min() ?? Date(timeIntervalSince1970: 0)
        span = first...max(times.max() ?? first, first.addingTimeInterval(3600))
    }
}

extension DayPage {
    /// The Ring tab's wake-up time minus the sleep need Sleep debt uses (`TonightBedtime.line`), for the Last
    /// night card and the evening's "Lights out by" card. Nil without Sleep debt's nights, and nil for a
    /// `wakeMinute` of nil (any page but today's).
    func tonightBedtime(wakeMinute: Int?) -> TonightBedtime.Line? {
        guard let b = balance else { return nil }
        let advice: TonightBedtime.Advice
        switch bedtimeHint {
        case .none: advice = .none
        case .earlier: advice = .earlier
        case .usualTime: advice = .usualTime
        }
        return TonightBedtime.line(wakeMinute: wakeMinute, needMinutes: b.needMinutes, debtMinutes: b.debtMinutes,
                                   bodySignals: bodySignals, advice: advice, lastBedISO: night?.startISO)
    }
}

/// The day list, the trends and the battery: what does not depend on the chosen day.
struct DashboardIndex: Sendable, Equatable {
    /// The phone's "today", as the wall clock says it.
    let today: String
    /// Days with data in the last 30 (today always), oldest first.
    let days: [String]
    let trends: [TrendDay]
    let battery: BatteryPage
}

/// Chart positions for the ring's wall-clock minutes. The ring's clock has no time zone, so a minute is
/// placed by its wall-clock offset (its minutes since 1970 read as UTC), never converted through this
/// phone's time zone: on the spring-forward night the ring still records 02:00–02:59, which do not
/// exist in the phone's zone and would land on top of the real 03:xx readings. Every chart that plots
/// these dates reads them back with `calendar`, `clock` and `dayMonth`, all in UTC, so the labels show
/// the ring's own clock.
enum DashboardDates {
    static let utc = TimeZone(identifier: "UTC")!

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = utc
        return c
    }()

    /// "03:00", the ring's clock: an axis label in the style of every other time on the screen
    /// ("22:59 → 05:35", "Lowest 50 bpm at 02:29").
    static func clock(_ date: Date) -> String {
        ClockText.hour(calendar.component(.hour, from: date))
    }
    /// "9 Nov", the ring's calendar day.
    static let dayMonth = Date.FormatStyle(timeZone: utc).day().month(.abbreviated)

    static func date(_ minute: WallMinute) -> Date? {
        Date(timeIntervalSince1970: TimeInterval(minute.minutesSince1970) * 60)
    }

    /// Sample mode only (screenshots): the moment the screenshots pretend it is, the same 08:15 as the
    /// simulator's status bar, so the "now" line and "In progress" agree with the clock on screen. Nil on
    /// a real phone.
    static var fixedNow: Date? = nil

    /// The hour of the day of `now` (the moment now by default) on the same wall clock as "today" (8.5 is
    /// 08:30): the steps chart's "now" line and the start of its "not synced yet" shading. Worked out from
    /// the wall-clock minute, never from the phone's own calendar. ("In progress" is judged by the time
    /// today's steps were read, `DashboardWording.activityInProgress`.)
    static func nowHour(_ now: Date? = nil) -> Double {
        Double(nowMinute(now)) / 60
    }

    /// The minute of the day of `now` (the moment now by default) on the same wall clock as "today" (510 is
    /// 08:30): `nowHour` in minutes, and where the Daily tags card's taps go before the wake-up time.
    static func nowMinute(_ now: Date? = nil) -> Int {
        guard let minute = WallMinute(instant: now ?? fixedNow ?? Date(), timeZone: .current) else { return 0 }
        let perDay = WallMinute.perDay
        return ((minute.minutesSince1970 % perDay) + perDay) % perDay
    }

    /// The wall-clock day of `date` ("2026-11-16"), on the same clock as "today".
    static func wallDay(_ date: Date) -> String? {
        WallMinute(instant: date, timeZone: .current)?.ringDay.iso
    }

    /// A gap longer than this between two readings breaks the line.
    static let gapSeconds: TimeInterval = 90 * 60

    static func points(_ samples: [Sample]) -> [ChartPoint] {
        var out: [ChartPoint] = []
        var segment = 0
        for (k, s) in samples.enumerated() {
            guard let t = date(s.time) else { continue }
            if let previous = out.last, t.timeIntervalSince(previous.time) > gapSeconds { segment += 1 }
            out.append(ChartPoint(id: k, time: t, value: s.value, iso: s.time.iso, segment: segment))
        }
        return out
    }
}
