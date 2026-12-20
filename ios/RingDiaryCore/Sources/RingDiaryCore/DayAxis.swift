import Foundation

/// Which dates the trend charts' x axis labels, and where: as many as fit, at most 4 (every day up to
/// 6 days), always the last day (today), evenly spaced. One category per day, each label centred on its
/// day, except that a label at either end moves inwards just enough to stay inside the card.
///
/// The count used to depend only on the number of days. Codex measured that at large text sizes, or
/// with longer dates in another language ("1 de set."), even 4 dates overlapped on a 375-point screen.
/// The app now measures each date at the current text size and asks this for the dates that fit.
public enum DayAxis {
    /// The space between two labels, in points.
    public static let gap: Double = 6

    /// A label to draw and how far to move it from its day's centre, in points (negative is left).
    public struct Placed: Equatable, Sendable {
        public let label: String
        public let shift: Double
        public init(label: String, shift: Double) {
            self.label = label
            self.shift = shift
        }
    }

    /// The most labels a chart of `dayCount` days asks for: every day up to 6 days, 4 from 7 days.
    public static func maxCount(_ dayCount: Int) -> Int { dayCount <= 6 ? dayCount : 4 }

    /// The labels to draw for `labels` (one per day, in order, all different) on a plot `plotWidth`
    /// points wide. `width` gives a label's width in points at the current text size. A label may stick
    /// out past the plot by `leadingRoom` on the left (the card's padding) and `trailingRoom` on the right
    /// (the y axis column); one that would go further moves inwards. From `maxCount` down, the first
    /// evenly spaced pick whose labels are `gap` apart; when not even the first and last fit, the last
    /// alone. With no width known yet (`plotWidth` 0 or less, before the first layout) the pick by count
    /// alone, unmoved.
    public static func labels(_ labels: [String], plotWidth: Double, leadingRoom: Double,
                              trailingRoom: Double, width: (String) -> Double) -> [Placed] {
        let most = maxCount(labels.count)
        guard plotWidth > 0, !labels.isEmpty else {
            return DashboardWording.axisLabels(labels, count: most).map { Placed(label: $0, shift: 0) }
        }
        var index: [String: Int] = [:]
        for (i, l) in labels.enumerated() where index[l] == nil { index[l] = i }
        let band = plotWidth / Double(labels.count)
        func place(_ l: String) -> Placed {
            let centre = (Double(index[l] ?? 0) + 0.5) * band
            let half = width(l) / 2
            let lo = -leadingRoom + half, hi = plotWidth + trailingRoom - half
            let at = lo > hi ? hi : min(max(centre, lo), hi)
            return Placed(label: l, shift: at - centre)
        }
        func spot(_ p: Placed) -> Double { (Double(index[p.label] ?? 0) + 0.5) * band + p.shift }
        var count = most
        while count >= 2 {
            let picked = DashboardWording.axisLabels(labels, count: count).map(place)
            let apart = zip(picked, picked.dropFirst()).allSatisfy { a, b in
                spot(b) - spot(a) >= (width(a.label) + width(b.label)) / 2 + gap
            }
            if apart { return picked }
            count -= 1
        }
        return DashboardWording.axisLabels(labels, count: 1).map(place)
    }
}
