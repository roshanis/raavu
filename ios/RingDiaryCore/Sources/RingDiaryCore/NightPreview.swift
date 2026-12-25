// NightPreview: what the person's own Readiness was after nights that began around a time they pick (issue 85). It looks
// back only: no forecast, no advice, no score, nothing stored and nothing sent. Rules in docs/SCORES.md "Before you go
// to bed".

/// One past night, for `NightPreview`.
public struct PreviewNight: Equatable, Sendable {
    /// The day it ended on, which is also the day of the score.
    public let iso: String
    /// The date and the time it began at: mostly the evening before `iso`, or `iso` itself after midnight.
    public let bedDay: String
    public let bedMinute: Int
    public let readiness: Int
    /// What the score rests on. Only nights whose score counted the same parts are put together.
    public let basis: ScoreBasis

    public init(iso: String, bedDay: String, bedMinute: Int, readiness: Int, basis: ScoreBasis) {
        self.iso = iso
        self.bedDay = bedDay
        self.bedMinute = bedMinute
        self.readiness = readiness
        self.basis = basis
    }
}

public struct NightPreview: Equatable, Sendable {
    /// Days of history it reads.
    public static let historyDays = 180
    /// Nights with a Readiness score, before anything is shown.
    public static let minimumHistory = 30
    /// Nights whose score counted the same parts, before they are looked at together.
    public static let minimumAlike = 14
    /// Nights around the picked time.
    public static let minimumNights = 7
    /// A night is similar when it began at most this many minutes earlier or later.
    public static let window = 30
    /// The most mornings the range is checked on.
    public static let checkedMornings = 30

    /// Most scores were in here: the lowest and the highest tenth are left out.
    public let range: ClosedRange<Int>
    /// The similar nights, newest first.
    public let nights: [PreviewNight]
    /// Whether they are all of the same kind of day as tonight (before a weekday, or before a Saturday or Sunday).
    public let sameKindOfDay: Bool
    /// "Weekday" or "weekend" of the morning after tonight.
    public let weekend: Bool

    /// The nights that can be put together, newest first: those whose score counted the same parts. Of several such
    /// groups, the one with the newest night among those of `minimumAlike` or more, so one night without HRV, or the
    /// first weeks after the scores began to use the normal range, doesn't empty the page.
    public static func comparable(_ nights: [PreviewNight]) -> [PreviewNight] {
        let sorted = nights.sorted { $0.iso > $1.iso }
        let groups = Dictionary(grouping: sorted, by: \.basis.parts)
        return sorted.lazy.compactMap { groups[$0.basis.parts] }.first { $0.count >= minimumAlike } ?? []
    }

    /// What followed nights that began around `bedMinute`, for the night that ends on `wakeDay`. Nil with too few of them.
    /// `nights` is `comparable`; only nights before `wakeDay` count.
    public static func compute(bedMinute: Int, wakeDay: String, nights: [PreviewNight]) -> NightPreview? {
        let near = nights.filter { $0.iso < wakeDay && apart($0.bedMinute, bedMinute) <= window }
        let weekend = StepPaceComparison.isWeekend(wakeDay)
        let alike = near.filter { StepPaceComparison.isWeekend($0.iso) == weekend }
        let used = alike.count >= minimumNights ? alike : near
        guard used.count >= minimumNights else { return nil }
        let scores = used.map(\.readiness).sorted()
        let cut = scores.count / 10
        return NightPreview(range: scores[cut]...scores[scores.count - 1 - cut], nights: used,
                            sameKindOfDay: used.count == alike.count, weekend: weekend)
    }

    /// How often it would have been right: for each of the newest of these mornings, the range from the nights before it alone, and
    /// whether that morning's score was in it. Nil when it could be checked on fewer than `minimumNights`.
    public static func record(nights: [PreviewNight]) -> (inRange: Int, of: Int)? {
        var hits = 0, checked = 0
        for night in nights.prefix(checkedMornings) {
            guard let p = compute(bedMinute: night.bedMinute, wakeDay: night.iso, nights: nights) else { continue }
            checked += 1
            if p.range.contains(night.readiness) { hits += 1 }
        }
        return checked >= minimumNights ? (hits, checked) : nil
    }

    /// The day the night after `evening` ends on.
    public static func wakeDay(after evening: String) -> String? { IsoDay.days(evening).flatMap { IsoDay.iso($0 + 1) } }

    /// The bedtime one tap on plus or minus away: the next quarter of an hour, round midnight too.
    public static func bedtime(from minute: Int, later: Bool) -> Int {
        let next = later ? minute / 15 * 15 + 15 : (minute + 14) / 15 * 15 - 15
        return (next + 1440) % 1440
    }

    /// Minutes between two times of day, the short way round midnight.
    static func apart(_ a: Int, _ b: Int) -> Int {
        let d = abs(a - b) % 1440
        return min(d, 1440 - d)
    }
}

public enum NightPreviewWording {
    public static let title = "Before you go to bed"
    public static let open = "What followed your earlier and later nights"
    public static let bedtime = "Going to bed at"
    public static let notNow = "Your nights can't be read right now. If a sync is running, try again when it has ended."
    public static let footer = "This looks back at your own nights, and only at those whose score counted the same readings. "
        + "It isn't a forecast: how you sleep, train and feel changes the score too."

    /// "After 14 weekday nights that began within 30 minutes of 23:00, your Readiness was mostly 78 to 88."
    public static func line(_ p: NightPreview, bedtime: String) -> String {
        let kind = p.sameKindOfDay ? (p.weekend ? "weekend " : "weekday ") : ""
        let scores = p.range.lowerBound == p.range.upperBound ? "\(p.range.lowerBound)" : "\(p.range.lowerBound) to \(p.range.upperBound)"
        return "After \(p.nights.count) \(kind)nights that began within \(NightPreview.window) minutes of \(bedtime), "
            + "your Readiness was mostly \(scores)."
    }

    public static func tooFew(bedtime: String) -> String {
        "Fewer than \(NightPreview.minimumNights) of the nights that can be compared began within "
            + "\(NightPreview.window) minutes of \(bedtime), so there is nothing to show for that time."
    }

    /// Before there is enough history at all.
    public static func learning(_ count: Int) -> String {
        "This needs \(NightPreview.minimumHistory) nights with a Readiness score. You have \(count) in the last \(NightPreview.historyDays) days."
    }

    public static func record(_ r: (inRange: Int, of: Int)) -> String {
        "Checked on \(r.of) earlier mornings, using only the nights before each: \(r.inRange) scores were in the range."
    }

    public static func nightsTitle(_ count: Int) -> String { "The \(count) nights" }
}
