import Foundation

// WellnessInsights: three local-only, deterministic wellness summaries built over data Raavu already
// records on-device:
// 1. DataCoverageCalendar: 7-day measurement quality matrix (Sleep, HR, HRV, Steps, Temp) with tap details.
// 2. StepPaceComparison: time-of-day step pace vs. usual weekday/weekend pace + end-of-day estimate.
// 3. WeekendSleepComparison: weekday vs. weekend bedtime, wake time, and sleep length.
// Pure wellness arithmetic; no network, no Bluetooth, no score changes, no medical claims.

// MARK: - 1. Data coverage calendar

public enum CoverageMetric: String, CaseIterable, Identifiable, Sendable {
    case sleep
    case restingHR
    case hrv
    case steps
    case temperature

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .sleep: return "Sleep"
        case .restingHR: return "HR"
        case .hrv: return "HRV"
        case .steps: return "Steps"
        case .temperature: return "Temp"
        }
    }

    public var fullLabel: String {
        switch self {
        case .sleep: return "Sleep"
        case .restingHR: return "Resting heart rate"
        case .hrv: return "HRV"
        case .steps: return "Steps"
        case .temperature: return "Skin temperature"
        }
    }
}

public enum CoverageState: String, Equatable, Sendable {
    /// Expected measurement recorded for the day.
    case recorded
    /// Partial or low-coverage reading (e.g., short sleep session or zero steps).
    case partial
    /// No reading recorded for this metric on this day.
    case missing

    public var label: String {
        switch self {
        case .recorded: return "Recorded"
        case .partial: return "Partial"
        case .missing: return "Missing"
        }
    }
}

public struct CoverageDayInput: Equatable, Sendable {
    public let iso: String
    public let sleepMinutes: Int?
    public let hasSleepScore: Bool
    public let restingHR: Double?
    public let hrv: Double?
    public let steps: Int?
    public let temperature: Double?

    public init(
        iso: String,
        sleepMinutes: Int?,
        hasSleepScore: Bool,
        restingHR: Double?,
        hrv: Double?,
        steps: Int?,
        temperature: Double?
    ) {
        self.iso = iso
        self.sleepMinutes = sleepMinutes
        self.hasSleepScore = hasSleepScore
        self.restingHR = restingHR
        self.hrv = hrv
        self.steps = steps
        self.temperature = temperature
    }
}

public struct CoverageCell: Equatable, Identifiable, Sendable {
    public var id: String { "\(metric.rawValue)-\(iso)" }
    public let metric: CoverageMetric
    public let iso: String
    public let weekdayShort: String
    public let state: CoverageState
    public let explanation: String
}

public struct CoverageRow: Equatable, Identifiable, Sendable {
    public var id: String { metric.rawValue }
    public let metric: CoverageMetric
    public let cells: [CoverageCell]
}

public struct CoverageGrid: Equatable, Sendable {
    public let dayHeaders: [(iso: String, weekdayShort: String)]
    public let rows: [CoverageRow]
    public let recordedCount: Int
    public let totalCells: Int
    public let coveragePercent: Int
    public let summaryLine: String

    /// The cell the person tapped, looked up again in this grid, so its words follow the units and new data.
    /// Nil once its day has left the grid.
    public func cell(id: CoverageCell.ID?) -> CoverageCell? {
        id.flatMap { id in rows.lazy.flatMap(\.cells).first { $0.id == id } }
    }

    public static func == (lhs: CoverageGrid, rhs: CoverageGrid) -> Bool {
        lhs.rows == rhs.rows
            && lhs.recordedCount == rhs.recordedCount
            && lhs.totalCells == rhs.totalCells
            && lhs.coveragePercent == rhs.coveragePercent
            && lhs.summaryLine == rhs.summaryLine
            && lhs.dayHeaders.map(\.iso) == rhs.dayHeaders.map(\.iso)
            && lhs.dayHeaders.map(\.weekdayShort) == rhs.dayHeaders.map(\.weekdayShort)
    }
}

