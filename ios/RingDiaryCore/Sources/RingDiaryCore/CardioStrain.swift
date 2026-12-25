import Foundation

// CardioStrain: a cardiovascular load estimate on a 0.0 to 21.0 scale from the day's heart rate readings
// when heart rate logging is dense (every 10 minutes or less), paired with a daily step and load
// target that follows the morning's Readiness and body-signal flags. When readings are sparser
// (such as the ring's default 30-minute logging), observed elevated readings are counted instead of
// claiming continuous cardio minutes. Pure wellness arithmetic; no network, no Bluetooth, no medical claims.

/// How densely daytime heart rate readings were logged, inferred from consecutive gaps.
public enum CardioSamplingCadence: String, Equatable, Sendable {
    /// Typical gap between consecutive readings is 10 minutes or less (enough for minute estimates).
    case dense
    /// Typical gap is over 10 minutes (e.g., 15- or 30-minute ring logging); snapshots only.
    case sparse
    /// Too few readings to estimate continuous load or infer logging cadence.
    case insufficient
}

public enum HeartRateZone: Int, CaseIterable, Codable, Equatable, Sendable {
    case zone1Light = 1       // 50% to <60% HR reserve
    case zone2Aerobic = 2     // 60% to <70% HR reserve
    case zone3Tempo = 3       // 70% to <80% HR reserve
    case zone4Threshold = 4   // 80% to <90% HR reserve
    case zone5Peak = 5        // >=90% HR reserve

    public var label: String {
        switch self {
        case .zone1Light: return "Light"
        case .zone2Aerobic: return "Aerobic"
        case .zone3Tempo: return "Tempo"
        case .zone4Threshold: return "Threshold"
        case .zone5Peak: return "Peak"
        }
    }

    var weightPerMinute: Double {
        switch self {
        case .zone1Light: return 0.35
        case .zone2Aerobic: return 1.0
        case .zone3Tempo: return 2.1
        case .zone4Threshold: return 3.6
        case .zone5Peak: return 5.5
        }
    }
}

public struct CardioHRSample: Equatable, Sendable {
    public var minuteOfDay: Int
    public var bpm: Double
    public var durationMinutes: Double

    public init(minuteOfDay: Int, bpm: Double, durationMinutes: Double = 5.0) {
        self.minuteOfDay = minuteOfDay
        self.bpm = bpm
        self.durationMinutes = max(0, durationMinutes)
    }
}

public struct CardioStrainSummary: Equatable, Sendable {
    /// Logarithmic cardiovascular load on a 0.0 to 21.0 scale (meaningful when `hasMinuteCoverage` is true).
    public var score: Double
    /// Total minutes spent in Zone 1 through Zone 5.
    public var zoneMinutes: [HeartRateZone: Int]
    /// Total minutes in Zone 2 or above (moderate to vigorous effort).
    public var cardioMinutes: Int
    /// Highest valid daytime HR observed.
    public var peakBPM: Int?
    /// Plain-English intensity band: "Rest", "Light", "Moderate", "High" or "Peak".
    public var band: String
    /// Observed sampling cadence inferred from timestamps.
    public var samplingCadence: CardioSamplingCadence
    /// Median gap in minutes between consecutive valid readings (nil when fewer than 2 distinct minutes).
    public var typicalIntervalMinutes: Int?
    /// Number of valid readings observed in Zone 2 or above (exact count, independent of interval).
    public var elevatedReadingCount: Int
    /// Total number of valid daytime HR readings.
    public var totalReadingCount: Int
    /// True when sampling is dense enough to report continuous cardio minutes and load score.
    public var hasMinuteCoverage: Bool { samplingCadence == .dense }

    public init(
        score: Double,
        zoneMinutes: [HeartRateZone: Int],
        cardioMinutes: Int,
        peakBPM: Int?,
        band: String,
        samplingCadence: CardioSamplingCadence = .dense,
        typicalIntervalMinutes: Int? = nil,
        elevatedReadingCount: Int = 0,
        totalReadingCount: Int = 0
    ) {
        self.score = score
        self.zoneMinutes = zoneMinutes
        self.cardioMinutes = cardioMinutes
        self.peakBPM = peakBPM
        self.band = band
        self.samplingCadence = samplingCadence
        self.typicalIntervalMinutes = typicalIntervalMinutes
        self.elevatedReadingCount = elevatedReadingCount
        self.totalReadingCount = totalReadingCount
    }
}

