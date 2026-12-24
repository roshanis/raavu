import Foundation

/// "Compared with you": one day's score next to the person's own usual, the line under the big number on
/// Today. The usual is the median of the scores on the 28 days before the day shown (the day itself never
/// counts), so one odd morning moves it little. It compares a person only with their own history, never
/// with other people, and it changes no score: it only reads the numbers the app already shows.
public struct UsualComparison: Equatable, Sendable {
    /// Where the day stands next to the usual. The morning tint reads this, never the score itself.
    public enum Standing: String, Equatable, Sendable {
        case above, atUsual, below
    }

    /// The days looked back over.
    public static let windowDays = 28
    /// Scored days needed in that window before a usual is shown.
    public static let minimumDays = 7
    /// Within this many points of the usual, the day counts as "at your usual" for the tint (the line
    /// still says the exact difference).
    public static let nearPoints = 2

    /// The median of the earlier scores, rounded to a whole point (half up).
    public let usual: Int
    /// The day's score minus the usual.
    public let delta: Int
    /// How many scored days the usual is made from.
    public let days: Int
    /// How many scored days the window has, when some of them were scored from other parts and don't count.
    public private(set) var scoredDays: Int?

    public var standing: Standing {
        if delta > Self.nearPoints { return .above }
        if delta < -Self.nearPoints { return .below }
        return .atUsual
    }

    /// "Compared with you: 5 above your usual".
    public var line: String {
        "Compared with you: \(Self.phrase(delta: delta, usual: "your usual"))"
    }

    /// The short form beside a smaller score: "3 above usual".
    public var shortLine: String {
        Self.phrase(delta: delta, usual: "usual")
    }

    /// "Your usual is 79, the middle of your last 28 scored days." With days left out it says which count.
    public var detail: String {
        guard let scoredDays else { return "Your usual is \(usual), the middle of your last \(days) scored days." }
        return "Your usual is \(usual), the middle of the \(days) of your last \(scoredDays) scored days that were scored like this one."
    }

    static func phrase(delta: Int, usual: String) -> String {
        if delta == 0 { return "right at \(usual)" }
        return "\(abs(delta)) \(delta > 0 ? "above" : "below") \(usual)"
    }

    /// The comparison for `day`, from days strictly before it and no older than `windowDays` days. Nil when
    /// the day has no score, the date can't be read, or fewer than `minimumDays` earlier days have a score. With
    /// `parts` (Readiness) only the days that counted the same parts in the same way make the usual (`Unlike`).
    public static func compute(day: String, score: Int?, parts: Set<String>? = nil,
                               points: [TrendScorePoint]) -> UsualComparison? {
        guard let score, let earlier = scoredDays(before: day, points: points) else { return nil }
        let same = like(parts, earlier)
        guard same.count >= minimumDays else { return nil }
        let usual = median(same.compactMap(\.score))
        return UsualComparison(usual: usual, delta: score - usual, days: same.count,
                               scoredDays: same.count == earlier.count ? nil : earlier.count)
    }

    /// The days of `earlier` that were scored from `parts`; all of them when the parts are not known.
    static func like(_ parts: Set<String>?, _ earlier: [TrendScorePoint]) -> [TrendScorePoint] {
        guard let parts else { return earlier }
        return earlier.filter { $0.parts.map { alike($0, parts) } ?? false }
    }

    /// Whether two days counted the same parts in the same way. A night timed against fixed hours without losing points
    /// is like one timed against the person's own, so nobody waits for a change that did nothing.
    static func alike(_ a: Set<String>, _ b: Set<String>) -> Bool {
        if a == b { return true }
        let nights: Set<String> = ["sleep", fixedHours, fixedHoursLoss]
        return a.subtracting(nights) == b.subtracting(nights) && a.isDisjoint(with: nights) == b.isDisjoint(with: nights)
            && Set([a, b].flatMap { $0.intersection(nights) }) != ["sleep", fixedHoursLoss]
    }

    /// The scored days of `day`'s window, nil when the date can't be read.
    static func scoredDays(before day: String, points: [TrendScorePoint]) -> [TrendScorePoint]? {
        guard let target = DayFormatters.parse(day) else { return nil }
        return points.filter { pt in
            guard pt.score != nil, pt.iso < day, let date = DayFormatters.parse(pt.iso) else { return false }
            return (1...windowDays).contains(Int((target.timeIntervalSince(date) / 86_400).rounded()))
        }
    }

    /// Why a score is not put next to a usual: too few earlier days rest on the same parts.
    /// The weight of a missing part goes to the others, so the same night can score 88 with Sleep and 100
    /// without it, and that is no gain. Nor is it one when HRV and resting heart rate go from the 14 days before to
    /// the normal range, which can score the same night 99 in place of 92, or when a late night no longer loses points
    /// for its times.
    public struct Unlike: Equatable, Sendable {
        /// In place of "Compared with you: ...".
        public let line: String
        /// For "Why this score?", in place of `detail` and `line`.
        public let detail: String
    }

