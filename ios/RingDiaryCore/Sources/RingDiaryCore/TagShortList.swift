// TagShortList: the tags the Daily tags card shows before "More" (docs/SCORES.md "Daily tags"). It is worked out from
// day-tags.json each time and kept nowhere. It changes only what is on the screen: a tag behind "More" is compared as
// before, and "Nothing to tag" still speaks for all of them.

public enum TagShortList {
    /// How many tags stand before "More", besides those in `always` and the day's own.
    public static let count = 6
    /// How far back it counts, so that a tag someone starts to use comes up although others were used for years before.
    static let windowDays = 90
    /// The short list of someone who hasn't tapped any yet. After that these fill the places that are left.
    static let start: [TagKind] = [.lateMeal, .lateCaffeine, .alcohol, .workout, .travel, .highStress]

    /// The tags to show for `day`, in the card's own order: the `count` tapped on the most other days since `windowDays`
    /// days before it, each one that is on for `day`, and `always` (the tags of a running experiment, and those tapped while the card is on the screen). The
    /// day itself doesn't count, so a tap never moves the other tags.
    public static func tags(_ log: DayTagLog, on day: String, always: Set<TagKind> = []) -> [TagKind] {
        var days: [TagKind: Int] = [:]
        let first = IsoDay.days(day).map { $0 - windowDays } ?? .min
        for other in log.days.keys where other != day && (IsoDay.days(other) ?? .min) >= first {
            for tag in log.tags(on: other) { days[tag, default: 0] += 1 }
        }
        // Equally often: those of `start` first, then the card's order.
        let order = start + TagKind.allCases.filter { !start.contains($0) }
        let most = order.enumerated()
            .sorted { (days[$0.element] ?? 0, $1.offset) > (days[$1.element] ?? 0, $0.offset) }
            .prefix(count).map(\.element)
        let shown = always.union(most).union(log.tags(on: day))
        return TagKind.allCases.filter(shown.contains)
    }
}
