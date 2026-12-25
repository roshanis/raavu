import Foundation

// AskCompare: Ask Raavu's four questions that put days next to days (issue 151): Readiness since yesterday, the last
// seven nights and the last seven days of steps against the same weekdays a week earlier, and whether longer nights
// followed days with more steps. Each answer is worked out here from what the phone already has, names its dates and
// how many days it rests on, and lists the numbers behind it. They describe; none says that one thing caused another.

/// One day's Readiness as Ask reads it: its points per part, and what the score rests on.
public struct AskReadiness: Equatable, Sendable {
    public var points: ScorePoints
    public var basis: ScoreBasis

    public init(points: ScorePoints, basis: ScoreBasis) {
        self.points = points
        self.basis = basis
    }
}

extension AskRaavu {
    /// Fewest pairs of the same weekday an answer rests on: with less than four of the seven weekdays, one odd day decides.
    public static let minPairs = 4
    /// Averages closer than this are "about the same": the ring's own nights and step counts are no more exact.
    static let nearMinutes = 10
    static let nearSteps = 500
    /// Two days differ in steps only from this gap on, so a pair of near equal days says nothing about steps.
    static let stepGap = 1_000

    /// A day's steps once the whole day is counted: the ring was read on a later day, or that day at or after 21:00
    /// (`DashboardWording.dayEndHour`). Nil for a day still going on. `readAt` is a wall-clock minute ("2026-11-16T21:05").
    public static func wholeDaySteps(_ steps: Int?, day: String, readAt: String?) -> Int? {
        guard let steps, steps >= 0, let readAt else { return nil }
        let readDay = String(readAt.prefix(10))
        if readDay > day { return steps }
        return DashboardWording.activityInProgress(day: day, today: readDay, stepsReadAt: readAt) || readDay < day ? nil : steps
    }

    // MARK: Readiness since yesterday

    static func readinessFacts(nights: [AskNight], today: String, lastNightIn: Bool, locale: Locale) -> AskFacts {
        let title = "Readiness since yesterday"
        func on(_ day: String?) -> AskReadiness? { nights.first { $0.day == day }?.readiness }
        let before = IsoDay.days(today).flatMap { IsoDay.iso($0 - 1) }
        guard let now = on(today) else {
            return AskFacts(title: title, lines: ["There is no Readiness for today yet." + (lastNightIn ? "" : " " + pendingLine)])
        }
        // Today can show a score by then, from what the ring has sent so far.
        guard lastNightIn else {
            return AskFacts(title: title, lines: ["Today's Readiness isn't compared yet. " + pendingLine])
        }
        let score = now.points.score
        guard let before, let then = on(before) else {
            return AskFacts(title: title, lines: ["Readiness is \(score) today. Yesterday has none, so there is nothing to compare it with."])
        }
        let numbers = now.points.rows.map { row -> String in
            let old = then.points.rows.first { $0.name == row.name }
            return "\(row.label): \(row.earned) of \(row.available) points today, "
                + (old.map { "\($0.earned) of \($0.available) yesterday" } ?? "not counted yesterday")
        } + then.points.rows.filter { old in !now.points.rows.contains { $0.name == old.name } }
            .map { "\($0.label): not counted today, \($0.earned) of \($0.available) points yesterday" }
        let dates = " (\(DashboardWording.longDay(before, locale: locale)))"
        // Alike both ways: yesterday may have had a yardstick of the person's own that today lacks.
        guard now.basis.fits(then.basis), then.basis.fits(now.basis) else {
            return AskFacts(title: title, lines: [
                "Readiness is \(score) today and was \(then.points.score) yesterday\(dates), but the two were not scored alike.",
            ] + scoredApart(now.basis, then.basis) + ["That alone can move the score, so Raavu doesn't compare them."],
                            numbers: numbers)
        }
        let delta = score - then.points.score
        var lines = [delta == 0
            ? "Readiness is \(score) today, the same as yesterday\(dates)."
            : "Readiness is \(score) today, \(abs(delta)) \(delta > 0 ? "more" : "less") than yesterday's \(then.points.score)\(dates)."]
        // Scored alike, the rows of both days can give the same points and each day's rows add up to its score, so these
        // changes add up to `delta`.
        let moves = now.points.rows.compactMap { row -> (label: String, by: Int)? in
            guard let old = then.points.rows.first(where: { $0.name == row.name }), old.earned != row.earned else { return nil }
            return (row.label, row.earned - old.earned)
        }.sorted { abs($0.by) != abs($1.by) ? abs($0.by) > abs($1.by) : $0.label < $1.label }
        if !moves.isEmpty {
            lines.append("What moved most: " + moves.prefix(3).map { move in
                "\(ScorePoints.inSentence(move.label)) (\(abs(move.by)) \(move.by > 0 ? "more" : "fewer"))"
            }.joined(separator: ", ") + ".")
        } else if delta == 0 {
            lines.append("Every part gave the same points.")
        }
        if now.basis.own != then.basis.own {
            lines.append("Up to \(UsualComparison.nearPoints) points of this can come from how the score is worked out: "
                         + "it uses more of your own history on one of the two days.")
        }
        return AskFacts(title: title, lines: lines, numbers: numbers)
    }

