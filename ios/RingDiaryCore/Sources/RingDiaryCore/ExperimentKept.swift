import Foundation

// ExperimentKept: a habit kept every day, against as many days before it (docs/SCORES.md "Personal experiments"). For what
// has no days with and days without to compare: magnesium every night, or a month without alcohol.

extension ExperimentEvaluator {
    /// The days a habit was kept on, of those that are over (today counts once it was answered, either way).
    struct Kept {
        let tag: TagKind
        let habit: DailyHabit
        let log: DayTagLog
        /// The first day of the habit; the days before it are the other side.
        let start: Int
        var days: Set<Int> = []
        /// Days so far that were kept or could have been. Past the planned days only those with a tap: the habit counts on,
        /// but its answer doesn't go away because nothing is tapped any more.
        var asked = 0
        /// Days before the habit that already had the tag.
        private(set) var taggedBefore = 0

        init(_ tag: TagKind, log: DayTagLog, span: ClosedRange<Int>, planned: Int, now: Int) {
            self.tag = tag
            self.log = log
            habit = tag.daily ?? DailyHabit(title: tag.label, question: tag.label, goesWithout: false, name: .init(row: tag.label, phrase: tag.experimentWords.after))
            start = span.lowerBound
            guard now >= start else { return }
            for day in start...min(now, span.upperBound) {
                let kept = isKept(day)
                if kept { days.insert(day) }
                let over = day < now && (day < start + planned || IsoDay.iso(day).map { log.counts(for: tag, on: $0) } == true)
                if kept || over || answer(day) != nil { asked += 1 }
            }
        }

        private func answer(_ day: Int) -> TagAnswer? { IsoDay.iso(day).flatMap { log.answer(for: tag, on: $0) } }

        /// Going without is kept on a day with a tap that isn't the tag: "No", another tag or "Nothing to tag". A day
        /// with nothing tapped isn't known, so it isn't kept.
        private func isKept(_ day: Int) -> Bool {
            if case .yes = answer(day) { return !habit.goesWithout }
            return habit.goesWithout && IsoDay.iso(day).map { log.counts(for: tag, on: $0) } == true
        }

        var isMostDays: Bool { 2 * days.count > asked }

        /// "kept on 11 of 14 days"; only read once a day was asked about.
        var line: String { "kept on \(days.count) of \(asked) \(asked == 1 ? "day" : "days")" }

        /// The nights of the `length` days before the habit, whatever was tapped then, against those after a day it was
        /// kept on. An amount puts these in steps, as for days with a tag.
        mutating func sort(_ nights: [(day: Int, night: Night)], before length: Int) -> Sorted {
            taggedBefore = (start - length..<start).filter { if case .yes = answer($0) { return true } else { return false } }.count
            let with = nights.filter { days.contains($0.day) }.map { n -> (amount: Int?, night: Night) in
                if case .yes(let amount) = answer(n.day) { return (amount, n.night) }
                return (nil, n.night)
            }
            var out = ExperimentEvaluator.sort(tag, with: with, without: nights.filter { $0.day < start }.map(\.night))
            out.base.name = .init(row: "\(length) days before", phrase: "before")
            out.all.name = habit.name
            out.stepsAgainst = nil
            out.side = "during"
            (out.leastBase, out.leastAll) = (minNightsBefore, minNightsKept)
            let had = out.base.nights.count, has = out.all.nights.count
            if had < minNightsBefore {
                out.missing = "An answer needs \(minNightsBefore) nights from the \(length) days before. There \(had == 1 ? "is" : "are") \(had)."
            } else if !isMostDays, asked >= minNightsKept {
                out.missing = "An answer needs most days, and it was \(line)."
            } else if has < minNightsKept {
                out.missing = "Needs at least \(minNightsKept) nights \(habit.name.phrase). There \(has == 1 ? "is" : "are") \(has)."
            }
            return out
        }

        /// Under a card without an answer.
        func needed(complete: Bool) -> String {
            if complete { return "It ended without an answer." }
            return "Today asks about it from the evening on. " + (habit.goesWithout
                ? "A day counts as kept once you say No, or tap any other tag or \(DayTagLog.nothingLabel)."
                : "A day counts as kept once you tap \(tag.label).")
        }
    }
}
