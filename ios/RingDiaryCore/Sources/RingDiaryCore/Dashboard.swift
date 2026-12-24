import Foundation

/// Wording and small rules for the phone's dashboard (the Today screen's cards), the same choices as
/// the Mac's dashboard_template.html. Wellness wording only: every number says what it is and why.
public enum DashboardWording {
    // MARK: the Activity score's line

    /// The Activity score card's line as stored by an older Mac summary ("5,816 steps, 4,184 to go for 10,000.",
    /// "12,345 steps, goal reached.") rewritten in 0.5.2's words, which name 10,000 as the score's reference,
    /// not a goal (issue 23). Any other line, and nil, pass through unchanged.
    public static func activityInsight(_ stored: String?) -> String? {
        guard let s = stored, s.hasSuffix(" to go for 10,000.") || s.hasSuffix(" steps, goal reached.") else {
            return stored
        }
        guard let count = s.components(separatedBy: " steps").first,
              !count.isEmpty, count.allSatisfy({ $0.isNumber || $0 == "," }) else { return stored }
        return s.hasSuffix("goal reached.")
            ? count + " steps: the Activity score's steps part is full."
            : count + " steps. The Activity score's steps part is full at 10,000."
    }

    /// The same for a line that is always there.
    public static func activityInsight(_ stored: String) -> String {
        activityInsight(Optional(stored)) ?? stored
    }

    // MARK: the day picker

    /// "Today", "Yesterday", or the day as "Sat 14 Nov" in the order of `locale`.
    public static func dayTitle(_ iso: String, today: String, locale: Locale = .current) -> String {
        if iso == today { return "Today" }
        if let d = DayFormatters.parse(iso), let t = DayFormatters.parse(today),
           Int(t.timeIntervalSince(d).rounded()) == 86_400 {
            return "Yesterday"
        }
        return longDay(iso, locale: locale)
    }

    /// "2026-11-14" -> "Sat 14 Nov", in the order of `locale`. Falls back to the text itself.
    public static func longDay(_ iso: String, locale: Locale = .current) -> String {
        DayFormatters.format(iso, template: "EEE d MMM", locale: locale)
    }

    /// "2026-11-09" -> "9 Nov" (or "Nov 9", in the order of `locale`): a trend chart's day label.
    public static func shortDate(_ iso: String, locale: Locale = .current) -> String {
        DayFormatters.format(iso, template: "d MMM", locale: locale)
    }

    /// At most `count` of `labels`, evenly spaced and always with the last one: the trend charts'
    /// axis labels, so 30 days never crowd the axis.
    public static func axisLabels(_ labels: [String], count: Int = 6) -> [String] {
        guard count > 0, !labels.isEmpty else { return [] }
        if count == 1 { return [labels[labels.count - 1]] }
        guard labels.count > count else { return labels }
        let last = labels.count - 1
        var picked: [String] = []
        for k in 0..<count {
            let i = Int((Double(k) * Double(last) / Double(count - 1)).rounded())
            if picked.last != labels[i] { picked.append(labels[i]) }
        }
        return picked
    }