    /// What sets two days' scores apart, a sentence each, at most three.
    static func scoredApart(_ now: ScoreBasis, _ then: ScoreBasis) -> [String] {
        var out: [String] = []
        for name in now.names.union(then.names).sorted() where now.part(name) != then.part(name) {
            let label = DashboardWording.partLabel(name)
            if now.part(name) == nil {
                out.append("\(label) counted yesterday and not today.")
            } else if then.part(name) == nil {
                out.append("\(label) counts today and didn't yesterday.")
            } else {
                out.append("\(label) is scored in another way today than yesterday.")
            }
        }
        if out.isEmpty { out.append("One of them uses more of your own history than the other.") }
        return Array(out.prefix(3))
    }

    // MARK: this week against the week before

    /// One weekday in the last seven days next to the same weekday a week earlier, by day number.
    struct WeekPair: Equatable { var day: Int; var now: Int; var before: Int }

    /// The seven days up to `last` that have a value, as the same weekday a week earlier has.
    static func weekPairs(_ values: [Int: Int], last: Int) -> [WeekPair] {
        ((last - 6)...last).compactMap { d in
            guard let now = values[d], let before = values[d - 7] else { return nil }
            return WeekPair(day: d, now: now, before: before)
        }
    }

    static func sleepWeekFacts(nights: [AskNight], today: String, lastNightIn: Bool, locale: Locale) -> AskFacts {
        let title = "Sleep against the week before"
        guard let t = IsoDay.days(today) else { return AskFacts(title: title, lines: ["There are no nights to compare yet."]) }
        let asleep = usable(nights, today: today, lastNightIn: lastNightIn).compactMapValues(\.asleepMinutes)
        return weekFacts(title: title, values: asleep, last: lastNightIn ? t : t - 1, near: nearMinutes,
                         what: "nights", ends: "Nights that ended ", noun: "Estimated time asleep", more: "longer", less: "shorter",
                         note: lastNightIn ? nil : pendingLine, locale: locale) { DashboardWording.shortDuration($0) }
    }

    static func stepsWeekFacts(nights: [AskNight], today: String, locale: Locale) -> AskFacts {
        let title = "Steps against the week before"
        guard let t = IsoDay.days(today) else { return AskFacts(title: title, lines: ["There are no days to compare yet."]) }
        return weekFacts(title: title, values: wholeSteps(nights), last: t - 1, near: nearSteps, what: "days", ends: "",
                         noun: "Steps a day", more: "more", less: "fewer", note: "Today isn't counted: it isn't over yet.",
                         locale: locale) { Wording.steps($0) ?? "0" }
    }

    /// Each day's steps, by day number (whole days only: see `wholeDaySteps`).
    static func wholeSteps(_ nights: [AskNight]) -> [Int: Int] {
        Dictionary(nights.compactMap { n in
            guard let d = IsoDay.days(n.day), let s = n.steps, s >= 0 else { return nil }
            return (d, s)
        }, uniquingKeysWith: { _, last in last })
    }

    private static func weekFacts(title: String, values: [Int: Int], last: Int, near: Int, what: String, ends: String,
                                  noun: String, more: String, less: String, note: String?, locale: Locale,
                                  text: (Int) -> String) -> AskFacts {
        func name(_ d: Int) -> String { IsoDay.iso(d).map { DashboardWording.longDay($0, locale: locale) } ?? "" }
        let pairs = weekPairs(values, last: last)
        let span = ends + "\(name(last - 6)) to \(name(last)), each next to the same weekday a week earlier"
        let numbers = pairs.map { "\(name($0.day)): \(text($0.now)); \(name($0.day - 7)): \(text($0.before))" }
        let tail = note.map { [$0] } ?? []
        guard pairs.count >= minPairs else {
            return AskFacts(title: title, lines: [
                span + ": \(pairs.count) of 7 weekdays have both \(what).",
                "Raavu compares them once \(minPairs) do, so that one odd day doesn't decide.",
            ] + tail, numbers: numbers)
        }
        let now = average(pairs.map(\.now)), before = average(pairs.map(\.before))
        let gap = now - before
        var lines = [span + "."]
        lines.append("\(noun): \(text(now)) on average, "
                     + (abs(gap) < near ? "about the same as the week before (\(text(before)))."
                        : "\(text(abs(gap))) \(gap > 0 ? more : less) than the week before (\(text(before)))."))
        if pairs.count < 7 {
            let left = 7 - pairs.count
            lines.append("\(left) \(left == 1 ? "weekday is" : "weekdays are") left out, because one of the two \(what) is missing.")
        }
        return AskFacts(title: title, lines: lines + tail, numbers: numbers)
    }

