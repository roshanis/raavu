import Foundation

// ExperimentMix: what else was different on the nights with the habit, with the real counts (docs/SCORES.md "Personal
// experiments"). Another tag, or a late bedtime, that goes along with the habit on most nights can't be told apart from
// it, and the card says so in place of its fixed line about other factors.

enum ExperimentMix {
    /// Nights another tag, travel or an early warning needs before it is named.
    static let minNights = 3
    /// Minutes past the average bedtime of the nights without the habit.
    static let lateBy = 60.0

    /// The one line, nil when nothing stands out. Only one: another tag first, then a late bedtime, then nights that were
    /// tagged Travel or had an early warning.
    static func sentence(_ habit: ExperimentHabit, _ sorted: ExperimentEvaluator.Sorted, headline: ExperimentAnswer) -> String? {
        let sorted = shown(sorted, headline), group = compared(habit, sorted, headline: headline)
        return sameNights(habit, group, base: sorted.base)?.line
            ?? lateNights(habit, group, base: sorted.base, headline: headline)
            ?? unusualNights(habit, sorted.base.nights + sorted.all.nights)
    }

    /// The lines under a habit kept every day. Before and during are different weeks, so that is always said, and what was
    /// unusual is counted for each of the two, from one night on.
    static func sentences(_ experiment: PersonalExperiment, _ sorted: ExperimentEvaluator.Sorted, headline: ExperimentAnswer,
                          taggedBefore: Int) -> [String] {
        let habit = experiment.habit, sorted = shown(sorted, headline), group = compared(habit, sorted, headline: headline)
        var out = ["These are different weeks, so anything else that changed between them can be behind this too."]
        if let tag = habit.tag, taggedBefore > 0 || tag.daily?.goesWithout == true {
            out.append("\(tag.label) was tagged on \(taggedBefore == 0 ? "none" : "\(taggedBefore)") of the \(experiment.targetDays) days before.")
        }
        func counts(_ has: (ExperimentEvaluator.Night) -> Bool) -> (text: String, one: Bool)? {
            let n = [(sorted.base.nights.filter(has).count, "before"), (sorted.all.nights.filter(has).count, "during")].filter { $0.0 > 0 }
            guard let first = n.first else { return nil }
            let rest = n.dropFirst().map { " and \($0.0) \($0.1)" }.joined()
            return ("\(first.0) \(first.0 == 1 ? "night" : "nights") \(first.1)\(rest)", n.map(\.0).reduce(0, +) == 1)
        }
        // Travel that goes along with the habit has the two periods in the same line.
        let travel = counts { $0.tags?.contains(.travel) == true }
        let trips = [sorted.base, sorted.all].map { $0.nights.filter { $0.tags?.contains(.travel) == true }.count }
        let before = trips[0] == 0 ? "none" : "\(trips[0]) \(trips[0] == 1 ? "night" : "nights")"
        let along = sameNights(habit, group, base: sorted.base, travel: " (\(before) before and \(trips[1]) during in all)")
        if let line = along?.line ?? lateNights(habit, group, base: sorted.base, headline: headline) { out.append(line) }
        if let travel, along?.tag != .travel { out.append("\(travel.text) \(travel.one ? "was" : "were") tagged Travel.") }
        if let warned = counts(\.warned) { out.append("On \(warned.text), \(harder).") }
        return out
    }

    private static let harder = "your body seemed to be working harder than usual"

    /// Only the nights behind the headline: those with its reading and, when the habit is in steps, with an amount.
    private static func shown(_ sorted: ExperimentEvaluator.Sorted, _ headline: ExperimentAnswer) -> ExperimentEvaluator.Sorted {
        func read(_ nights: [ExperimentEvaluator.Night]) -> [ExperimentEvaluator.Night] { nights.filter { $0.values[headline.measure] != nil } }
        var out = sorted
        out.base.nights = read(sorted.base.nights)
        for i in out.steps.indices { out.steps[i].nights = read(sorted.steps[i].nights) }
        out.all.nights = headline.steps.count > 2 ? out.steps.flatMap(\.nights) : read(sorted.all.nights)
        return out
    }