public enum DataCoverageCalendar {
    private static let weekdayLabels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    static func shortWeekday(_ iso: String) -> String {
        guard let wd = IsoDay.weekday(iso), wd >= 0, wd < 7 else { return "" }
        return weekdayLabels[wd]
    }

    /// Builds a coverage matrix for the `windowDays` calendar days ending on `throughISO` (oldest first).
    public static func build(days: [CoverageDayInput], throughISO: String, windowDays: Int = 7,
                             units: UnitSystem = .metric, locale: Locale = .current) -> CoverageGrid {
        let count = max(1, min(30, windowDays))
        var byDay: [String: CoverageDayInput] = [:]
        for d in days { byDay[d.iso] = d }

        let targetDays: [String]
        if let endNum = IsoDay.days(throughISO) {
            targetDays = ((endNum - count + 1)...endNum).compactMap(IsoDay.iso)
        } else {
            targetDays = Array(days.map(\.iso).suffix(count))
        }

        let headers = targetDays.map { (iso: $0, weekdayShort: shortWeekday($0)) }
        var recorded = 0
        var total = 0

        let rows: [CoverageRow] = CoverageMetric.allCases.map { metric in
            let cells: [CoverageCell] = targetDays.map { iso in
                let input = byDay[iso]
                let (state, explanation) = evaluate(metric: metric, iso: iso, input: input, units: units, locale: locale)
                total += 1
                if state == .recorded { recorded += 1 }
                return CoverageCell(
                    metric: metric,
                    iso: iso,
                    weekdayShort: shortWeekday(iso),
                    state: state,
                    explanation: explanation
                )
            }
            return CoverageRow(metric: metric, cells: cells)
        }

        let pct = total > 0 ? Int((Double(recorded) / Double(total) * 100.0).rounded()) : 0
        let summary = "\(recorded) of \(total) readings recorded over the last \(targetDays.count) days (\(pct)%)."
        return CoverageGrid(
            dayHeaders: headers,
            rows: rows,
            recordedCount: recorded,
            totalCells: total,
            coveragePercent: pct,
            summaryLine: summary
        )
    }

    private static func evaluate(metric: CoverageMetric, iso: String, input: CoverageDayInput?,
                                 units: UnitSystem, locale: Locale) -> (CoverageState, String) {
        let dayLabel = DashboardWording.shortDate(iso, locale: locale)
        guard let input else {
            return (.missing, "\(metric.fullLabel) on \(dayLabel): no data recorded. Wear the ring and sync to fill this day.")
        }
        switch metric {
        case .sleep:
            if let mins = input.sleepMinutes, TagComparison.nightMinutes.contains(mins), input.hasSleepScore {
                let dur = Wording.duration(minutes: mins) ?? "\(mins)\(Wording.unitGap)m"
                return (.recorded, "Sleep on \(dayLabel): \(dur) in bed recorded.")
            }
            if let mins = input.sleepMinutes, mins > 0 {
                let dur = Wording.duration(minutes: mins) ?? "\(mins)\(Wording.unitGap)m"
                return (.partial, "Sleep on \(dayLabel): partial record (\(dur)). Check ring fit overnight.")
            }
            return (.missing, "Sleep on \(dayLabel): no overnight sleep record found. Wear the ring overnight and sync in the morning.")

        case .restingHR:
            if let hr = input.restingHR, hr > 0 {
                return (.recorded, "Resting heart rate on \(dayLabel): \(Int(hr.rounded())) bpm recorded.")
            }
            return (.missing, "Resting heart rate on \(dayLabel): no overnight heart rate reading. Check ring fit or automatic HR logging.")

        case .hrv:
            if let hrv = input.hrv, hrv > 0 {
                return (.recorded, "HRV on \(dayLabel): \(Int(hrv.rounded())) ms recorded.")
            }
            return (.missing, "HRV on \(dayLabel): no overnight HRV reading. Make sure HRV logging is enabled in the Ring tab.")

        case .steps:
            if let steps = input.steps, steps > 0 {
                let text = Wording.steps(steps) ?? "\(steps)"
                return (.recorded, "Steps on \(dayLabel): \(text) steps recorded.")
            }
            if input.steps == 0 {
                return (.partial, "Steps on \(dayLabel): 0 steps logged. The ring may not have been worn during the day.")
            }
            return (.missing, "Steps on \(dayLabel): no step record found. Sync the ring to fetch daily steps.")

        case .temperature:
            if let temp = input.temperature, temp > 0 {
                let text = UnitFormatting.temperature(celsius: temp, system: units)
                return (.recorded, "Skin temperature on \(dayLabel): \(text) recorded.")
            }
            return (.missing, "Skin temperature on \(dayLabel): no overnight temperature reading recorded.")
        }
    }
}