public enum CardioStrain {
    /// Classifies a heart-rate sample into a Karvonen heart-rate reserve zone, or nil when below 50% HRR.
    public static func zone(bpm: Double, restingHR: Double, maxHR: Double) -> HeartRateZone? {
        guard bpm.isFinite, restingHR.isFinite, maxHR.isFinite else { return nil }
        let reserve = max(30.0, maxHR - restingHR)
        let frac = (bpm - restingHR) / reserve
        switch frac {
        case ..<0.50: return nil
        case 0.50..<0.60: return .zone1Light
        case 0.60..<0.70: return .zone2Aerobic
        case 0.70..<0.80: return .zone3Tempo
        case 0.80..<0.90: return .zone4Threshold
        case 0.90...: return .zone5Peak
        default: return nil
        }
    }

    /// Maximum typical gap (in minutes) between consecutive HR readings considered dense enough
    /// to estimate continuous cardio minutes and load.
    public static let maxDenseIntervalMinutes = 10

    /// Infers logging cadence from valid daytime HR samples.
    public static func inferCadence(samples: [CardioHRSample]) -> (cadence: CardioSamplingCadence, typicalIntervalMinutes: Int?) {
        let uniqueMinutes = Array(Set(samples.map(\.minuteOfDay))).sorted()
        guard uniqueMinutes.count >= 2 else {
            // A single sample with an explicitly widened block (> 5 min) counts as caller-sized coverage;
            // a single default 5-min snapshot does not establish daytime coverage.
            if samples.count == 1, samples[0].durationMinutes > 5.0 {
                return (.dense, nil)
            }
            return (.insufficient, nil)
        }
        var gaps: [Int] = []
        gaps.reserveCapacity(uniqueMinutes.count - 1)
        for i in 1..<uniqueMinutes.count {
            let g = uniqueMinutes[i] - uniqueMinutes[i - 1]
            if g > 0 { gaps.append(g) }
        }
        guard !gaps.isEmpty else { return (.insufficient, nil) }
        // Ignore multi-hour unworn breaks (> 180 min) when intra-day gaps exist so one gap doesn't distort cadence.
        let intraDay = gaps.filter { $0 <= 180 }
        let chosen = (intraDay.isEmpty ? gaps : intraDay).sorted()
        let mid = chosen.count / 2
        let medianGap: Int
        if chosen.count % 2 == 1 {
            medianGap = chosen[mid]
        } else {
            medianGap = Int((Double(chosen[mid - 1] + chosen[mid]) / 2.0).rounded())
        }
        let cadence: CardioSamplingCadence = medianGap <= maxDenseIntervalMinutes ? .dense : .sparse
        return (cadence, medianGap)
    }

    /// Computes daily cardiovascular strain (0.0 to 21.0) from daytime HR samples, tracking sampling cadence.
    public static func compute(
        samples: [CardioHRSample],
        restingHR: Double = 60.0,
        maxHR: Double = 185.0
    ) -> CardioStrainSummary {
        guard restingHR.isFinite, maxHR.isFinite else {
            return CardioStrainSummary(score: 0.0, zoneMinutes: [:], cardioMinutes: 0, peakBPM: nil, band: "Rest",
                                       samplingCadence: .insufficient)
        }
        let valid = samples.filter {
            $0.bpm.isFinite && $0.bpm >= 35 && $0.bpm <= 220 && $0.durationMinutes.isFinite && $0.durationMinutes > 0
        }
        guard !valid.isEmpty else {
            return CardioStrainSummary(score: 0.0, zoneMinutes: [:], cardioMinutes: 0, peakBPM: nil, band: "Rest",
                                       samplingCadence: .insufficient)
        }

        let (cadence, typicalGap) = inferCadence(samples: valid)
        var rawImpulse = 0.0
        var zoneMinsRaw: [HeartRateZone: Double] = [:]
        var peak: Double = 0
        var elevatedCount = 0

        for s in valid {
            if s.bpm > peak { peak = s.bpm }
            if let z = zone(bpm: s.bpm, restingHR: restingHR, maxHR: maxHR) {
                rawImpulse += s.durationMinutes * z.weightPerMinute
                zoneMinsRaw[z, default: 0] += s.durationMinutes
                if z.rawValue >= HeartRateZone.zone2Aerobic.rawValue {
                    elevatedCount += 1
                }
            } else {
                // Gentle baseline load when awake and moving below Zone 1 (30% to 50% HRR).
                let reserve = max(30.0, maxHR - restingHR)
                let frac = (s.bpm - restingHR) / reserve
                if frac >= 0.30 {
                    rawImpulse += s.durationMinutes * 0.12
                }
            }
        }

        // Logarithmic saturation curve: 0 -> 0.0, ~60 impulse -> ~9.8, ~180 -> ~17.8, caps at 21.0.
        let rawScore = 21.0 * (1.0 - exp(-rawImpulse / 95.0))
        let rounded = (min(21.0, max(0.0, rawScore)) * 10.0).rounded() / 10.0

        var zoneMinutes: [HeartRateZone: Int] = [:]
        var cardio = 0
        for (z, mins) in zoneMinsRaw {
            let whole = Int(mins.rounded())
            zoneMinutes[z] = whole
            if z.rawValue >= HeartRateZone.zone2Aerobic.rawValue {
                cardio += whole
            }
        }

        let band: String
        switch rounded {
        case ..<4.0: band = "Rest"
        case 4.0..<10.0: band = "Light"
        case 10.0..<14.0: band = "Moderate"
        case 14.0..<18.0: band = "High"
        default: band = "Peak"
        }

        return CardioStrainSummary(
            score: rounded,
            zoneMinutes: zoneMinutes,
            cardioMinutes: cadence == .dense ? cardio : 0,
            peakBPM: peak > 0 ? Int(peak.rounded()) : nil,
            band: band,
            samplingCadence: cadence,
            typicalIntervalMinutes: typicalGap,
            elevatedReadingCount: elevatedCount,
            totalReadingCount: valid.count
        )
    }
}