    /// Nil when `day`'s score can be compared, and when there is nothing to say (parts not known, or still
    /// fewer than `minimumDays` scored days). No score is worked out again for this.
    public static func unlike(day: String, parts: Set<String>?, points: [TrendScorePoint]) -> Unlike? {
        guard let parts, let earlier = scoredDays(before: day, points: points), earlier.count >= minimumDays
        else { return nil }
        let same = like(parts, earlier)
        guard same.count < minimumDays else { return nil }

        // The parts that differ on the most days, two at most.
        var differing: [(days: Int, text: String)] = []
        for name in Set(earlier.flatMap { $0.parts ?? [] }.map(partName) + parts.map(partName)).sorted() {
            let label = DashboardWording.partLabel(name), now = way(name, in: parts)
            let theirs = earlier.map { way(name, in: $0.parts ?? []) }
            let missing = theirs.filter { ($0 == nil) != (now == nil) }.count
            differing.append((missing, "\(label) \(now == nil ? "doesn't count" : "counts") in this score"))
            guard let now else { continue }
            let otherWay = theirs.compactMap { $0 }.filter { !alike([$0], [now]) }.count
            differing.append((otherWay, newWay(label, now)))
        }
        let changes = differing.filter { $0.days > 0 }.sorted { $0.days > $1.days }.prefix(2)
            .map { "\($0.text), unlike on \($0.days) of your last \(earlier.count) scored days." }
        // A day that differs from the one before it may be the only one, so it isn't called learning.
        let line: String
        if let last = earlier.max(by: { $0.iso < $1.iso }), !alike(last.parts ?? [], parts) {
            line = Set((last.parts ?? []).map(partName)) == Set(parts.map(partName))
                ? "Not compared: scored in another way than before" : "Not compared: different readings counted this time"
        } else {
            line = "Learning your usual again: \(same.count) of \(minimumDays) days"
        }
        return Unlike(
            line: line,
            detail: (changes + ["That alone can move the score, so it is not compared with your usual."]).joined(separator: " "))
    }

    /// How a part is named in `TrendScorePoint.parts` when it was scored against the normal range.
    public static func rangePart(_ name: String) -> String { name + rangeSuffix }

    /// Last night in `TrendScorePoint.parts` when its times were scored against fixed hours, as before the person's own
    /// usual hours are known: without a loss, and with one. The same late night loses nothing against the person's own.
    public static let fixedHours = "sleep/fixed hours"
    public static let fixedHoursLoss = "sleep/fixed hours, points lost"

    private static let rangeSuffix = "/range"

    private static func partName(_ part: String) -> String {
        part.split(separator: "/").first.map(String.init) ?? part
    }

    /// How a part in `parts` was scored, when there is more than one way ("hrv/range"); nil when it didn't count.
    private static func way(_ name: String, in parts: Set<String>) -> String? {
        parts.first { partName($0) == name }
    }

    /// "HRV balance is scored against your usual range now".
    private static func newWay(_ label: String, _ way: String) -> String {
        if partName(way) == "sleep" {
            return "\(label)'s times are scored against \(way != "sleep" ? "fixed hours" : "your own usual hours") now"
        }
        return "\(label) is scored against your \(way.hasSuffix(rangeSuffix) ? "usual range" : "last 14 days") now"
    }

    /// Whether the caller holds every day of `day`'s window. Today's page reads a fixed number of calendar
    /// days ending today (`loadedDays`), so only a day near today has all 28 days before it in hand; for
    /// an older day the earlier scores exist on the phone but were not read, and a usual made from the
    /// few that were would be a different number. Then nothing is shown, neither a usual nor "Learning".
    public static func windowIsLoaded(day: String, today: String, loadedDays: Int) -> Bool {
        guard let d = DayFormatters.parse(day), let t = DayFormatters.parse(today) else { return false }
        let back = Int((t.timeIntervalSince(d) / 86_400).rounded())
        return back >= 0 && back + windowDays < loadedDays
    }

    /// While the usual is still being learned: "Learning your usual: 3 of 7 days". Nil once there are enough.
    public static func learningLine(day: String, points: [TrendScorePoint]) -> String? {
        guard let have = scoredDays(before: day, points: points)?.count, have < minimumDays else { return nil }
        return "Learning your usual: \(have) of \(minimumDays) days"
    }

    static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[mid] }
        return Int((Double(sorted[mid - 1] + sorted[mid]) / 2).rounded(.toNearestOrAwayFromZero))
    }
}

/// Words for the smaller scores at the top of Today.
public enum TodayHeroWording {
    /// Under the step count shown in place of today's Activity score while the day is still in progress.
    public static let stepsSoFarCaption = "steps so far"

    /// Today's Activity while the day is in progress: the steps so far ("1,240"), shown in place of a
    /// score that is still low only because the day has just begun. Nil when there are no steps to show
    /// (not in progress, or no count), and then the score is shown as on any other day.
    public static func stepsSoFar(inProgress: Bool, steps: Int?) -> String? {
        guard inProgress, let steps, steps >= 0 else { return nil }
        return Wording.steps(steps)
    }

    /// VoiceOver: "Activity in progress, 1,240 steps so far".
    public static func spokenStepsSoFar(title: String, steps: String) -> String {
        "\(title) in progress, \(steps) \(stepsSoFarCaption)"
    }
}
