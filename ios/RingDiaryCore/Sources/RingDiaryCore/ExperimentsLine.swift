// ExperimentsLine: the one line that opens "Experiments and habits", on Today and on Trends (docs/SCORES.md "Personal
// experiments"). It says what runs and that planned days are over, never a result.

public struct ExperimentsLine: Equatable, Sendable {
    public static let title = "Experiments and habits"
    /// The day the page was last opened, in the app's settings storage.
    public static let openedKey = "experiments.opened-day"

    /// "Late meal · day 6 of 28", "2 running", "Late meal · 28 days done", or an invitation.
    public let text: String
    /// Without the name, for where that doesn't fit on the line.
    public let short: String
    /// The planned days of one are over since the page was last opened.
    public let isNew: Bool

    public init(_ log: ExperimentLog, today: String, opened: String) {
        let running = log.experiments.filter { $0.isRunning(today: today) }
        if let done = log.experiments.last(where: { $0.plannedDaysAreNews(today: today, opened: opened) }) {
            (short, isNew) = ("\(done.targetDays) days done", true)
            text = "\(done.name) · \(short)"
        } else {
            isNew = false
            if running.count > 1 {
                (text, short) = ("\(running.count) running", "\(running.count) running")
            } else if let one = running.first, let first = one.span?.lowerBound, let now = IsoDay.days(today) {
                let day = one.dayText(now - first + 1)
                (text, short) = ("\(one.name) · day \(day)", "Day \(day)")
            } else {
                let invitation = log.experiments.isEmpty ? "Try one" : "Try another"
                (text, short) = (invitation, invitation)
            }
        }
    }
}

extension PersonalExperiment {
    /// "Late meal", "No alcohol"
    fileprivate var name: String {
        guard let tag = habit.tag else { return title }
        return mode == .habit && tag.daily?.goesWithout == true ? tag.daily?.title ?? tag.label : tag.label
    }

    /// From the morning after its planned days until the page is opened. Not for one the person finished, on that page, nor for
    /// one that Past experiments holds.
    fileprivate func plannedDaysAreNews(today: String, opened: String) -> Bool {
        guard habit.tag != nil, endedDay == nil, !isPast(today: today), let first = span?.lowerBound,
              let done = IsoDay.iso(first + targetDays) else { return false }
        return today >= done && opened < done
    }
}
