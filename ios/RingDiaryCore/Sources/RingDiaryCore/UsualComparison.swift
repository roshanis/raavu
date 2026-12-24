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

    /// Why a day's Readiness is not set against the usual: a reading counts in it that didn't count on at least half
    /// of the days the usual is made from, or the other way round. A part that doesn't count gives its weight to the
    /// others, so the same body can score 88 with its sleep and 100 without it (issue 147). The score stays as it is.
    public struct InputChange: Equatable, Sendable {
        public struct Part: Equatable, Sendable {
            /// In plain words: "sleep", "HRV".
            public let name: String
            /// On how many of the earlier scored days it counted.
            public let days: Int
        }

        /// Not counted in this score, though it counted on half or more of those days; and the other way round.
        public let missing: [Part]
        public let added: [Part]
        /// How many earlier scored days there are.
        public let days: Int

        /// Under the big number, in place of "Compared with you". It says "not counted", never "no reading": the
        /// phone can have tonight's HRV and still lack the earlier nights to compare it with.
        public var line: String {
            if missing.count == 1, added.isEmpty { return "Not compared: \(missing[0].name) not counted" }
            return "Not compared: different readings counted"
        }

        /// In "Why this score?".
        public var detail: String {
            func start(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }
            let why = missing.map { "\(start($0.name)) isn't counted in this score. It counted on \($0.days) of your last \(days) scored days." }
                + added.map { "\(start($0.name)) is counted in this score. It counted on only \($0.days) of your last \(days) scored days." }
            return why.joined(separator: " ") + " That alone can move the score, so it is not compared with your usual."
        }
    }

    /// The parts that are readings of the night. Activity balance is left out: it starts to count on a new person's
    /// eighth day, and with its 10 of 100 points it moves a score too little to hide the line for a week.
    static let readings = ["hrv": "HRV", "resting_hr": "resting heart rate", "temperature": "skin temperature", "sleep": "sleep"]

    /// Whether `day`'s score rests on other readings than the usual: `inputs` are the parts of the score on the page.
    /// Nil when every reading counted, or didn't, on more than half of the earlier scored days as it does here, when
    /// the inputs aren't known, or while there is no usual yet. An even split is a change in both directions: the
    /// usual then lies between two kinds of days. A reading the ring never gives changes nothing.
    public static func inputChange(day: String, inputs: Set<String>?, points: [TrendScorePoint]) -> InputChange? {
        guard let inputs, let target = DayFormatters.parse(day) else { return nil }
        let earlier: [Set<String>] = points.compactMap { pt in
            guard pt.score != nil, pt.iso < day, let had = pt.inputs, let date = DayFormatters.parse(pt.iso),
                  (1...windowDays).contains(Int((target.timeIntervalSince(date) / 86_400).rounded())) else { return nil }
            return had
        }
        guard earlier.count >= minimumDays else { return nil }
        var missing: [InputChange.Part] = [], added: [InputChange.Part] = []
        for (key, name) in readings.sorted(by: { $0.key < $1.key }) {
            let part = InputChange.Part(name: name, days: earlier.filter { $0.contains(key) }.count)
            if inputs.contains(key) {
                if part.days * 2 <= earlier.count { added.append(part) }
            } else if part.days * 2 >= earlier.count {
                missing.append(part)
            }
        }
        guard !missing.isEmpty || !added.isEmpty else { return nil }
        return InputChange(missing: missing, added: added, days: earlier.count)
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