    /// The line under the day's title: "Mon 16 Nov · synced 07:42" for today, "Mon 16 Nov · updating…"
    /// while a sync runs, and the date alone for a past day. When the title already is the date
    /// ("Sat 14 Nov"), it is not repeated. Nil when there is nothing to add.
    public static func daySubtitle(_ iso: String, today: String, synced: String?, updating: Bool,
                                   locale: Locale = .current) -> String? {
        var parts: [String] = []
        let long = longDay(iso, locale: locale)
        if dayTitle(iso, today: today, locale: locale) != long { parts.append(long) }
        if iso == today {
            if updating {
                parts.append("updating…")
            } else if let synced {
                parts.append("synced " + synced)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The short form of `calibrating(nights:)`, for the small progress pill at the top of Today:
    /// "Calibrating · 2 of 3 nights · Readiness is a rough estimate until then". It keeps the honest
    /// words on screen. VoiceOver reads the full sentence.
    public static func calibratingShort(nights: Int) -> String {
        "Calibrating · \(max(0, min(nights, 3))) of 3 nights · Readiness is a rough estimate until then"
    }

    /// The morning note's first sentence and the rest, so Today can show the first one and a "More"
    /// button. A sentence ends at ". ", "! " or "? " (so "6.5" never splits). Without a break the whole
    /// text is the first sentence and the rest is empty.
    public static func firstSentence(_ text: String) -> (first: String, rest: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var best: String.Index?
        for mark in [". ", "! ", "? "] {
            if let r = trimmed.range(of: mark), best == nil || r.lowerBound < best! {
                best = r.lowerBound
            }
        }
        guard let end = best else { return (trimmed, "") }
        let cut = trimmed.index(after: end)
        return (String(trimmed[..<cut]),
                String(trimmed[cut...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: the score cards

    /// The contributors' plain names (the Mac's PART table).
    public static func partLabel(_ name: String) -> String {
        switch name {
        case "total": return "Total sleep"
        case "efficiency": return "Efficiency"
        case "deep": return "Deep sleep"
        case "rem": return "REM sleep"
        case "restfulness": return "Restfulness"
        case "timing": return "Timing"
        case "resting_hr": return "Resting heart rate"
        case "hrv": return "HRV balance"
        case "temperature": return "Skin temperature"
        case "sleep": return "Previous night"
        case "activity_balance": return "Activity balance"
        case "steps": return "Daily steps"
        case "movement": return "Move every hour"
        default: return name
        }
    }

    /// How a contributor bar is coloured: the score's own colour from 80, amber from 60, else red.
    public enum PartTone: Equatable, Sendable {
        case good, fair, low
    }

    public static func partTone(_ value: Int) -> PartTone {
        value >= 80 ? .good : value >= 60 ? .fair : .low
    }

    /// The band under a score. Today's Activity judged at an hour before 21:00 is "In progress", as on
    /// the Mac.
    public static func scoreLabel(_ score: Int?, activityToday: Bool = false, hour: Int = 0) -> String {
        scoreBand(score, activityToday: activityToday, hour: hour).text
    }

    /// The band under a score and whether it is shown muted rather than in the score's colour: today's
    /// Activity while the day is in progress is a muted "In progress" (the Mac's `--mute`), so a partial
    /// day's score never shows in the Low colour.
    public struct ScoreLabel: Equatable, Sendable {
        public var text: String
        public var muted: Bool
    }

    /// `hour` is the hour the day's numbers were read or written (the Mac's summary: the hour it was
    /// written), so today's Activity before 21:00 is in progress.
    public static func scoreBand(_ score: Int?, activityToday: Bool = false, hour: Int = 0) -> ScoreLabel {
        scoreBand(score, inProgress: activityToday && hour < dayEndHour)
    }

    /// The band under a score: "In progress", muted, while the day is in progress (`activityInProgress`),
    /// otherwise the score's band.
    public static func scoreBand(_ score: Int?, inProgress: Bool) -> ScoreLabel {
        if inProgress { return ScoreLabel(text: "In progress", muted: true) }
        return ScoreLabel(text: Wording.band(score).rawValue, muted: false)
    }

    /// From this hour today's steps can be the whole day's (as on the Mac).
    public static let dayEndHour = 21

    /// Whether `day`'s Activity and steps are still "so far" on this phone's dashboard. Only today can be,
    /// and today stays so until its steps were read from the ring at or after 21:00 today. `stepsReadAt`
    /// is that read's wall-clock minute ("2026-11-16T21:05", `WallClock.isoMinute`); without one (never
    /// read, or read on an earlier day) today is so far. The clock now does not decide: steps last read
    /// at 19:35 and looked at at 22:30 are still a snapshot of the evening, not the whole day.
    public static func activityInProgress(day: String, today: String, stepsReadAt: String?) -> Bool {
        guard day == today else { return false }
        guard let read = stepsReadAt, String(read.prefix(10)) == today,
              let clock = WallClock.clock(read), let hour = Int(clock.prefix(2)) else { return true }
        return hour < dayEndHour
    }

    /// The "Yours" line of a score's explainer: "Today: 82 out of 100 · Good", and for today's Activity when its
    /// steps were read, " · as of 7:42 AM". The card words it while it draws, so it follows the phone's clock.
    public static func yours(_ score: String, asOf read: Date?, timeZone: TimeZone = .current) -> String {
        score + (read.map { " · as of " + RingWording.hourMinute($0, timeZone: timeZone) } ?? "")
    }

    /// The Activity card's line under today's steps: "As of 07:42".
    public static func stepsAsOf(_ time: String) -> String {
        "As of " + time
    }

    /// Whether `day`'s Activity card shows when its steps were read ("As of", and the "not synced yet"
    /// shading): only on today's card, and only when that read was today (`readDay`, the read's
    /// wall-clock day, "2026-11-16"). Steps read yesterday say nothing about today's.
    public static func stepsAsOfShown(readDay: String?, day: String, today: String) -> Bool {
        guard day == today, let readDay else { return false }
        return readDay == today
    }

    /// The span of today's steps chart (hours of the day, 7.7 is 07:42) the ring has not handed over
    /// yet: from the hour of the last read to the hour now, when the read is earlier. Nil otherwise.
    public static func unsyncedSpan(readHour: Double, nowHour: Double) -> ClosedRange<Double>? {
        guard readHour < nowHour else { return nil }
        return readHour...nowHour
    }

    /// The steps-per-hour chart's caption while part of it is shaded: the plain caption and what the
    /// shading means, so it is never read as a range or as hours without steps.
    public static let stepsPerHourShaded = Caption.stepsPerHour + " Shaded: not synced yet."

    /// The steps-per-hour chart's VoiceOver line for those hours: "Not synced since 07:42."
    public static func notSyncedSince(_ time: String) -> String {
        "Not synced since " + time + "."
    }

    /// The contributor rows a score card shows above "All contributors", by name: the flagged ones first
    /// (Readiness's HRV below its usual range or resting heart rate above it, which the line above the
    /// bars names), then the weakest of the rest (ties keep the Mac's order), `count` rows in all, or
    /// more when more are flagged. `parts` are in the Mac's order.
    public static func shownContributors(_ parts: [(name: String, value: Int)], flagged: [String],
                                         count: Int = 2) -> [String] {
        let first = parts.filter { flagged.contains($0.name) }.map { $0.name }
        let rest = parts.enumerated()
            .filter { !flagged.contains($0.element.name) }
            .sorted { a, b in
                a.element.value != b.element.value ? a.element.value < b.element.value : a.offset < b.offset
            }
            .map { $0.element.name }
        return first + rest.prefix(max(0, count - first.count))
    }

    /// The "How Readiness works" disclosure at the bottom of the Readiness card: its title and its two
    /// paragraphs, the same words as the Mac's dashboard (tests/test_readiness_range.py compares them).
    public static let readinessMethodTitle = "How Readiness works"

    public static let readinessMethod: [String] = [
        "Readiness combines last night's sleep, skin temperature, yesterday's activity and two heart signals. "
            + "For HRV and resting heart rate it takes the average of the last 7 nights and compares it with your "
            + "usual range: the average of the 28 nights before that week, plus or minus half a standard "
            + "deviation. HRV is averaged on a log scale. Inside your usual range counts in full. HRV below it, or "
            + "resting heart rate above it, lowers Readiness in proportion to how far outside it is. The range "
            + "needs 21 of those 28 nights and 3 of the last 7; until then each signal is compared with your 14-day "
            + "average. On a day when HRV is below your range, resting heart rate is above it, or the morning note "
            + "suggests an easier day, the advice line never says Good to go: at 85 or more it says Go steady today "
            + "instead.",
        "This is close to the method of published studies of HRV-guided training (Plews et al. 2012; "
            + "Vesterinen et al. 2016; Javaloyes et al. 2019; Nuuttila et al. 2022) and similar to the approach of "
            + "the HRV4Training app. Unlike the studies, HRV above your range and resting heart rate below it are "
            + "not counted against you. It is not a standard score, it is not a medical test, and this ring's HRV "
            + "readings have not been checked against a reference device.",
    ]

    /// The honest line under Readiness while it has fewer than 3 nights to compare with.
    public static func calibrating(nights: Int) -> String {
        let n = max(0, min(nights, 3))
        return "Calibrating: \(n) of 3 nights so far. Until then Readiness is a rough estimate."
    }

    // MARK: last night

    /// The stages in the order the cards list them.
    public static let stages = ["deep", "rem", "light", "awake"]

    public static func stageLabel(_ stage: String) -> String {
        switch stage {
        case "deep": return "Deep"
        case "rem": return "REM"
        case "light": return "Light"
        case "awake": return "Awake"
        default: return "Other"
        }
    }

    /// The guide under each stage on the Last night card, the same as on the Mac's page. Deep and REM are
    /// a share of the time asleep, from where the Sleep score gives that part full marks (16% and 20%;
    /// `Scores.sleepScore` and scores.py); Light is at least 3 hours (the Sleep score does not judge it, so it
    /// has no upper end); Awake is under 30 minutes. The guides are the same for everyone. The Sleep card names
    /// a part only below 80 points, so a stage can be short of its tick here while the Sleep card does not
    /// name it.
    public struct StageTarget: Equatable, Sendable {
        /// At least this whole percent of the time asleep (Deep, REM).
        public var minPercent: Int? = nil
        /// At least this many minutes (Light).
        public var minMinutes: Int? = nil
        /// Under this many minutes (Awake), as its text says: exactly 30 has no tick.
        public var underMinutes: Int? = nil
        public var text: String
    }

    public static func stageTarget(_ stage: String) -> StageTarget? {
        switch stage {
        case "deep": return StageTarget(minPercent: 16, text: "16%+")
        case "rem": return StageTarget(minPercent: 20, text: "20%+")
        case "light": return StageTarget(minMinutes: 180, text: shortDuration(180) + "+")
        case "awake": return StageTarget(underMinutes: 30, text: "under " + shortDuration(30))
        default: return nil
        }
    }

    /// One stage's line under the hypnogram ("23% · target 16%+", "62% · target 3 h+") and whether it
    /// has its tick. Deep and REM are judged on the whole percent the line shows, so "16% · target 16%+"
    /// always has the tick; a night with no time asleep has no share, so they have none.
    public static func stageLine(_ stage: String, minutes: Int, asleep: Int) -> (text: String, onTarget: Bool) {
        let percent = asleep > 0 ? Int((Double(minutes) / Double(asleep) * 100).rounded()) : nil
        let share = percent.map { "\($0)% · " } ?? ""
        guard let t = stageTarget(stage) else { return (share + "no target", true) }
        var ok = true
        if let p = t.minPercent { ok = ok && (percent ?? -1) >= p }
        if let m = t.minMinutes { ok = ok && minutes >= m }
        if let m = t.underMinutes { ok = ok && minutes < m }
        return (share + "target " + t.text, ok)
    }

    /// A stage's time as the phone shows it: "7 m", "1 h", "1 h 05 m", with `Wording.unitGap` between
    /// each number and its unit. Display only: `Wording.duration` keeps its two parts ("0 h 07 m").
    public static func shortDuration(_ minutes: Int) -> String {
        let m = max(0, minutes), unitGap = Wording.unitGap
        if m < 60 { return "\(m)\(unitGap)m" }
        if m % 60 == 0 { return "\(m / 60)\(unitGap)h" }
        return "\(m / 60)\(unitGap)h\(unitGap)\(String(format: "%02d", m % 60))\(unitGap)m"
    }

    /// "23:10 → 07:02"
    public static func sleepWindow(start: String, end: String) -> String? {
        guard let a = WallClock.shown(start), let b = WallClock.shown(end) else { return nil }
        return "\(a) → \(b)"
    }

    /// "Lowest 52 bpm at 03:10"
    public static func lowestHeartRate(_ bpm: Double, at iso: String) -> String {
        "Lowest \(number(bpm, decimals: 0))\u{00A0}bpm" + (WallClock.shown(iso).map { " at \($0)" } ?? "")
    }

    // MARK: activity

    public static let stepGoal = 10_000

    /// "6.21 km · about 2,140 kcal (estimate) · 7 active hours"
    public static func activityDetails(distanceM: Int?, kcal: Double?, activeHours: Int?) -> String {
        var parts: [String] = []
        if let d = distanceM { parts.append(number(Double(d) / 1000, decimals: 2) + " km") }
        if let k = kcal { parts.append("about \(Wording.steps(Int(k.rounded())) ?? "0") kcal (estimate)") }
        let h = activeHours ?? 0
        parts.append(h == 1 ? "1 active hour" : "\(h) active hours")
        return parts.joined(separator: " · ")
    }

    /// "Most steps 1,240 at 12:00" for the steps-per-hour chart's summary.
    public static func busiestHour(_ hourly: [Int]) -> String {
        guard let top = hourly.max(), top > 0, let h = hourly.firstIndex(of: top) else { return "No steps recorded" }
        let total = hourly.reduce(0, +)
        return "\(Wording.steps(total) ?? "0") steps. Most in the hour from \(ClockText.hour(h)): \(Wording.steps(top) ?? "0")"
    }

    /// The steps-per-hour chart's title value: "busiest 10:00 · 962", from the same hours as
    /// `busiestHour`. Nil when no steps were recorded.
    public static func busiestTitle(_ hourly: [Int]) -> String? {
        guard let top = hourly.max(), top > 0, let h = hourly.firstIndex(of: top) else { return nil }
        return "busiest \(ClockText.hour(h)) · \(Wording.steps(top) ?? "0")"
    }

    // MARK: numbers

    /// A value with a fixed number of decimals; "–" when missing. Never "-0". Exact halves round away
    /// from zero, as the Mac's `toFixed` and `Math.round` do (52.5 -> "53", 1.125 -> "1.13"), where
    /// printf alone would round them to even.
    public static func number(_ v: Double?, decimals: Int) -> String {
        guard let v, v.isFinite else { return "–" }
        let d = max(decimals, 0)
        let p = pow(10, Double(d))
        let r = (v * p).rounded(.toNearestOrAwayFromZero) / p
        let text = String(format: "%.\(d)f", r)
        return text.hasPrefix("-") && Double(text) == 0 ? String(text.dropFirst()) : text
    }

    /// "Lowest 41, highest 63, latest 52" for a chart's VoiceOver value.
    public static func rangeSummary(_ values: [Double], unit: String, decimals: Int = 0) -> String {
        guard let lo = values.min(), let hi = values.max(), let last = values.last else { return "No readings" }
        let said = { (v: Double) in number(v, decimals: decimals) + unitWord(unit, for: v) }
        return "Lowest \(said(lo)), highest \(said(hi)), latest \(said(last))"
    }

    /// The unit after a spoken number, with its space: " bpm", " steps", " step" after 1, "" without a unit.
    static func unitWord(_ unit: String, for value: Double) -> String {
        if unit == "steps" && value == 1 { return " step" }
        return unit.isEmpty ? "" : " " + unit
    }

    // MARK: captions: one plain line under every chart

    public enum Caption {
        public static let hypnogram = "Your sleep stages through the night, as the ring recorded them."
        public static let overnightHR = "Your heart rate while you slept. The dot marks the lowest point, a sign of how well you rested."
        public static let vitals = "Each value compared with your 14-day average, the average of the 14 days before this day."
        public static let stepsPerHour = "Steps in each hour of the day. Moving a little every hour counts towards Activity."
        public static let stress = "The ring's stress estimate through this day. Lower is calmer."
        public static let hrv = "Heart rate variability through this day. Readiness uses its 7-night average against your usual range."
        public static let temperature = "Skin temperature through this day. Changes from your 14-day average matter more than the number."
        public static let scoresTrend = "Your three scores each day, out of 100. Look for the direction, not a single day."
        public static let weekStrip = "Readiness and Sleep each day. Look for the direction, not a single day."
        public static let restingHRTrend = "Lowest heart rate each night. The shaded band is your 14-day range."
        public static let hrvTrend = "Average heart rate variability each night. The shaded band is your 14-day range."
        public static let tempTrend = "Average skin temperature each night. The shaded band is your 14-day range."
        public static let spo2Trend = "The ring's average blood oxygen estimate each night. A rough pattern, not a medical reading."
        public static let stressTrend = "Average stress estimate each day. Lower is calmer."
        public static let stepsTrend = "Steps each day. The dashed line is 10,000 steps, the Activity score's fixed reference for everyone, not a personal goal."
        public static let batteryLevel = "Battery readings from the past 30 days. A rise may mean the ring was charged. The line breaks where a day has no reading."
        public static let batteryDrain = "How fast the battery ran down between two readings off the charger, in % per hour. Each dot is one stretch."
        public static let batteryNights = "Battery used each night, from the last reading of the evening to the first of the morning. For a clean night, tap Sync now at bedtime and again when you wake, with the ring off the charger."
    }
}

/// The vitals tiles: each value against the person's 14-day baseline, as the Mac's tiles do it.
public enum VitalKind: String, CaseIterable, Sendable {
    case restingHR, hrv, temperature, spo2, stress

    public var label: String {
        switch self {
        case .restingHR: return "Resting heart rate"
        case .hrv: return "HRV (night)"
        case .temperature: return "Skin temperature"
        case .spo2: return "Blood oxygen estimate (night)"
        case .stress: return "Stress (day)"
        }
    }

    /// The vitals strip's short name, under the score rings: "Resting HR", "HRV", "Skin temp", "SpO2".
    public var shortLabel: String {
        switch self {
        case .restingHR: return "Resting HR"
        case .hrv: return "HRV"
        case .temperature: return "Skin temp"
        case .spo2: return "SpO2"
        case .stress: return "Stress"
        }
    }

    /// The name VoiceOver reads for the strip's columns: the words, not the abbreviations.
    public var spokenName: String {
        switch self {
        case .restingHR: return "Resting heart rate"
        case .hrv: return "Heart rate variability"
        case .temperature: return "Skin temperature"
        case .spo2: return "Blood oxygen estimate"
        case .stress: return "Stress"
        }
    }

    /// The four nightly values in the vitals strip under Today's score rings, in this order. Stress is a
    /// daytime value and stays in the Vitals card.
    public static let strip: [VitalKind] = [.restingHR, .hrv, .temperature, .spo2]

    public var unit: String {
        switch self {
        case .restingHR: return "bpm"
        case .hrv: return "ms"
        case .temperature: return "°C"
        case .spo2: return "%"
        case .stress: return ""
        }
    }

    public var decimals: Int { self == .temperature ? 1 : 0 }

    /// The unit after a number: " bpm", " °C", "%" (no space, as "97%"), or nothing.
    public var unitSuffix: String {
        switch unit {
        case "": return ""
        case "%": return "%"
        default: return " " + unit
        }
    }

    /// Which way is better: -1 lower, +1 higher, 0 closest to the 14-day average.
    public var better: Int {
        switch self {
        case .restingHR, .stress: return -1
        case .hrv, .spo2: return 1
        case .temperature: return 0
        }
    }

    /// The tile's line while there is no 14-day average yet: 3 of the 14 days before need a value. Stress
    /// is a daytime value, so it counts days; the others are nightly values.
    public var calibrating: String {
        self == .stress ? "Calibrating: needs 3 days with readings in 14"
            : "Calibrating: needs 3 nights in 14 days"
    }

    /// What the tile says about the value, in one short line. "Your 14-day average", never "usual", so
    /// it is not confused with Readiness's "usual range" on the same page.
    public var why: String {
        switch self {
        case .restingHR: return "Lower than your 14-day average often means rested."
        case .hrv: return "Higher than your 14-day average often means rested."
        case .temperature: return "Skin on your finger, not body temperature. Closest to your 14-day average is best."
        case .spo2: return "A rough estimate from the ring. Steady is what to look for."
        case .stress: return "Lower is calmer."
        }
    }
}

public struct VitalComparison: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        /// Close to the 14-day average.
        case steady
        /// Away from the 14-day average in the better direction.
        case better
        /// Away from the 14-day average in the other direction (or any way, for temperature).
        case notable
        /// No value, or no baseline yet.
        case none
    }

    public var text: String
    public var tone: Tone

    /// The Mac's rule: steady when the difference is under 0.2 °C (temperature) or under the larger of
    /// 1 and half the spread; otherwise better or notable by `kind.better`. Worded in plain words, "3 bpm
    /// below your 14-day average 55", where the Mac's tile says "-3 bpm vs 55" ("14-day average", not
    /// "usual", so it is never confused with Readiness's "usual range"). The difference is rounded
    /// first, so a tiny one reads "Same as your 14-day average 96", never "0" or "-0".
    public static func compare(_ kind: VitalKind, value: Double?, mean: Double?, sd: Double?) -> VitalComparison {
        guard let v = value else { return VitalComparison(text: "No data", tone: .none) }
        guard let m = mean else {
            return VitalComparison(text: kind.calibrating, tone: .none)
        }
        let spread = max(sd ?? 0, 0.0001)
        let dv = v - m
        let limit = kind == .temperature ? 0.2 : max(1, spread * 0.5)
        let tone: Tone
        if abs(dv) < limit {
            tone = .steady
        } else if kind.better == 0 {
            tone = .notable
        } else {
            tone = dv * Double(kind.better) > 0 ? .better : .notable
        }
        let usual = DashboardWording.number(m, decimals: kind.decimals)
        guard let d = difference(kind, value: v, mean: m) else {
            return VitalComparison(text: "Same as your 14-day average \(usual)", tone: tone)
        }
        return VitalComparison(text: "\(d.text)\(kind.unitSuffix) \(d.above ? "above" : "below") your 14-day average \(usual)",
                               tone: tone)
    }

    /// The difference from the 14-day average as `compare` words it: rounded to the kind's decimals first (an exact
    /// half away from zero, as the Mac does), and nil when it rounds to nothing, so a tiny difference is
    /// never "0" or "-0".
    static func difference(_ kind: VitalKind, value v: Double, mean m: Double) -> (text: String, above: Bool)? {
        let dv = v - m
        let d = DashboardWording.number(abs(dv), decimals: kind.decimals)
        guard dv != 0, (Double(d) ?? 0) != 0 else { return nil }
        return (text: d, above: dv > 0)
    }

    /// The vitals strip's tiny line under a value: "↓3", "↑2" (no unit: the value above has it) or "same",
    /// rounded exactly as `compare` rounds, so it always agrees with the Vitals card's sentence. Arrows,
    /// not a minus sign, so it never looks like the strip's "–" for a missing value. Nil without a value,
    /// and nil while the 14-day average is still calibrating: nothing, rather than a comparison with
    /// nothing. "Same", not "usual", so the strip never says "usual" next to Readiness's "usual range".
    public static func short(_ kind: VitalKind, value: Double?, mean: Double?) -> String? {
        guard let v = value, let m = mean else { return nil }
        guard let d = difference(kind, value: v, mean: m) else { return "same" }
        return (d.above ? "↑" : "↓") + d.text
    }

    /// What VoiceOver reads for one column of the vitals strip, one sentence: "Resting heart rate 52 bpm,
    /// 3 bpm below your 14-day average 55.", "Heart rate variability 42 ms, still learning your 14-day
    /// average." or "Blood oxygen, no reading yet."
    /// The skin temperature, its average and the difference are in `units`, as the screen shows them.
    public static func spoken(_ kind: VitalKind, value: Double?, mean: Double?, sd: Double?,
                              units: UnitSystem = .metric) -> String {
        guard let v = value else { return "\(kind.spokenName), no reading yet." }
        let inFahrenheit = kind == .temperature && units == .imperial
        let reading = "\(kind.spokenName) " + (inFahrenheit ? UnitFormatting.temperature(celsius: v, system: units)
            : "\(DashboardWording.number(v, decimals: kind.decimals))\(kind.unitSuffix)")
        guard mean != nil else { return reading + ", still learning your 14-day average." }
        let text = inFahrenheit ? UnitFormatting.temperatureComparisonLine(valueC: v, meanC: mean, system: units)
            : compare(kind, value: v, mean: mean, sd: sd).text
        let lowered: String = text.prefix(1).lowercased() + String(text.dropFirst())
        return "\(reading), \(lowered)."
    }
}

/// The battery card's wording (the Mac's battery tiles and header pill, and the phone's Nights list).
public enum BatteryWording {
    /// ("38", "h") under 48 hours, ("4.1", "days") from then on, ("–", "") without an estimate.
    public static func timeLeft(hoursLeft: Double?, daysLeft: Double?) -> (value: String, unit: String) {
        guard let h = hoursLeft else { return ("–", "") }
        if h < 48 { return (DashboardWording.number(h, decimals: 0), "h") }
        return (DashboardWording.number(daysLeft ?? h / 24, decimals: 1), "days")
    }

    /// One sentence on how long the battery lasts, with "estimate" in it.
    public static func projection(rate: Double?, hoursLeft: Double?, daysLeft: Double?, warn: Bool) -> String {
        guard let rate else {
            return "No estimate yet: it needs at least 3 hours of battery readings off the charger in the last 48 hours."
        }
        guard hoursLeft != nil else {
            return "The battery hasn't run down in the last 48 hours, so there is no time-left estimate yet."
        }
        let left = timeLeft(hoursLeft: hoursLeft, daysLeft: daysLeft)
        let unit = left.unit == "h" ? (left.value == "1" ? "hour" : "hours") : (left.value == "1.0" ? "day" : "days")
        let line = "About \(left.value) \(unit) left at the recent rate of "
            + "\(DashboardWording.number(rate, decimals: 1))% an hour (an estimate from the last 48 hours)."
        return warn ? "Charge soon. " + line : line
    }

    /// A night's title: "Night to Tue 17 Nov". `day` is the morning's date, so the title says so (a bare date
    /// over "22:41 → 07:35" read as the evening's).
    public static func nightTitle(_ day: String, locale: Locale = .current) -> String {
        "Night to " + DashboardWording.longDay(day, locale: locale)
    }

    /// The level chart's segments, one number per reading (oldest first): a new one after at least one whole
    /// calendar day without a reading, so neither the line nor the fill runs across days nobody recorded.
    /// The ring is read about once a day, so a gap of a day and a half can still be two days in a row. The
    /// times are the chart's (`DashboardDates`): the ring's wall clock read as UTC.
    public static func levelSegments(_ times: [Date]) -> [Int] {
        var out: [Int] = []
        var lastDay: Int?
        for time in times {
            let day = Int((time.timeIntervalSince1970 / 86_400).rounded(.down))
            let broken = lastDay.map { day - $0 > 1 } ?? false
            out.append((out.last ?? 0) + (broken ? 1 : 0))
            lastDay = day
        }
        return out
    }

    /// The level chart's points: each reading (oldest first) with its segment, which the line and the fill
    /// both follow. A segment with one reading is drawn as a dot (`DashLine`).
    public struct LevelPoint: Equatable, Sendable {
        public var time: Date
        public var value: Double
        public var segment: Int
    }

    public static func levelPoints(_ readings: [(time: Date, value: Double)]) -> [LevelPoint] {
        let segments = levelSegments(readings.map(\.time))
        return zip(readings, segments).map { LevelPoint(time: $0.time, value: $0.value, segment: $1) }
    }

    /// The level chart's value: "latest 76%", and "latest 10% · charge soon" when the warning is about that
    /// very reading (`BatteryOverview.chargeSoonAtLastLevel`).
    public static func latestLevel(_ percent: Double, chargeSoon: Bool) -> String {
        "latest " + DashboardWording.number(percent, decimals: 0) + "%" + (chargeSoon ? " · charge soon" : "")
    }

    /// The level chart's numbers for VoiceOver, with the same hint as its title: "lowest 10%, …. Charge soon."
    public static func levelValueSpoken(_ values: [Double], chargeSoon: Bool) -> String {
        DashboardWording.rangeSummary(values, unit: "%") + (chargeSoon ? ". Charge soon." : "")
    }

    /// The level chart for VoiceOver, with the days it really covers: "Battery level, 27 Nov to 17 Dec".
    public static func levelSpoken(from first: String?, to last: String?, locale: Locale = .current) -> String {
        guard let first, let last else { return "Battery level" }
        let a = DashboardWording.shortDate(String(first.prefix(10)), locale: locale)
        let b = DashboardWording.shortDate(String(last.prefix(10)), locale: locale)
        return "Battery level, " + (a == b ? a : a + " to " + b)
    }

    /// Why a night has no rate, from the reason code of `BatteryStats.nights`.
    public static func nightReason(_ code: String) -> String {
        switch code {
        case "charging": return "On the charger that night"
        case "rose": return "Level rose, so no rate"
        case "after-charge": return "Charged just before"
        case "low": return "Too low to measure"
        case "short": return "Too short for a rate"
        default: return "No rate"
        }
    }

    /// "4.2 %/h", or why there is no rate.
    public static func nightResult(rate: Double?, reason: String?) -> String {
        if let rate { return DashboardWording.number(rate, decimals: 1) + " %/h" }
        return nightReason(reason ?? "")
    }

    /// "92% → 55%"
    public static func nightLevels(start: Int, end: Int) -> String {
        "\(start)% → \(end)%"
    }

    /// For VoiceOver: "Tue 17 Nov. 22:41 to 07:35. 92% to 55%. 4.2% per hour." With a reason, the last
    /// part is "No rate: on the charger that night." or a reason that says "no rate" itself. `day` is already formatted; `start` and `end` are clock
    /// texts ("22:41"), left out when either is nil.
    public static func nightSpoken(day: String, start: String?, end: String?, startPercent: Int, endPercent: Int,
                                   rate: Double?, reason: String?) -> String {
        var parts = [day]
        if let start, let end { parts.append("\(start) to \(end)") }
        parts.append("\(startPercent)% to \(endPercent)%")
        if let rate {
            parts.append(DashboardWording.number(rate, decimals: 1) + "% per hour")
        } else {
            let why = nightReason(reason ?? "")
            parts.append(why.lowercased().contains("no rate") ? why : "No rate: " + why.lowercased())
        }
        return parts.joined(separator: ". ") + "."
    }
}

extension Freshness {
    /// A Mac summary older than this many days means the Mac stopped syncing the ring.
    public static let macStoppedAfterDays = 2

    /// The button under `macNote` when this phone holds ring data.
    public static let showPhoneData = "Show this phone's data"

    /// The line above the Mac's scores: nothing for today's summary. When this phone holds ring data it
    /// syncs the ring itself, so an older Mac summary never promises the Mac's 08:00 sync: it points to
    /// the button under it, and after 2 days says the Mac stopped syncing. Without phone data, the usual "not
    /// made yet" line for a day or two, then the note that the Mac stopped syncing.
    public func macNote(phoneHasData: Bool) -> String? {
        guard case .olderBy(let days) = self else { return message }
        guard days > Freshness.macStoppedAfterDays else {
            guard phoneHasData else { return message }
            let when = days == 1 ? "yesterday" : "\(days) days ago"
            return "This is your Mac's summary from \(when). This phone syncs the ring now: tap Show this phone's data for the latest."
        }
        let tail = phoneHasData ? " This phone syncs the ring now: tap Show this phone's data for the latest."
            : " Sync the ring from this phone (the Ring tab) to see newer days."
        return "Your Mac stopped syncing the ring: its last summary is from \(days) days ago." + tail
    }
}

/// Moving between the dashboard's days (oldest first).
public enum DayNavigation {
    /// The day to show: the chosen one while it is in the list, otherwise the newest.
    public static func selection(_ chosen: String?, in days: [String]) -> String? {
        if let chosen, days.contains(chosen) { return chosen }
        return days.last
    }

    /// The day `step` days away in the list (-1 earlier, +1 later), or nil at either end.
    public static func move(from day: String?, by step: Int, in days: [String]) -> String? {
        guard let day, let i = days.firstIndex(of: day) else { return nil }
        let j = i + step
        return days.indices.contains(j) ? days[j] : nil
    }
}

/// The day formatters the day picker and the trend labels use, made once (per locale and template)
/// instead of at every render: the picker's menu titles 30 days at each change.
enum DayFormatters {
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        let parser = WallClock.parser("yyyy-MM-dd", TimeZone(identifier: "UTC")!)
        var formatters: [String: DateFormatter] = [:]
    }

    private static let cache = Cache()

    /// "2026-11-14" as midnight UTC, or nil.
    static func parse(_ iso: String) -> Date? {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        return cache.parser.date(from: String(iso.prefix(10)))
    }

    /// The day in `template`'s fields, in the order of `locale`; the text itself when it is not a day.
    static func format(_ iso: String, template: String, locale: Locale) -> String {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        guard let d = cache.parser.date(from: String(iso.prefix(10))) else { return iso }
        let key = locale.identifier + "|" + template
        let f: DateFormatter
        if let made = cache.formatters[key] {
            f = made
        } else {
            f = DateFormatter()
            f.locale = locale
            f.calendar = Calendar(identifier: .gregorian)
            f.timeZone = TimeZone(identifier: "UTC")!
            f.setLocalizedDateFormatFromTemplate(template)
            cache.formatters[key] = f
        }
        return f.string(from: d)
    }
}