    // MARK: longer nights after more steps

    /// Two days on the same weekday with the night that followed each.
    struct StepPair: Equatable {
        /// The day numbers of the day with more steps and of the one with fewer.
        var high: Int, low: Int
        var highSteps: Int, lowSteps: Int
        /// Time asleep in the night after each.
        var afterHigh: Int, afterLow: Int
    }

    /// Pairs of the same weekday at least `stepGap` steps apart, each day used once, oldest first. Which days are
    /// paired depends on their steps alone, never on the nights after them.
    static func stepPairs(steps: [Int: Int], asleep: [Int: Int], through last: Int) -> [StepPair] {
        var out: [StepPair] = []
        for weekday in 0..<7 {
            let days = steps.keys.filter { $0 <= last && $0 > last - windowDays && IsoDay.weekday(days: $0) == weekday && asleep[$0 + 1] != nil }
                .sorted()
            var i = 0
            while i + 1 < days.count {
                let a = days[i], b = days[i + 1]
                let sa = steps[a] ?? 0, sb = steps[b] ?? 0
                guard abs(sa - sb) >= stepGap else { i += 1; continue }
                let (high, low) = sa > sb ? (a, b) : (b, a)
                out.append(StepPair(high: high, low: low, highSteps: max(sa, sb), lowSteps: min(sa, sb),
                                    afterHigh: asleep[high + 1] ?? 0, afterLow: asleep[low + 1] ?? 0))
                i += 2
            }
        }
        return out.sorted { max($0.high, $0.low) < max($1.high, $1.low) }
    }

    static func stepsSleepFacts(nights: [AskNight], today: String, lastNightIn: Bool, locale: Locale) -> AskFacts {
        let title = "Steps and the night after"
        guard let t = IsoDay.days(today) else { return AskFacts(title: title, lines: ["There are no days to compare yet."]) }
        func name(_ d: Int) -> String { IsoDay.iso(d).map { DashboardWording.longDay($0, locale: locale) } ?? "" }
        let asleep = usable(nights, today: today, lastNightIn: lastNightIn).compactMapValues(\.asleepMinutes)
        let pairs = stepPairs(steps: wholeSteps(nights), asleep: asleep, through: t - 1)
        let gap = Wording.steps(stepGap) ?? "\(stepGap)"
        let numbers = pairs.map { p in
            "\(name(p.high)): \(Wording.steps(p.highSteps) ?? "0") steps, then \(DashboardWording.shortDuration(p.afterHigh)) asleep; "
                + "\(name(p.low)): \(Wording.steps(p.lowSteps) ?? "0") steps, then \(DashboardWording.shortDuration(p.afterLow))"
        }
        let intro = "In the last \(windowDays) days, \(pairs.count) \(pairs.count == 1 ? "pair" : "pairs") of the same weekday "
            + "\(pairs.count == 1 ? "was" : "were") at least \(gap) steps apart, with the night after both days recorded"
        let tail = lastNightIn ? [] : [pendingLine]
        guard pairs.count >= minPairs else {
            return AskFacts(title: title, lines: [intro + ".", "Raavu compares them from \(minPairs) pairs on, so that one odd day doesn't decide."]
                            + tail, numbers: numbers)
        }
        let longer = pairs.filter { $0.afterHigh - $0.afterLow >= nearMinutes }.count
        let shorter = pairs.filter { $0.afterLow - $0.afterHigh >= nearMinutes }.count
        return AskFacts(title: title, lines: [
            intro + ".",
            "The night after the day with more steps was longer in \(longer), shorter in \(shorter) and within "
                + "\(nearMinutes) minutes in \(pairs.count - longer - shorter).",
            "Average time asleep: \(DashboardWording.shortDuration(average(pairs.map(\.afterHigh)))) after the days with more steps, "
                + "\(DashboardWording.shortDuration(average(pairs.map(\.afterLow)))) after the others.",
            "This only describes these nights. It doesn't show that the steps made the difference.",
        ] + tail, numbers: numbers)
    }
}