// MARK: - 2. Time-of-day step pace comparison

public struct HourlyStepDay: Equatable, Sendable {
    public let iso: String
    /// 24 hourly step buckets (index 0 = 00:00..00:59 through index 23 = 23:00..23:59).
    public let hourly: [Int]

    public init(iso: String, hourly: [Int]) {
        self.iso = iso
        self.hourly = hourly
    }
}

public struct StepPaceSummary: Equatable, Sendable {
    public let throughHour: Int
    public let stepsSoFar: Int
    public let usualByNow: Int
    /// Signed difference: `stepsSoFar - usualByNow`.
    public let delta: Int
    /// Projected end-of-day total rounded to nearest 100 steps.
    public let projectedTotal: Int
    /// True when compared specifically against weekdays (Mon-Fri) or weekends (Sat-Sun).
    public let matchedDayType: Bool
    public let isWeekend: Bool
    public let sampleDays: Int
    /// Busiest hour so far today (0...throughHour), nil if 0 steps so far.
    public let mostActiveHour: Int?
    public let summaryLine: String
}

public enum StepPaceComparison {
    /// Minimum prior days with recorded steps required to estimate usual pace.
    public static let minBaselineDays = 3
    /// Differences smaller than this read as "Right on your usual pace".
    public static let steadyBandSteps = 150

    public static func isWeekend(_ iso: String) -> Bool {
        guard let wd = IsoDay.weekday(iso) else { return false }
        return wd >= 5
    }

    /// Compares today's cumulative steps through `throughHour` (6...21) against prior days at the same hour.
    public static func compute(
        todayISO: String,
        todayHourly: [Int],
        throughHour: Int,
        history: [HourlyStepDay]
    ) -> StepPaceSummary? {
        guard todayHourly.count == 24, (6...21).contains(throughHour) else { return nil }
        let validHistory = history.filter { day in
            day.iso != todayISO && day.hourly.count == 24 && day.hourly.reduce(0, +) > 0
        }
        guard validHistory.count >= minBaselineDays else { return nil }

        let weekend = isWeekend(todayISO)
        let sameType = validHistory.filter { isWeekend($0.iso) == weekend }
        let useMatched = sameType.count >= minBaselineDays
        let baseline = useMatched ? sameType : validHistory

        let stepsSoFar = todayHourly[0...throughHour].reduce(0, +)
        let usualSoFarValues = baseline.map { Double($0.hourly[0...throughHour].reduce(0, +)) }
        let usualRemainingValues = baseline.map { h -> Double in
            guard throughHour + 1 < 24 else { return 0.0 }
            return Double(h.hourly[(throughHour + 1)..<24].reduce(0, +))
        }

        let usualByNow = Int(WeekReview.mean(usualSoFarValues).rounded())
        let usualRemaining = Int(WeekReview.mean(usualRemainingValues).rounded())
        let delta = stepsSoFar - usualByNow
        let rawProjected = max(stepsSoFar, stepsSoFar + usualRemaining)
        let projectedTotal = Int((Double(rawProjected) / 100.0).rounded()) * 100

        var bestHour: Int? = nil
        var bestCount = 0
        for h in 0...throughHour where todayHourly[h] > bestCount {
            bestCount = todayHourly[h]
            bestHour = h
        }

        let dayKind = useMatched ? (weekend ? "weekend" : "weekday") : ""
        let usualPhrase = dayKind.isEmpty ? "usual pace" : "usual \(dayKind) pace"
        let projText = Wording.steps(projectedTotal) ?? "\(projectedTotal)"
        let pacePart: String
        if abs(delta) < steadyBandSteps {
            pacePart = "Right on your \(usualPhrase)"
        } else if delta > 0 {
            let diffText = Wording.steps(delta) ?? "\(delta)"
            pacePart = "\(diffText) steps ahead of your \(usualPhrase)"
        } else {
            let diffText = Wording.steps(-delta) ?? "\(-delta)"
            pacePart = "\(diffText) steps behind your \(usualPhrase)"
        }
        let summary = "\(pacePart) (on track for ~\(projText) steps)."

        return StepPaceSummary(
            throughHour: throughHour,
            stepsSoFar: stepsSoFar,
            usualByNow: usualByNow,
            delta: delta,
            projectedTotal: projectedTotal,
            matchedDayType: useMatched,
            isWeekend: weekend,
            sampleDays: baseline.count,
            mostActiveHour: bestHour,
            summaryLine: summary
        )
    }
}

