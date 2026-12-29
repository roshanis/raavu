import Foundation

/// The day's step target, from the morning's Readiness (docs/SCORES.md "Raised heart rate and daily target").
public struct DynamicDailyTarget: Equatable, Sendable {
    public enum Tier: String, Equatable, Sendable {
        case push
        case steady
        case recovery
    }

    public var tier: Tier
    public var stepGoal: Int
    public var title: String
    /// The app tells the person to go easy that day: a recovery day ("Take it a bit easier today."), a flag on
    /// Readiness or the early-warning nudge (S12).
    public private(set) var takeItEasy = false

    /// Steps from this share of `stepGoal` up, in percent, are well past it (issue 168).
    public static let wellPastPercent = 120

    /// Whether starlings may rise from the Activity card's step bar: `steps` well past this day's target. Never on a
    /// day the app says to take it easy: it must not cheer for walking more then (promise S12).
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

    public init(tier: Tier, stepGoal: Int, title: String) {
        self.tier = tier
        self.stepGoal = stepGoal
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
                title: "Steady day"
            )
        }

        if r < 70 {
            return DynamicDailyTarget(
                tier: .recovery,
                stepGoal: max(4_500, round500(Double(baseSteps) * 0.65)),
                title: "Recovery day"
            )
        }
        if flagged || r < 85 {
            return DynamicDailyTarget(
                tier: .steady,
                stepGoal: round500(Double(baseSteps) * 1.0),
                title: "Steady day"
            )
        }
        return DynamicDailyTarget(
            tier: .push,
            stepGoal: min(14_000, round500(Double(baseSteps) * 1.2)),
            title: "Push day"
        )
    }
}

/// The words under the steps on the Activity card.
public enum DailyTargetWording {
    /// The line for a day with no Readiness score: no target is made up (issue 23).
    public static let noTargetLine = "No step target yet for this day: the target follows the morning's Readiness score."

    /// Beside the small bird on a day well past its step target (`DynamicDailyTarget.isWellPast`).
    public static let wellPastLine = "Well past the day's target"

    /// "Steady day target: 9,000 steps." With a raised heart rate that day, the minutes come first and how they are
    /// made comes last. `soFar`: today, where the minutes name the time of the last reading.
    public static func line(raised: RaisedHeartRate?, target: DynamicDailyTarget?, soFar: Bool = false) -> String {
        let goal = target.map { "\($0.title) target: \(Wording.steps($0.stepGoal) ?? "\($0.stepGoal)") steps." } ?? noTargetLine
        guard let minutes = raised?.line(soFar: soFar) else { return goal }
        return "\(minutes) \(goal) \(RaisedHeartRate.howMade)"
    }
}
