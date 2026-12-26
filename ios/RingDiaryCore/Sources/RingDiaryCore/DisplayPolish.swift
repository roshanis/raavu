import Foundation

/// Display unit preferences on this iPhone (the phone's own Measurement System until the person picks). Storage stays in SI/metric;
/// conversion happens only at display time.
public enum UnitSystem: String, CaseIterable, Codable, Sendable {
    case metric
    case imperial

    public static let storageKey = "display.unit-system"

    public var label: String {
        switch self {
        case .metric: return "Metric (km, °C)"
        case .imperial: return "Imperial (mi, °F)"
        }
    }

    /// The phone's own choice (Settings, General, Language & Region, Measurement System; the region's when
    /// the person set none). The US system is miles and °F. The UK one mixes miles with °C, which this
    /// app has no setting for, so it starts as metric: every temperature is then right.
    public static func phone(_ system: Locale.MeasurementSystem) -> UnitSystem {
        system == .us ? .imperial : .metric
    }

    /// What the app shows until the person picks under Ring tab > Settings > Display, Units.
    /// The updating locale: it is right as soon as the phone's setting has changed, also while the app is open.
    public static var phoneDefault: UnitSystem { phone(Locale.autoupdatingCurrent.measurementSystem) }

    /// The person's pick, or the phone's units when there is none (or it can't be read).
    public static func from(raw: String?, phone: UnitSystem = .phoneDefault) -> UnitSystem {
        raw.flatMap(UnitSystem.init(rawValue:)) ?? phone
    }
}

/// Shared AppStorage keys for display-only preferences on this iPhone.
public enum DisplayPreferences {
    public static let privacyModeKey = "display.privacy-mode"

    /// What stands in place of the readings while Privacy mode is on (promise P2). The readings are not
    /// drawn at all, so no number, chart, ring, colour, animation, explainer or VoiceOver label can show
    /// them; the cover has no number in it. Nil when Privacy mode is off. (From Codex's PR 71.)
    public static func privacyCover(enabled: Bool) -> PrivacyCover? {
        enabled ? PrivacyCover() : nil
    }
}

/// The cover shown in place of the readings while Privacy mode is on.
public struct PrivacyCover: Equatable, Sendable {
    public let title = "Readings hidden"
    public let detail = "Privacy mode is on. Turn it off in Ring tab > Settings > Display to see your readings."
    public let symbol = "eye.slash"
    public init() {}
}

extension DisplayPreferences {
    public static let compactDashboardKey = "display.compact-dashboard"
    public static let hideStressKey = "display.hide-stress"
    public static let hideCaloriesKey = "display.hide-calories"
}

/// Metric and imperial formatting for distance, skin temperature, and activity summaries.
public enum UnitFormatting {
    public static let metersPerMile = 1609.344

    /// "6.21 km" in metric, or "3.86 mi" in imperial.
    public static func distance(meters: Int, system: UnitSystem) -> String {
        switch system {
        case .metric:
            return DashboardWording.number(Double(meters) / 1000.0, decimals: 2) + " km"
        case .imperial:
            return DashboardWording.number(Double(meters) / metersPerMile, decimals: 2) + " mi"
        }
    }

    /// Converts Celsius to the requested display unit.
    public static func temperatureValue(celsius: Double, system: UnitSystem) -> Double {
        switch system {
        case .metric: return celsius
        case .imperial: return celsius * 9.0 / 5.0 + 32.0
        }
    }

    /// Converts a temperature difference (delta) from Celsius to the requested display unit.
    public static func temperatureDelta(celsiusDelta: Double, system: UnitSystem) -> Double {
        switch system {
        case .metric: return celsiusDelta
        case .imperial: return celsiusDelta * 9.0 / 5.0
        }
    }

    /// A temperature difference in both units, for the explainer cards: "0.2 °C (0.36 °F)". These are limits the
    /// app calculates with, so the °F one is exact and not rounded to a tenth.
    public static func differenceInBoth(celsius: Double, decimals: Int = 1) -> String {
        DashboardWording.number(celsius, decimals: decimals) + " °C ("
            + exact(temperatureDelta(celsiusDelta: celsius, system: .imperial)) + " °F)"
    }

    /// Up to three decimals, without zeros at the end: "0.36", "1.8".
    private static func exact(_ value: Double) -> String {
        var text = DashboardWording.number(value, decimals: 3)
        while text.hasSuffix("0") && !text.hasSuffix(".0") { text.removeLast() }
        return text
    }

    public static func temperatureUnit(system: UnitSystem) -> String {
        switch system {
        case .metric: return "°C"
        case .imperial: return "°F"
        }
    }

    /// "36.2 °C" or "97.2 °F".
    public static func temperature(celsius: Double, system: UnitSystem) -> String {
        let converted = temperatureValue(celsius: celsius, system: system)
        return DashboardWording.number(converted, decimals: 1) + " " + temperatureUnit(system: system)
    }