// MARK: - 3. Weekend vs. weekday sleep comparison

public struct SleepTimingDay: Equatable, Sendable {
    /// Wake day ("YYYY-MM-DD"): Mon-Fri wake days are weekday nights; Sat-Sun wake days are weekend nights.
    public let iso: String
    /// Bedtime minute of day (0..<1440).
    public let bedtimeMinute: Int
    /// Wake-up minute of day (0..<1440).
    public let wakeMinute: Int
    /// Total time in bed in minutes.
    public let inBedMinutes: Int
    /// Time asleep (light + deep + REM) in minutes, when known.
    public let asleepMinutes: Int?

    public init(iso: String, bedtimeMinute: Int, wakeMinute: Int, inBedMinutes: Int, asleepMinutes: Int? = nil) {
        self.iso = iso
        self.bedtimeMinute = bedtimeMinute
        self.wakeMinute = wakeMinute
        self.inBedMinutes = inBedMinutes
        self.asleepMinutes = asleepMinutes
    }
}

public struct WeekendSleepSummary: Equatable, Sendable {
    public let weekdayBedtime: String
    public let weekendBedtime: String
    public let weekdayWake: String
    public let weekendWake: String
    public let weekdayDurationMinutes: Int
    public let weekendDurationMinutes: Int
    public let usesAsleepMinutes: Bool
    /// Weekend minus weekday bedtime in minutes (positive = later bedtime on weekends).
    public let bedtimeShiftMinutes: Int
    /// Weekend minus weekday wake time in minutes (positive = later wake time on weekends).
    public let wakeShiftMinutes: Int
    /// Weekend minus weekday sleep duration in minutes (positive = longer on weekends).
    public let durationShiftMinutes: Int
    public let weekdayNights: Int
    public let weekendNights: Int
    public let summaryLine: String
}

public enum WeekendSleepComparison {
    public static let minWeekdayNights = 4
    public static let minWeekendNights = 2

