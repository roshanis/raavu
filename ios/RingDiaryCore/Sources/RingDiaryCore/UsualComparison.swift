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

    /// "Your usual is 79, the middle of your last 28 scored days."
    public var detail: String {
        "Your usual is \(usual), the middle of your last \(days) scored days."
    }

    static func phrase(delta: Int, usual: String) -> String {
        if delta == 0 { return "right at \(usual)" }
        return "\(abs(delta)) \(delta > 0 ? "above" : "below") \(usual)"
    }

    /// The comparison for `day`, from days strictly before it and no older than `windowDays` days. Nil when
    /// the day has no score, the date can't be read, or fewer than `minimumDays` earlier days have a score.
    public static func compute(day: String, score: Int?, points: [TrendScorePoint]) -> UsualComparison? {
        guard let score, let target = DayFormatters.parse(day) else { return nil }
        let earlier: [Int] = points.compactMap { pt in
            guard let value = pt.score, pt.iso < day, let date = DayFormatters.parse(pt.iso) else { return nil }
            let daysBack = Int((target.timeIntervalSince(date) / 86_400).rounded())
            return (1...windowDays).contains(daysBack) ? value : nil
        }
        guard earlier.count >= minimumDays else { return nil }
        let usual = median(earlier)
        return UsualComparison(usual: usual, delta: score - usual, days: earlier.count)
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
        guard let target = DayFormatters.parse(day) else { return nil }
        let have = points.filter { pt in
            guard pt.score != nil, pt.iso < day, let date = DayFormatters.parse(pt.iso) else { return false }
            return (1...windowDays).contains(Int((target.timeIntervalSince(date) / 86_400).rounded()))
        }.count
        guard have < minimumDays else { return nil }
        return "Learning your usual: \(have) of \(minimumDays) days"
    }

    /// Why a day's score is not set against the usual: it rests on other readings than most of the days the usual
    /// is made from. A part without a reading gives its weight to the others, so the same body can score 88 with
    /// its sleep reading and 100 without it (issue 147). The score itself stays as it is.
    public struct InputChange: Equatable, Sendable {
        /// Parts most of those days had and this one lacks, and the other way round, in plain words, sorted.
        public let missing: [String]
        public let added: [String]

        /// Under the big number, in place of "Compared with you".
        public var line: String {
            if missing.count == 1, added.isEmpty { return "Not compared: no \(missing[0]) reading" }
            return "Not compared: other readings than usual"
        }

        /// In "Why this score?".
        public var detail: String {
            var why: [String] = []
            if !missing.isEmpty { why.append("has no reading for \(Self.joined(missing))") }
            if !added.isEmpty { why.append("also counts \(Self.joined(added))") }
            return "This score \(why.joined(separator: " and ")), unlike most of your last scored days. That alone can "
                + "move it, so it is not compared with your usual."
        }

        static func joined(_ names: [String]) -> String {
            guard let last = names.last, names.count > 1 else { return names.first ?? "" }
            return names.dropLast().joined(separator: ", ") + " and " + last
        }
    }

    /// Whether `day`'s score rests on the same readings as the usual: nil when more than half of the earlier scored
    /// days have exactly its `inputs`, when the inputs aren't known, or while there is no usual yet. A reading the
    /// ring never gives is missing on those days too, so it changes nothing.
    public static func inputChange(day: String, inputs: Set<String>?, points: [TrendScorePoint]) -> InputChange? {
        guard let inputs, let target = DayFormatters.parse(day) else { return nil }
        let earlier: [Set<String>] = points.compactMap { pt in
            guard pt.score != nil, pt.iso < day, let had = pt.inputs, let date = DayFormatters.parse(pt.iso),
                  (1...windowDays).contains(Int((target.timeIntervalSince(date) / 86_400).rounded())) else { return nil }
            return had
        }
        guard earlier.count >= minimumDays, earlier.filter({ $0 == inputs }).count * 2 <= earlier.count else { return nil }
        // What most of those days had, part by part. When no single set of readings is usual, no part may stand out.
        let usual = Set(earlier.flatMap { $0 }).filter { part in earlier.filter { $0.contains(part) }.count * 2 > earlier.count }
        func names(_ parts: Set<String>) -> [String] {
            parts.map(plainName).sorted()
        }
        let missing = names(usual.subtracting(inputs)), added = names(inputs.subtracting(usual))
        guard !missing.isEmpty || !added.isEmpty else { return nil }
        return InputChange(missing: missing, added: added)
    }

    static func plainName(_ part: String) -> String {
        part == "sleep" ? "sleep" : part == "hrv" ? "HRV" : ScorePoints.inSentence(DashboardWording.partLabel(part))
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
