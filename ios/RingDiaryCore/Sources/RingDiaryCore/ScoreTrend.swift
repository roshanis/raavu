import Foundation

/// One score row on Trends: what is drawn, the ends of its axis, and its words. Today's Activity while the
/// day is in progress is kept apart from the finished days: it is never joined to them by a line (a
/// morning's 1 beside yesterday's 80 read as a crash) and is never spoken as the lowest score. It sets how far
/// down the row goes only when no day is finished yet, on the first morning.
public struct ScoreTrend: Equatable, Sendable {
    /// One score per day, oldest first, nil where a day has none. Today's score in progress is nil here.
    public let finished: [Int?]
    /// Today's score in progress, or nil once the day is finished or while it has no score.
    public let today: Int?

    private let labels: [String]

    /// `scores` and `labels` are the row's days in order; `inProgress` says the last one is not finished.
    public init(scores: [Int?], labels: [String], inProgress: Bool) {
        self.labels = labels
        if inProgress, let last = scores.last {
            finished = Array(scores.dropLast()) + [nil]
            today = last
        } else {
            finished = scores
            today = nil
        }
    }

    /// The row's lower end: a round 10 under its lowest finished score, at most 50 and never below 0.
    /// Today's score in progress decides it only when there is no finished one, so its dot can be drawn.
    public var floor: Double {
        guard let lowest = finished.compactMap({ $0 }).min() ?? today else { return 40 }
        return max(0, min(50, ((Double(lowest) - 10) / 10).rounded(.down) * 10))
    }

    /// Just above 100, so a line at 100 does not merge with the top gridline.
    public var domain: ClosedRange<Double> { floor...104 }

    /// Both ends are labelled. With only the lower one, the "30" and "20" of two neighbouring rows read as
    /// one scale, under a score of 79.
    public var ticks: [Double] { [floor, 100] }

    /// Where today's hollow dot goes. Nil when the score is under the row: the title alone says it then.
    public var todayDot: Double? {
        guard let today, domain.contains(Double(today)) else { return nil }
        return Double(today)
    }

    /// The value beside the row's name: the chosen day's, or the latest one's. "82", "12 Nov · 82" when the
    /// latest is not the last day shown, "7 so far" and "14 Nov · 7 so far" for today in progress.
    public func title(chosen: String?) -> String? {
        if let chosen {
            guard let k = labels.firstIndex(of: chosen) else { return chosen + " · no score" }
            if k == labels.count - 1, let today { return chosen + " · \(today) so far" }
            return chosen + " · " + ((k < finished.count ? finished[k] : nil).map(String.init) ?? "no score")
        }
        if let today { return "\(today) so far" }
        guard let k = finished.lastIndex(where: { $0 != nil }), let score = finished[k] else { return nil }
        return k == finished.count - 1 || k >= labels.count ? String(score) : labels[k] + " · \(score)"
    }

    /// VoiceOver's value for the row's chart.
    public var spoken: String {
        DashboardWording.trendSummary(finished: finished.compactMap { $0.map(Double.init) },
                                      today: today.map(Double.init), unit: "")
    }
}

/// The steps chart on Trends: which bar is today's unfinished one, the value beside its name, and its words.
/// Built from the days as they are, so a day without a reading, a day with 0 steps and today are never mixed up.
public struct StepsTrendDays: Equatable, Sendable {
    /// Steps per finished day, oldest first, nil where a day has no reading. Today's steps so far are nil here.
    public let finished: [Int?]
    /// Today's steps so far, or nil once the day is finished or while it has no reading.
    public let today: Int?

    private let labels: [String]

    /// `steps` and `labels` are the chart's days in order; `inProgress` says the last one is not finished.
    public init(steps: [Int?], labels: [String], inProgress: Bool) {
        self.labels = labels
        if inProgress, let last = steps.last {
            finished = Array(steps.dropLast()) + [nil]
            today = last
        } else {
            finished = steps
            today = nil
        }
    }

    /// Whether the bar of day `k` is faded: today's, while it is still filling up.
    public func isFaded(_ k: Int) -> Bool { today != nil && k == labels.count - 1 }

    /// The value beside "Steps": the chosen day's, or the latest one's. "latest 9,000", "120 so far",
    /// "12 Nov · 9,000", "14 Nov · 120 so far", "12 Nov · no data". Nil without any reading.
    public func title(chosen: String?) -> String? {
        if let chosen {
            let k = labels.firstIndex(of: chosen)
            if let k, isFaded(k), let today { return chosen + " · " + count(today) + " so far" }
            return chosen + " · " + (k.flatMap { $0 < finished.count ? finished[$0] : nil }.map(count) ?? "no data")
        }
        if let today { return count(today) + " so far" }
        guard let k = finished.lastIndex(where: { $0 != nil }), let steps = finished[k] else { return nil }
        return k == labels.count - 1 ? "latest " + count(steps) : labels[k] + " · " + count(steps)
    }

    /// VoiceOver's value for the chart.
    public var spoken: String {
        DashboardWording.trendSummary(finished: finished.compactMap { $0.map(Double.init) },
                                      today: today.map(Double.init), unit: "steps")
    }

    private func count(_ steps: Int) -> String { Wording.steps(steps) ?? "0" }
}

extension DashboardWording {
    /// `rangeSummary` of the finished days, then today's value in progress on its own: "Lowest 61, highest
    /// 84, latest 80. Today 7 so far." Only the second part when no day is finished.
    public static func trendSummary(finished: [Double], today: Double?, unit: String) -> String {
        guard let today else { return rangeSummary(finished, unit: unit) }
        let soFar = "Today \(number(today, decimals: 0))\(unitWord(unit, for: today)) so far."
        return finished.isEmpty ? soFar : rangeSummary(finished, unit: unit) + ". " + soFar
    }
}
