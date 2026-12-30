import Foundation

/// "Compared with you": one day's score next to the person's own usual, the line under the big number on
/// Today. The usual is the median of the scores on the 28 days before the day shown (the day itself never
/// counts), so one odd morning moves it little. It compares a person only with their own history, never
/// with other people, and it changes no score: only the scores the app shows go into the displayed median.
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
    /// What sets most of the days left out apart from this one.
    public private(set) var leftOut: String?
    /// Changing how sleep or temperature counts makes the direction uncertain.
    public private(set) var couldBeTheYardstick = false
    /// The fixed values that some of these days used, in the note.
    private(set) var fixedValues = ""

    public var standing: Standing {
        couldBeTheYardstick ? .atUsual : Self.standing(delta: delta)
    }

    private static func standing(delta: Int, within points: Int = nearPoints) -> Standing {
        if delta > points { return .above }
        if delta < -points { return .below }
        return .atUsual
    }

    /// "Compared with you: 5 above your usual".
    public var line: String {
        "Compared with you: \(phrase(usual: "your usual"))"
    }

    /// The short form beside a smaller score: "3 above usual".
    public var shortLine: String {
        phrase(usual: "usual")
    }

    /// "Your usual is 79, the middle of your last 28 scored days." With days left out it says which count.
    public var detail: String {
        guard let scoredDays else { return "Your usual is \(usual), the middle of your last \(days) scored days." + yardstickNote }
        return "Your usual is \(usual), the middle of the \(days) of your last \(scoredDays) scored days that were scored like this one."
            + (leftOut.map { " " + $0 } ?? "") + yardstickNote
    }

    /// "Why this score?" already gives the comparison in the note when the difference is uncertain.
    public var detailForSheet: String {
        couldBeTheYardstick ? detail : "\(detail) \(line)."
    }

    private var yardstickNote: String {
        couldBeTheYardstick ? " Some days used \(fixedValues). "
            + "That makes the comparison less certain, so this one counts as about your usual." : ""
    }

    func phrase(usual: String) -> String {
        if couldBeTheYardstick { return "about \(usual)" }
        if delta == 0 { return "right at \(usual)" }
        return "\(abs(delta)) \(delta > 0 ? "above" : "below") \(usual)"
    }

    /// The comparison for `day`, from days strictly before it and no older than `windowDays` days. Nil when
    /// the day has no score, the date can't be read, or fewer than `minimumDays` earlier days have a score. With
    /// `basis` (Readiness, Sleep) only the days that were scored alike make the usual (`ScoreBasis.isLike`, `Unlike`).
    public static func compute(day: String, score: Int?, basis: ScoreBasis? = nil,
                               points: [TrendScorePoint]) -> UsualComparison? {
        guard let score, let earlier = scoredDays(before: day, points: points) else { return nil }
        return compute(score: score, basis: basis, earlier: earlier)
    }

    /// Reuse the same window when checking a four-week high.
    static func compute(score: Int, basis: ScoreBasis?, earlier: [TrendScorePoint]) -> UsualComparison? {
        let same = like(basis, earlier)
        guard same.count >= minimumDays else { return nil }
        let usual = median(same.compactMap(\.score))
        var out = UsualComparison(usual: usual, delta: score - usual, days: same.count)
        if let basis, out.delta != 0 {
            out.couldBeTheYardstick = out.uncertain(basis, same)
            if out.couldBeTheYardstick { out.fixedValues = fixedValues([basis] + same.compactMap(\.basis)) }
        }
        if let basis, same.count < earlier.count {
            out.scoredDays = earlier.count
            out.leftOut = differences(basis, earlier).first
        }
        return out
    }

    /// The fixed values used on at least one of `days`, which all have the same parts. A value whose part doesn't count is
    /// left out: Sleep has no temperature part, and in Readiness a part can be missing.
    private static func fixedValues(_ days: [ScoreBasis]) -> String {
        func used(_ own: String) -> Bool { days.contains { !$0.own.contains(own) } }
        let temperature = days.first?.part("temperature") != nil
        let hours = !temperature || days.first?.part("sleep") != nil
        return [hours && used("sleep_hours") ? "fixed sleep hours" : nil,
                temperature && used("temperature") ? "a fixed temperature swing" : nil]
            .compactMap { $0 }.joined(separator: " or ")
    }

    /// Whether the difference can come from the yardsticks alone. It can't when it also shows with one way of scoring for
    /// today and all these days: with a tint it has to keep the tint, and at 1 or 2 points to stay above or below.
    private func uncertain(_ basis: ScoreBasis, _ same: [TrendScorePoint]) -> Bool {
        let near = abs(delta) > Self.nearPoints ? Self.nearPoints : 0
        return !Self.holdsWithOneWay(score: usual + delta, basis, same, above: delta > 0) { score, earlier in
            Self.standing(delta: score - Self.median(earlier), within: near) == Self.standing(delta: delta, within: near)
        }
    }

    /// Whether `test` holds for the day's score and the earlier ones when one way of scoring is used for all of them. A day
    /// from before that way was known counts with the score that speaks most against it, of all it could have had: the
    /// highest when the day shown is to be `above`, else the lowest. So what holds would hold whatever that day had scored.
    static func holdsWithOneWay(score: Int, _ basis: ScoreBasis, _ earlier: [TrendScorePoint], above: Bool,
                                _ test: (Int, [Int]) -> Bool) -> Bool {
        basis.scoreWithOnly.merging([basis.own: score]) { $1 }.contains { way, score in
            test(score, earlier.map { day in
                if let known = day.basis?.own == way ? day.score : day.basis?.scoreWithOnly[way] { return known }
                let could = day.basis?.couldBe[way] ?? 0...100
                return above ? could.upperBound : could.lowerBound
            })
        }
    }

    /// The days of `earlier` that were scored alike; all of them when the basis is not known.
    static func like(_ basis: ScoreBasis?, _ earlier: [TrendScorePoint], within points: Int = nearPoints) -> [TrendScorePoint] {
        guard let basis else { return earlier }
        return earlier.filter { $0.basis.map { basis.isLike($0, within: points) } ?? false }
    }

    /// The scored days of `day`'s window, nil when the date can't be read.
    static func scoredDays(before day: String, points: [TrendScorePoint]) -> [TrendScorePoint]? {
        guard let target = DayFormatters.parse(day) else { return nil }
        return points.filter { pt in
            guard pt.score != nil, pt.iso < day, let date = DayFormatters.parse(pt.iso) else { return false }
            return (1...windowDays).contains(Int((target.timeIntervalSince(date) / 86_400).rounded()))
        }
    }

    /// Why a score is not put next to a usual: too few earlier days were scored alike.
    /// The weight of a missing part goes to the others, so the same night can score 88 with Sleep and 100
    /// without it, and that is no gain. Nor is it one when HRV and resting heart rate go from the 14 days before to
    /// the normal range, which can score the same night 99 in place of 92, or when the person's own sleep hours or
    /// temperature swing are known and the same night loses fewer points.
    public struct Unlike: Equatable, Sendable {
        /// In place of "Compared with you: ...".
        public let line: String
        /// For "Why this score?", in place of `detail` and `line`.
        public let detail: String
    }

    /// Nil when `day`'s score can be compared, and when there is nothing to say (basis not known, or still
    /// fewer than `minimumDays` scored days).
    public static func unlike(day: String, basis: ScoreBasis?, points: [TrendScorePoint]) -> Unlike? {
        guard let basis, let earlier = scoredDays(before: day, points: points), earlier.count >= minimumDays
        else { return nil }
        let same = like(basis, earlier)
        guard same.count < minimumDays else { return nil }

        // Which days are like this one depends on this score, so the count can go down too: it isn't called learning.
        let line: String
        if let last = earlier.max(by: { $0.iso < $1.iso })?.basis, !basis.isLike(last) {
            line = last.names == basis.names
                ? "Scored in another way than before, so not compared" : "Different readings counted this time, so not compared"
        } else {
            line = "Not compared yet: \(same.count) of \(minimumDays) days scored the same way"
        }
        let why = differences(basis, earlier).prefix(2) + ["That alone can move the score, so it is not compared with your usual."]
        return Unlike(line: line, detail: why.joined(separator: " "))
    }

    /// A sentence for each thing that sets this day apart from some of `earlier`, the one with the most days first.
    private static func differences(_ basis: ScoreBasis, _ earlier: [TrendScorePoint]) -> [String] {
        let others = earlier.compactMap(\.basis)
        var found: [(days: Int, text: String)] = []
        for name in others.reduce(basis.names, { $0.union($1.names) }).sorted() {
            let label = DashboardWording.partLabel(name), now = basis.part(name)
            let missing = others.filter { ($0.part(name) == nil) != (now == nil) }.count
            found.append((missing, "\(label) \(now == nil ? "doesn't count in this score, as it did" : "counts in this score, which it didn't")"))
            guard let now else { continue }
            let otherWay = others.compactMap { $0.part(name) }.filter { $0 != now }.count
            let against = ScoreBasis.isRange(now) ? "usual range" : "last 14 days"
            found.append((otherWay, "\(label) is scored against your \(against) now. It was scored another way"))
        }
        // Named only when it can have set a day apart, here and below.
        for own in basis.ownThatMatter.sorted() where others.contains(where: { !$0.own.contains(own) && !basis.ownFits($0) }) {
            let (part, text) = own == "sleep_hours"
                ? ("sleep", "Previous night's times are scored against your own usual hours now. They were scored against fixed hours")
                : ("temperature", "Skin temperature is scored against your own usual swing now. It was scored against a fixed one")
            // Only days on which the reading counted were scored against anything.
            found.append((others.filter { $0.part(part) != nil && !$0.own.contains(own) }.count, text))
        }
        // The other way round: a yardstick this day lacks, because readings are missing or the sleep times vary too much.
        for (own, part, text) in [
            ("sleep_hours", "sleep", "Previous night's times are scored against fixed hours now. They were scored against your own usual hours"),
            ("temperature", "temperature", "Skin temperature is scored against a fixed swing now. It was scored against your own usual one"),
        ] where !basis.own.contains(own) && basis.part(part) != nil
            && others.contains(where: { $0.ownThatMatter.contains(own) && !$0.ownFits(basis) }) {
            // It counts every day that used it, also those it moved by a point or two.
            found.append((others.filter { $0.part(part) != nil && $0.own.contains(own) }.count, text))
        }
        return found.filter { $0.days > 0 }.sorted { $0.days > $1.days }
            .map { "\($0.text) on \($0.days) of your last \(earlier.count) scored days." }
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

/// Words for the scores at the top of Today, and for the Activity card's header.
public enum TodayHeroWording {
    /// The line under the first score, and the small one below it. The comparison with the person's usual comes first. While
    /// the usual range is being learned that is the only other thing said, so there is one count of nights and not three:
    /// under the comparison, or in its place. Without it, why the score isn't compared (`UsualComparison.unlike`),
    /// or how many of the 7 days a comparison needs are there.
    public static func usualLines(compared: String?, learning: String?, notCompared: String?,
                                  learningDays: String?) -> (line: String?, small: String?) {
        if let compared { return (compared, learning) }
        return (learning ?? notCompared ?? learningDays, nil)
    }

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