    /// Skin-temperature comparison line against the 14-day average in the selected unit system.
    public static func temperatureComparisonLine(valueC: Double, meanC: Double?, system: UnitSystem) -> String {
        guard let meanC else { return VitalKind.temperature.calibrating }
        let unit = temperatureUnit(system: system)
        let usual = DashboardWording.number(temperatureValue(celsius: meanC, system: system), decimals: 1)
        let delta = temperatureDelta(celsiusDelta: valueC - meanC, system: system)
        let mag = DashboardWording.number(abs(delta), decimals: 1)
        guard delta != 0, (Double(mag) ?? 0) != 0 else {
            return "Same as your 14-day average \(usual) \(unit)"
        }
        return "\(mag) \(unit) \(delta > 0 ? "above" : "below") your 14-day average \(usual)"
    }

    /// Tiny strip delta ("↑0.5", "↓0.4", "same") for skin temperature in the selected unit system.
    public static func temperatureShortDelta(valueC: Double?, meanC: Double?, system: UnitSystem) -> String? {
        guard let valueC, let meanC else { return nil }
        let delta = temperatureDelta(celsiusDelta: valueC - meanC, system: system)
        let mag = DashboardWording.number(abs(delta), decimals: 1)
        guard delta != 0, (Double(mag) ?? 0) != 0 else { return "same" }
        return (delta > 0 ? "↑" : "↓") + mag
    }

    /// "6.21 km · about 2,140 kcal (estimate) · 7 active hours" (or miles / without calories).
    public static func activityDetails(
        distanceM: Int?,
        kcal: Double?,
        activeHours: Int?,
        system: UnitSystem,
        hideCalories: Bool = false
    ) -> String {
        var parts: [String] = []
        if let d = distanceM { parts.append(distance(meters: d, system: system)) }
        if !hideCalories, let k = kcal {
            parts.append("about \(Wording.steps(Int(k.rounded())) ?? "0") kcal (estimate)")
        }
        let h = activeHours ?? 0
        parts.append(h == 1 ? "1 active hour" : "\(h) active hours")
        return parts.joined(separator: " · ")
    }
}

/// What a day's Readiness or Sleep score rests on, so that days are only compared when they were scored alike.
public struct ScoreBasis: Equatable, Sendable {
    /// The parts that counted, by name; `rangePart` for one scored against the normal range.
    public var parts: Set<String>
    /// The person's own yardsticks in use that day ("sleep_hours", "temperature"), in place of fixed ones.
    public var own: Set<String>
    /// The day's score with only some of `own` in use, for each such set (`DailyScores.readinessWithOnly`,
    /// `sleepWithOnly`).
    public var scoreWithOnly: [Set<String>: Int]
    /// The lowest and the highest score it could have with own yardsticks that weren't known that day
    /// (`DailyScores.readinessCouldBe`, `sleepCouldBe`).
    public var couldBe: [Set<String>: ClosedRange<Int>]

    public init(parts: Set<String>, own: Set<String> = [], scoreWithOnly: [Set<String>: Int] = [:],
                couldBe: [Set<String>: ClosedRange<Int>] = [:]) {
        self.parts = parts
        self.own = own
        self.scoreWithOnly = scoreWithOnly
        self.couldBe = couldBe
    }

    /// Whether this day can stand next to another: the same parts, and with only the yardsticks both days had this score
    /// would be the same, give or take `points`. So nobody waits for a change of yardstick that did next to nothing.
    func fits(_ other: ScoreBasis, within points: Int = UsualComparison.nearPoints) -> Bool {
        parts == other.parts && ownFits(other, within: points)
    }

    /// Whether the yardsticks alone let this day stand next to another, whatever else counted.
    func ownFits(_ other: ScoreBasis, within points: Int = UsualComparison.nearPoints) -> Bool {
        moved(from: own, to: own.intersection(other.own)) <= points
    }

    /// Whether two days were scored alike: each of them can stand next to the other.
    public func isLike(_ other: ScoreBasis, within points: Int = UsualComparison.nearPoints) -> Bool {
        fits(other, within: points) && other.fits(self, within: points)
    }

    /// How many points this score moves from one set of own yardsticks to another.
    private func moved(from: Set<String>, to: Set<String>) -> Int {
        guard let a = scoreWithOnly[from], let b = scoreWithOnly[to] else { return 0 }
        return abs(a - b)
    }

    /// The own yardsticks that matter to this score: those that move it by more than `fits` lets pass, alone or, when
    /// none does alone, together.
    var ownThatMatter: Set<String> {
        let alone = own.filter { one in
            scoreWithOnly.keys.contains { $0.contains(one) && moved(from: $0, to: $0.subtracting([one])) > UsualComparison.nearPoints }
        }
        return alone.isEmpty && moved(from: own, to: []) > UsualComparison.nearPoints ? own : alone
    }