    /// Compares weekday (Mon-Fri wake day) vs. weekend (Sat-Sun wake day) sleep timing and length.
    public static func compute(days: [SleepTimingDay]) -> WeekendSleepSummary? {
        let usable = days.filter { TagComparison.nightMinutes.contains($0.inBedMinutes) && IsoDay.weekday($0.iso) != nil }
        let weekdays = usable.filter { !StepPaceComparison.isWeekend($0.iso) }
        let weekends = usable.filter { StepPaceComparison.isWeekend($0.iso) }
        guard weekdays.count >= minWeekdayNights, weekends.count >= minWeekendNights else { return nil }

        // Shift bedtimes relative to noon (720) and wake times relative to 18:00 (1080) so midnight never splits them.
        func shiftedBed(_ m: Int) -> Int { ((m - 720) % 1440 + 1440) % 1440 }
        func shiftedWake(_ m: Int) -> Int { ((m - 1080) % 1440 + 1440) % 1440 }
        func unshiftBed(_ s: Int) -> Int { (s + 720) % 1440 }
        func unshiftWake(_ s: Int) -> Int { (s + 1080) % 1440 }

        func lowerMedian(_ values: [Int]) -> Int {
            let s = values.sorted()
            return s[(s.count - 1) / 2]
        }

        let wdBedShifted = lowerMedian(weekdays.map { shiftedBed($0.bedtimeMinute) })
        let weBedShifted = lowerMedian(weekends.map { shiftedBed($0.bedtimeMinute) })
        let wdWakeShifted = lowerMedian(weekdays.map { shiftedWake($0.wakeMinute) })
        let weWakeShifted = lowerMedian(weekends.map { shiftedWake($0.wakeMinute) })

        let wdBed = unshiftBed(wdBedShifted)
        let weBed = unshiftBed(weBedShifted)
        let wdWake = unshiftWake(wdWakeShifted)
        let weWake = unshiftWake(weWakeShifted)

        let bedShift = weBedShifted - wdBedShifted
        let wakeShift = weWakeShifted - wdWakeShifted

        let allHaveAsleep = weekdays.allSatisfy { ($0.asleepMinutes ?? 0) > 0 }
            && weekends.allSatisfy { ($0.asleepMinutes ?? 0) > 0 }
        let wdDur = Int(WeekReview.mean(weekdays.map { Double(allHaveAsleep ? ($0.asleepMinutes ?? $0.inBedMinutes) : $0.inBedMinutes) }).rounded())
        let weDur = Int(WeekReview.mean(weekends.map { Double(allHaveAsleep ? ($0.asleepMinutes ?? $0.inBedMinutes) : $0.inBedMinutes) }).rounded())
        let durShift = weDur - wdDur

        let summary = buildSummary(durShift: durShift, wakeShift: wakeShift, bedShift: bedShift)

        return WeekendSleepSummary(
            weekdayBedtime: clock(wdBed),
            weekendBedtime: clock(weBed),
            weekdayWake: clock(wdWake),
            weekendWake: clock(weWake),
            weekdayDurationMinutes: wdDur,
            weekendDurationMinutes: weDur,
            usesAsleepMinutes: allHaveAsleep,
            bedtimeShiftMinutes: bedShift,
            wakeShiftMinutes: wakeShift,
            durationShiftMinutes: durShift,
            weekdayNights: weekdays.count,
            weekendNights: weekends.count,
            summaryLine: summary
        )
    }

    private static func clock(_ minuteOfDay: Int) -> String {
        let m = ((minuteOfDay % 1440) + 1440) % 1440
        return ClockText.minute(m)
    }

    private static func buildSummary(durShift: Int, wakeShift: Int, bedShift: Int) -> String {
        var clauses: [String] = []
        if abs(durShift) >= 15 {
            let dur = DashboardWording.shortDuration(abs(durShift))
            clauses.append("sleep \(dur) \(durShift > 0 ? "longer" : "shorter")")
        }
        if abs(wakeShift) >= 20 {
            let dur = DashboardWording.shortDuration(abs(wakeShift))
            clauses.append("wake \(dur) \(wakeShift > 0 ? "later" : "earlier")")
        } else if abs(bedShift) >= 20 {
            let dur = DashboardWording.shortDuration(abs(bedShift))
            clauses.append("go to bed \(dur) \(bedShift > 0 ? "later" : "earlier")")
        }
        if clauses.isEmpty {
            return "Your weekend sleep schedule stays close to your weekday routine."
        }
        if clauses.count == 1 {
            return "On weekends you \(clauses[0]) than on weekdays."
        }
        return "On weekends you \(clauses[0]) and \(clauses[1]) than on weekdays."
    }
}
