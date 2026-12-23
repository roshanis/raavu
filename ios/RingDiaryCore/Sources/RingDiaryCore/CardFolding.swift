import Foundation

/// Folded cards on Today: under the scores, each card is one line (its name and, where it has one, its
/// headline number) until it is tapped, and a tap on "Show less" folds it again. Nothing is removed; every
/// card is still there and opens in place. Which cards are open is remembered on this iPhone as a short
/// list of card names (no readings). Display only.
public enum CardFolding {
    /// On unless turned off: Ring tab > Settings > Display > "Fold cards on Today".
    public static let enabledKey = "display.fold-cards"
    /// The open cards, as their keys joined by commas ("Readiness,night").
    public static let openKey = "display.open-cards"

    /// The cards that fold, by the key Today scrolls to, in the page's order, with the folded line's name.
    public static let cards: [(key: String, title: String)] = [
        ("Readiness", "Readiness details"), ("Sleep", "Sleep details"), ("Activity", "Activity details"),
        ("night", "Last night"), ("vitals", "Readings"), ("activity", "Steps and movement"),
        ("day", "Through the day"), ("timeline", "Daily timeline"), ("tags", "Daily tags"),
    ]

    public static func title(_ key: String) -> String {
        cards.first { $0.key == key }?.title ?? key
    }

    /// The open cards in a stored value. Unknown names are dropped.
    public static func open(in stored: String) -> Set<String> {
        let known = Set(cards.map(\.key))
        return Set(stored.split(separator: ",").map(String.init)).intersection(known)
    }

    public static func isOpen(_ key: String, stored: String) -> Bool {
        open(in: stored).contains(key)
    }

    /// The stored value after a card is opened or folded: the open cards in the page's order.
    public static func toggled(_ key: String, stored: String) -> String {
        var now = open(in: stored)
        if now.contains(key) { now.remove(key) } else if cards.contains(where: { $0.key == key }) { now.insert(key) }
        return cards.map(\.key).filter(now.contains).joined(separator: ",")
    }

    /// A score card's folded value: "98 · Good", "No score", or the label alone ("In progress").
    public static func scoreSummary(score: Int?, label: String, inProgress: Bool = false) -> String {
        // A day still in progress shows no score on the folded line, as at the top of Today: the number is
        // low only because the day has just begun. The steps are on the "Steps and movement" line.
        guard let score, !inProgress else { return label.isEmpty ? "No score" : label }
        return label.isEmpty ? "\(score)" : "\(score) · \(label)"
    }

    /// The steps card's folded value: "5,340 steps", or nil without a count.
    public static func stepsSummary(_ steps: Int?) -> String? {
        guard let steps, let text = Wording.steps(steps) else { return nil }
        return steps == 1 ? "1 step" : "\(text) steps"
    }

    /// VoiceOver for the folded line: "Last night, folded" or "Readiness details, 98 · Good, folded".
    public static func spoken(key: String, summary: String?) -> String {
        [title(key), summary, "folded"].compactMap { $0 }.joined(separator: ", ")
    }

    public static let showLess = "Show less"
    public static let openHint = "Opens the card."
}