    /// The nights the line is about: those with the habit, or the last step when the change begins there. Of the
    /// person's own days it is always the last step, the bigger days or later bedtimes.
    private static func compared(_ habit: ExperimentHabit, _ sorted: ExperimentEvaluator.Sorted,
                                 headline: ExperimentAnswer) -> ExperimentEvaluator.Group {
        guard headline.steps.count > 2, let top = sorted.steps.last, habit.tag == nil || headline.steps.last?.begins == true else {
            return sorted.all
        }
        return top
    }

    /// Whether most of `with` have it, and at most half as large a part of `without`.
    private static func goesAlong(_ n: Int, of with: Int, _ m: Int, of without: Int) -> Bool {
        n >= minNights && 2 * n > with && without > 0 && 2 * m * with <= n * without
    }

    /// `travel` goes into the line when Travel is the tag it names.
    private static func sameNights(_ habit: ExperimentHabit, _ group: ExperimentEvaluator.Group, base: ExperimentEvaluator.Group,
                                   travel: String = "") -> (tag: TagKind, line: String)? {
        // These make the steps of a day themselves.
        let part: Set<TagKind> = habit == .steps ? [.workout, .morningWalk, .eveningWalk, .restDay] : []
        var most: (tag: TagKind, nights: Int)?
        for tag in TagKind.allCases where tag != habit.tag && !part.contains(tag) {
            // On both sides without the days whose entry can't say whether it happened.
            func offered(_ nights: [ExperimentEvaluator.Night]) -> [ExperimentEvaluator.Night] { nights.filter { !$0.notOffered.contains(tag) } }
            func tagged(_ nights: [ExperimentEvaluator.Night]) -> Int { nights.filter { $0.tags?.contains(tag) == true }.count }
            // Nights with nothing tapped say nothing about a tag; when most of the others are like that it is not named.
            let others = offered(base.nights), known = others.filter { $0.tags != nil }
            let n = tagged(group.nights)
            // Most of all nights with the habit, also of those that can't say.
            guard 2 * known.count >= others.count, 2 * n > group.nights.count,
                  goesAlong(n, of: offered(group.nights).count, tagged(known), of: known.count), n > most?.nights ?? 0 else { continue }
            most = (tag, n)
        }
        return most.map { most in
            (most.tag, "\(most.tag.label) was also tagged on \(most.nights) of the \(group.nights.count) nights \(group.name.phrase)"
                + "\(most.tag == .travel ? travel : ""), so the two can't be told apart.")
        }
    }

    /// Not where bedtime is what the experiment is about, or what the card's sentence is about.
    private static func lateNights(_ habit: ExperimentHabit, _ group: ExperimentEvaluator.Group, base: ExperimentEvaluator.Group,
                                   headline: ExperimentAnswer) -> String? {
        guard habit != .bedtime, headline.measure != .bedtime else { return nil }
        let with = group.nights.compactMap { $0.values[.bedtime] }, without = base.nights.compactMap { $0.values[.bedtime] }
        guard !without.isEmpty else { return nil }
        let late = WeekReview.mean(without) + lateBy
        let n = with.filter { $0 >= late }.count
        guard goesAlong(n, of: with.count, without.filter { $0 >= late }.count, of: without.count) else { return nil }
        return "On \(n) of the \(with.count) nights \(group.name.phrase) you also went to bed an hour or more later than usual, so the two can't be told apart."
    }

    private static func unusualNights(_ habit: ExperimentHabit, _ nights: [ExperimentEvaluator.Night]) -> String? {
        let travel = habit == .tag(.travel) ? 0 : nights.filter { $0.tags?.contains(.travel) == true }.count
        let warned = nights.filter(\.warned).count
        switch (travel >= minNights, warned >= minNights) {
        case (true, true): return "\(travel) of these nights were tagged Travel, and on \(warned) \(harder). Both can change them too."
        case (true, false): return "\(travel) of these nights were tagged Travel, which can change them too."
        case (false, true): return "On \(warned) of these nights \(harder), which can change them too."
        case (false, false): return nil
        }
    }
}
