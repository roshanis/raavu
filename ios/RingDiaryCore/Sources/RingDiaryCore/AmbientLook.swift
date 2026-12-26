import Foundation

/// The look of the top of Today: Plain (as before) or Ambient, a faint tint and horizon behind the scores
/// that follow the day. Ambient reads only where Readiness stands next to the person's own usual
/// (`UsualComparison.Standing`), never the score itself, and the clock for the evening. Colour is never the
/// only carrier of anything: every tint goes with words already on the page. Display only: no score, sync
/// or stored reading changes. Ring tab > Settings > Display > Look chooses; this iPhone only.
public enum AmbientLook {
    /// UserDefaults key holding a `Look` raw value. Missing or unknown means `defaultLook`.
    public static let key = "display.look"

    public enum Look: String, CaseIterable, Equatable, Sendable {
        case ambient, plain

        public var label: String { self == .ambient ? "Ambient" : "Plain" }
    }

    public static let defaultLook = Look.ambient

    public static func look(stored: String?) -> Look {
        stored.flatMap(Look.init(rawValue:)) ?? defaultLook
    }

    /// What the backdrop shows.
    public enum Mood: String, Equatable, Sendable {
        /// Readiness above the person's usual: a warm morning.
        case warm
        /// Below their usual: a calm blue, never an alarm colour.
        case calm
        /// At their usual, or no usual yet.
        case soft
        /// Today from 18:00: dusk, with the day's short recap.
        case evening
    }

    /// From this minute of the day, today's page is the evening page.
    public static let eveningMinute = 18 * 60

    /// The backdrop for a day, or nil for Plain (no backdrop at all).
    /// - Parameters:
    ///   - standing: where the day's Readiness stands next to the usual; nil when there is none yet.
    ///   - minuteOfDay: the clock now, for today's page only; nil for any other day.
    public static func mood(look: Look, standing: UsualComparison.Standing?, minuteOfDay: Int?) -> Mood? {
        guard look == .ambient else { return nil }
        if let minuteOfDay, minuteOfDay >= eveningMinute { return .evening }
        switch standing {
        case .above: return .warm
        case .below: return .calm
        case .atUsual, nil: return .soft
        }
    }

    /// Whether the day's score is the person's highest of its window: strictly above every scored day of
    /// the 28 before it, with at least `UsualComparison.minimumDays` of them. A tie is not a best. With `basis`, at
    /// least half of those days, and no fewer than `minimumDays`, must have been scored alike, to the point. And with one
    /// way of scoring for all days that counted the same parts it must be the highest too, whatever a change of the
    /// person's own hours or swing made of them.
    public static func isPersonalBest(day: String, score: Int?, basis: ScoreBasis? = nil, points: [TrendScorePoint]) -> Bool {
        guard let score, let earlier = UsualComparison.scoredDays(before: day, points: points) else { return false }
        let alike = UsualComparison.like(basis, earlier, within: 0).count
        guard alike >= UsualComparison.minimumDays, 2 * alike >= earlier.count, let top = earlier.compactMap(\.score).max() else { return false }
        guard score > top else { return false }
        // Don't announce a high beside "about your usual". A definite one-point high still counts.
        guard UsualComparison.compute(score: score, basis: basis, earlier: earlier)?.couldBeTheYardstick == false else { return false }
        guard let basis else { return true }
        let sameParts = earlier.filter { $0.basis?.parts == basis.parts }
        return UsualComparison.holdsWithOneWay(score: score, basis, sameParts, above: true) { score, days in
            days.allSatisfy { score > $0 }
        }
    }

    /// Under the usual line on such a day. Shown in both looks: it is words, not colour.
    public static let bestLine = "Your highest Readiness in 4 weeks"

    /// The evening page's one line: "Today so far: 6,240 steps. This morning's Readiness was 84, 5 above
    /// your usual." Each half is left out when its number is missing; nil when both are.
    public static func eveningRecap(steps: Int?, readiness: Int?, usual: UsualComparison?) -> String? {
        var parts: [String] = []
        if let steps, let text = Wording.steps(steps) {
            parts.append("Today so far: \(text) \(steps == 1 ? "step" : "steps").")
        }
        if let readiness {
            let against = usual.map { ", \($0.phrase(usual: "your usual"))" } ?? ""
            parts.append("This morning's Readiness was \(readiness)\(against).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The picker and its footnote in Ring tab > Settings.
    public static let pickerTitle = "Look"
    public static let pickerNote = "Ambient adds a faint tint and horizon behind the scores on Today. Plain leaves them out."
}