/// Readiness-adjusted daily step & cardiovascular strain target.
public struct DynamicDailyTarget: Equatable, Sendable {
    public enum Tier: String, Equatable, Sendable {
        case push
        case steady
        case recovery
    }

    public var tier: Tier
    public var stepGoal: Int
    public var strainLow: Double
    public var strainHigh: Double
    public var title: String
    /// The app tells the person to go easy that day: a recovery day ("Take it a bit easier today."), a flag on
    /// Readiness or the early-warning nudge (S12).
    public private(set) var takeItEasy = false

    /// Steps from this share of `stepGoal` up, in percent, are well past it (issue 168).
    public static let wellPastPercent = 120

    /// Whether the Activity card shows its small sparkle: `steps` well past this day's target. Never on a day the
    /// app says to take it easy: it must not cheer for walking more then (promise S12).
    public func isWellPast(steps: Int?) -> Bool {
        guard let steps, stepGoal > 0, !takeItEasy else { return false }
        return Double(steps) * 100 >= Double(stepGoal) * Double(Self.wellPastPercent)
    }

    /// How full the Activity card's steps bar is, 0 to 100: `steps` against this day's `stepGoal`, capped at
    /// 100 so a day past its target shows a full bar while the count keeps the real number (issue 23).
    public func barPercent(steps: Int) -> Int {
        guard stepGoal > 0 else { return 0 }
        return min(max(steps, 0) * 100 / stepGoal, 100)
    }

    public init(tier: Tier, stepGoal: Int, strainLow: Double, strainHigh: Double, title: String) {
        self.tier = tier
        self.stepGoal = stepGoal
        self.strainLow = strainLow
        self.strainHigh = strainHigh
        self.title = title
        takeItEasy = tier == .recovery
    }

    /// The day's target, or nil when the day has no Readiness score: the Activity card then shows the count
    /// and when it was read, with no bar and no made-up target, VoiceOver included (issue 23). `forDay` alone
    /// would fall back to a fixed 9,000.
    public static func forDayIfReady(
        readiness: Int?,
        flagged: Bool = false,
        earlyWarning: Bool = false,
        baselineSteps: Int? = nil
    ) -> DynamicDailyTarget? {
        guard readiness != nil else { return nil }
        return forDay(readiness: readiness, flagged: flagged, earlyWarning: earlyWarning, baselineSteps: baselineSteps)
    }

    /// Computes today's dynamic goal from morning Readiness (0 to 100), whether Readiness had a
    /// normal-range or body-signal flag, whether the early-warning nudge shows, and optional 14-day
    /// step baseline. A flag or the nudge never gives "Push day" (promise S12).
    public static func forDay(
        readiness: Int?,
        flagged: Bool = false,
        earlyWarning: Bool = false,
        baselineSteps: Int? = nil
    ) -> DynamicDailyTarget {
        var target = tiered(readiness: readiness, flagged: flagged || earlyWarning, baselineSteps: baselineSteps)
        target.takeItEasy = target.takeItEasy || flagged || earlyWarning
        return target
    }

