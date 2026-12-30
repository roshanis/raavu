import Foundation

/// "Check in before the score": an optional way to open Today in the morning. With the switch on, today's
/// page asks "How did you feel this morning?" first and keeps the day's numbers covered until the person
/// answers or taps Skip, so the answer is their own and not coloured by the score. Off unless turned on
/// (Ring tab > Settings > Display). Display only: no score, sync or stored reading changes, and nothing is ever
/// locked away: Skip always shows the page, and so does a check-in file that cannot be read.
public enum CheckInFirst {
    /// The switch (UserDefaults, this iPhone only). Off when never set.
    public static let enabledKey = "display.checkin-first"
    /// The day (YYYY-MM-DD) whose check-in was skipped; any other day asks again.
    public static let skippedDayKey = "display.checkin-skipped-day"
    /// The last day (YYYY-MM-DD) that a page which can show its scores was open; nothing before 0.7.1 (`order`).
    public static let openDayKey = "checkin.scores-open-day"

    /// What is known about today's answer.
    public enum Answer: Equatable, Sendable {
        /// The check-ins have not been read yet (the first moment after Today opens).
        case unknown
        /// They could not be read: never hold the page back for that.
        case unreadable
        case notYet
        case answered
    }

    /// Whether today's page waits for the check-in.
    /// - Parameters:
    ///   - sample: sample (demo) mode, which never waits.
    ///   - skippedDay: the stored skipped day, "" when none.
    public static func waits(enabled: Bool, isToday: Bool, sample: Bool, answer: Answer, skippedDay: String,
                             day: String) -> Bool {
        guard enabled, isToday, !sample, skippedDay != day else { return false }
        switch answer {
        case .unknown, .notYet: return true
        case .unreadable, .answered: return false
        }
    }

    /// The answer to use for `day`: what the check-in card last reported counts only for the day it was
    /// reported for. Any other day (midnight with the app open, the next morning) starts as unknown, so a
    /// new day's numbers are covered from its first frame.
    public static func answer(for day: String, reportedDay: String?, reported: Answer) -> Answer {
        reportedDay == day ? reported : .unknown
    }

    /// Whether a report should count as a skip for the day: an answer that was given and then cleared
    /// ("Change", then the chosen face again). The numbers were already seen, so they stay shown.
    public static func clearedAfterAnswer(was: Answer, now: Answer) -> Bool {
        was == .answered && now == .notYet
    }

    /// Whether an answer for `day` comes before or after Raavu showed that morning's score. Nil when that can't be told.
    /// - Parameters:
    ///   - covered: the numbers are covered while the person answers.
    ///   - scoreShown: the page that asks also shows the day's Readiness.
    ///   - openDay: what `openDayKey` holds, "" when nothing was noted yet.
    ///   - widget: a Raavu widget on this iPhone may show the score, or iOS didn't say.
    public static func order(day: String, covered: Bool, scoreShown: Bool, openDay: String, widget: Bool) -> CheckInOrder? {
        guard covered else { return scoreShown ? .after : nil }
        // Later than `day` when the clock went back, as after a flight west.
        return openDay.isEmpty || openDay >= day || widget ? nil : .before
    }

    /// The day whose scores Today has open: nil while they are covered or nothing is read yet. Another day's page, Ask
    /// Raavu and Settings (its report and its file of all days) count as today's, since they can show them.
    /// - Parameters:
    ///   - today: the newest day of the day list, nil until it is read. `summary`: the short page is there before it.
    ///   - asking: Ask Raavu or Settings is open over the page.
    ///   - waits: whether today's page is covered.
    public static func openDay(source: TodaySource, clockDay: String?, today: String?, selected: String?, asking: Bool,
                               summary: Bool, waits: (String) -> Bool) -> String? {
        switch source {
        case .none: return nil
        case .ring:
            guard let day = today ?? (summary ? clockDay : nil) else { return nil }
            return (selected ?? day) == day && !asking && waits(day) ? nil : day
        }
    }

    /// What `openDayKey` holds once a page with scores was open on `day`: the later of the two, as after a flight west a
    /// day can come again (at most two). Not one further ahead, which a wrongly set clock left there.
    public static func noted(_ day: String, was: String) -> String {
        guard let now = IsoDay.days(day), let then = IsoDay.days(was), now...now + 2 ~= then else { return day }
        return was
    }

    /// The check-in card's question, whether or not it comes before the score.
    public static let prompt = "How did you feel this morning?"
    public static let waitingLine = "Today's numbers are ready. Answer first, or skip to see them now."
    public static let skip = "Skip for today"
    /// VoiceOver, in place of the covered cards.
    public static let spokenCovered = "Today's numbers are covered until you check in or skip."
    /// The switch and its footnote in Ring tab > Settings.
    public static let switchTitle = "Check in before the score"
    public static let switchNote = "Today asks how you feel before it shows the morning's numbers, and you can always skip."
}