    private static let rangeSuffix = "/range"

    /// How a part is named in `parts` when it was scored against the normal range.
    public static func rangePart(_ name: String) -> String { name + rangeSuffix }

    static func isRange(_ part: String) -> Bool { part.hasSuffix(rangeSuffix) }

    static func name(_ part: String) -> String {
        isRange(part) ? String(part.dropLast(rangeSuffix.count)) : part
    }

    var names: Set<String> { Set(parts.map(Self.name)) }

    /// The part called `name` as it was scored ("hrv/range"), nil when it didn't count.
    func part(_ name: String) -> String? { parts.first { Self.name($0) == name } }
}

/// One day's score point for quick long-press comparisons against yesterday, last week, and last month.
public struct TrendScorePoint: Equatable, Sendable {
    public let iso: String
    public let score: Int?
    /// What the score rests on. Readiness and Sleep give it (`UsualComparison.like`).
    public let basis: ScoreBasis?

    public init(iso: String, score: Int?, basis: ScoreBasis? = nil) {
        self.iso = iso
        self.score = score
        self.basis = basis
    }
}

/// Quick context shown when long-pressing a score ring on Today: yesterday, 7-day average, 30-day average.
public struct ScoreComparison: Equatable, Sendable {
    public let yesterday: Int?
    public let last7Average: Int?
    public let last30Average: Int?
    public let lines: [String]

    /// Computes comparisons strictly from days earlier than `day`. Returns nil when no prior scores exist.
    public static func compute(day: String, points: [TrendScorePoint]) -> ScoreComparison? {
        let prior = points
            .filter { $0.iso < day }
            .sorted { $0.iso < $1.iso }
        guard !prior.isEmpty else { return nil }

        let targetDate = DayFormatters.parse(day)
        let yesterday: Int? = {
            guard let targetDate else { return nil }
            for pt in prior.reversed() {
                guard let ptDate = DayFormatters.parse(pt.iso) else { continue }
                let diff = Int(targetDate.timeIntervalSince(ptDate).rounded())
                if diff == 86_400 { return pt.score }
                if diff > 86_400 { break }
            }
            return nil
        }()

        let last7Scores = prior.suffix(7).compactMap(\.score)
        let last7Avg: Int? = last7Scores.count >= 2 ? roundedMean(last7Scores) : nil

        let last30Scores = prior.suffix(30).compactMap(\.score)
        let last30Avg: Int? = (last30Scores.count >= 2 && last30Scores.count > last7Scores.count)
            ? roundedMean(last30Scores)
            : nil

        var lines: [String] = []
        if let y = yesterday { lines.append("Yesterday: \(y)") }
        if let w = last7Avg { lines.append("7-day average: \(w)") }
        if let m = last30Avg { lines.append("30-day average: \(m)") }
        guard !lines.isEmpty else { return nil }
        return ScoreComparison(yesterday: yesterday, last7Average: last7Avg, last30Average: last30Avg, lines: lines)
    }

    private static func roundedMean(_ values: [Int]) -> Int {
        let sum = Double(values.reduce(0, +))
        return Int((sum / Double(values.count)).rounded(.toNearestOrAwayFromZero))
    }
}

/// Human-readable sync stages for live sync progress indicators.
public enum SyncStageKind: String, CaseIterable, Equatable, Sendable {
    case connecting
    case discovering
    case battery
    case sleep
    case heartRate
    case hrv
    case steps
    case temperature
    case spo2
    case stress
    case settings
    case clock
    case updating

    public var label: String {
        switch self {
        case .connecting: return "Connecting…"
        case .discovering: return "Getting ready…"
        case .battery: return "Reading battery…"
        case .sleep: return "Reading sleep…"
        case .heartRate: return "Reading heart rate…"
        case .hrv: return "Reading HRV…"
        case .steps: return "Reading steps…"
        case .temperature: return "Reading skin temperature…"
        case .spo2: return "Reading blood oxygen…"
        case .stress: return "Reading stress…"
        case .settings: return "Checking ring settings…"
        case .clock: return "Updating ring clock…"
        case .updating: return "Updating scores…"
        }
    }

    /// The stage's label with how far the sync is, "Reading HRV… 12 of 33", so a long sync (the
    /// morning's full pull reads the whole week) visibly moves on. Connecting, getting ready and updating
    /// the scores keep their plain label, as does a count that makes no sense (nothing planned, or more
    /// done than planned).
    public static func progressLabel(_ kind: SyncStageKind, done: Int, of planned: Int) -> String {
        switch kind {
        case .connecting, .discovering, .updating:
            return kind.label
        default:
            guard planned > 0, done >= 0, done <= planned else { return kind.label }
            // The request being read now is the next one after those done.
            return "\(kind.label) \(min(done + 1, planned)) of \(planned)"
        }
    }
}