    private static func tiered(readiness: Int?, flagged: Bool, baselineSteps: Int?) -> DynamicDailyTarget {
        let baseSteps = max(6_000, min(12_000, baselineSteps ?? 9_000))
        func round500(_ n: Double) -> Int {
            Int((n / 500.0).rounded()) * 500
        }

        guard let r = readiness else {
            return DynamicDailyTarget(
                tier: .steady,
                stepGoal: round500(Double(baseSteps)),
                strainLow: 9.0,
                strainHigh: 13.0,
                title: "Steady day"
            )
        }

        if r < 70 {
            return DynamicDailyTarget(
                tier: .recovery,
                stepGoal: max(4_500, round500(Double(baseSteps) * 0.65)),
                strainLow: 4.0,
                strainHigh: 8.5,
                title: "Recovery day"
            )
        }
        if flagged || r < 85 {
            return DynamicDailyTarget(
                tier: .steady,
                stepGoal: round500(Double(baseSteps) * 1.0),
                strainLow: 10.0,
                strainHigh: 13.5,
                title: "Steady day"
            )
        }
        return DynamicDailyTarget(
            tier: .push,
            stepGoal: min(14_000, round500(Double(baseSteps) * 1.2)),
            strainLow: 14.0,
            strainHigh: 17.5,
            title: "Push day"
        )
    }
}

public enum CardioStrainWording {
    private static func formatBound(_ value: Double) -> String {
        DashboardWording.number(value, decimals: value.rounded() == value ? 0 : 1)
    }

    /// How the line's numbers are made, after them (App Store 1.4.1: say how a number is worked out where
    /// it is shown). docs/SCORES.md "Cardio load and daily target".
    public static let howMade = "This app's own rough fitness estimate from the day's heart rate readings, on a scale of 0 to 21; the target follows this morning's Readiness."

    /// How the load is made, for a day with no target (no Readiness score).
    public static let howMadeNoTarget = "This app's own rough fitness estimate from the day's heart rate readings, on a scale of 0 to 21."

    /// The line for a day with no Readiness score: no target is made up (issue 23).
    public static let noTargetLine = "No step target yet for this day: the target follows the morning's Readiness score."

    /// Beside the sparkle on a day well past its step target (`DynamicDailyTarget.isWellPast`).
    public static let wellPastLine = "Well past the day's target"

    /// The load line; `target` nil (no Readiness score) leaves the target out.
    public static func summaryLine(strain: CardioStrainSummary, target: DynamicDailyTarget?) -> String {
        guard let target else {
            switch strain.samplingCadence {
            case .dense:
                let scoreText = DashboardWording.number(strain.score, decimals: 1)
                let aerobic = strain.cardioMinutes > 0 ? ", \(strain.cardioMinutes)\(Wording.unitGap)m aerobic+" : ""
                return "Cardio load \(scoreText) / 21 (\(strain.band)\(aerobic)). \(noTargetLine) \(howMadeNoTarget)"
            case .sparse, .insufficient:
                return noTargetLine
            }
        }
        let targetRange = "\(formatBound(target.strainLow)) to \(formatBound(target.strainHigh))"
        let stepText = Wording.steps(target.stepGoal) ?? "\(target.stepGoal)"
        let targetSuffix = "\(target.title) target: \(stepText) steps, load \(targetRange)."
        switch strain.samplingCadence {
        case .dense:
            let scoreText = DashboardWording.number(strain.score, decimals: 1)
            if strain.cardioMinutes > 0 {
                return "Cardio load \(scoreText) / 21 (\(strain.band), \(strain.cardioMinutes)\(Wording.unitGap)m aerobic+). \(targetSuffix) \(howMade)"
            }
            return "Cardio load \(scoreText) / 21 (\(strain.band)). \(targetSuffix) \(howMade)"
        case .sparse, .insufficient:
            // Readings further apart than 10 minutes (the ring's usual 30) can't tell minutes of effort
            // from a moment: no load is shown, only the target.
            return targetOnlyLine(target: target)
        }
    }

    public static func targetOnlyLine(target: DynamicDailyTarget) -> String {
        let stepText = Wording.steps(target.stepGoal) ?? "\(target.stepGoal)"
        return "\(target.title) target: \(stepText) steps."
    }
}
