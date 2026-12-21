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

    /// How far a date may stick out past the plot on the left, in points: into the card's 20-point
    /// padding, less 4 so it never touches the card's edge.
    public static let leadingRoom: Double = 16

    /// How far a date may stick out past the plot on the right: not at all. To the right of the plot is
    /// the y axis column, and a large date there touched its bottom number ("0" against "Dec 20").
    public static let trailingRoom: Double = 0

    /// A label to draw, how far to move it from its day's centre, in points (negative is left), and the
    /// width it may take. That is its measured width unless the label alone is wider than the plot and the
    /// room at both ends; then the room, and the app shrinks the text to fit it.
    public struct Placed: Equatable, Sendable {
        public let label: String
        public let shift: Double
        public let width: Double
        public init(label: String, shift: Double, width: Double) {
            self.label = label
            self.shift = shift
            self.width = width
        }
    }

    /// The most labels a chart of `dayCount` days asks for: every day up to 6 days, 4 from 7 days.
    public static func maxCount(_ dayCount: Int) -> Int { dayCount <= 6 ? dayCount : 4 }

    /// The labels to draw for `labels` (one per day, in order, all different) on a plot `plotWidth`
    /// points wide. `width` gives a label's width in points at the current text size. A label may stick
    /// out past the plot by `leadingRoom` on the left and `trailingRoom` on the right (the app uses the
    /// defaults); one that would go further moves inwards. From `maxCount` down, the first evenly spaced pick whose labels are `gap` apart; when not even the first and last fit, the last
    /// alone. With no width known yet (`plotWidth` 0 or less, before the first layout) the pick by count
    /// alone, unmoved.
    public static func labels(_ labels: [String], plotWidth: Double, leadingRoom: Double = DayAxis.leadingRoom,
                              trailingRoom: Double = DayAxis.trailingRoom,
                              width: (String) -> Double) -> [Placed] {
        let most = maxCount(labels.count)
        // A room that isn't a finite number is no room.
        let leadingRoom = leadingRoom.isFinite ? leadingRoom : 0
        let trailingRoom = trailingRoom.isFinite ? trailingRoom : 0
        // A width that isn't a finite number (a layout pass that hasn't settled) is treated as unknown.
        func measured(_ l: String) -> Double {
            let w = width(l)
            return w.isFinite ? max(w, 0) : 0
        }
        guard plotWidth.isFinite, plotWidth > 0, !labels.isEmpty else {
            return DashboardWording.axisLabels(labels, count: most).map { Placed(label: $0, shift: 0, width: measured($0)) }
        }
        var index: [String: Int] = [:]
        for (i, l) in labels.enumerated() where index[l] == nil { index[l] = i }
        let band = plotWidth / Double(labels.count)
        let room = plotWidth + leadingRoom + trailingRoom
        func place(_ l: String) -> Placed {
            let centre = (Double(index[l] ?? 0) + 0.5) * band
            // A label whose width isn't known takes the whole room, so it is never drawn over another.
            let raw = width(l)
            let w = raw.isFinite ? min(max(raw, 0), room) : room
            let lo = -leadingRoom + w / 2, hi = plotWidth + trailingRoom - w / 2
            let at = min(max(centre, lo), hi)
            return Placed(label: l, shift: at - centre, width: w)
        }
        func spot(_ p: Placed) -> Double { (Double(index[p.label] ?? 0) + 0.5) * band + p.shift }
        var count = most
        while count >= 2 {
            let picked = DashboardWording.axisLabels(labels, count: count).map(place)
            let apart = zip(picked, picked.dropFirst()).allSatisfy { a, b in
                spot(b) - spot(a) >= (a.width + b.width) / 2 + gap
            }
            if apart { return picked }
            count -= 1
        }
        return DashboardWording.axisLabels(labels, count: 1).map(place)
    }
}

/// The y axis label column on the right of every chart. One width for every chart, so stacked plots
/// (the hypnogram over the overnight heart rate, the three Through-the-day charts) line up.
public enum AxisColumn {
    /// The column at the default text size, in points.
    public static let base = 40.0

    /// Labels as wide as the widest the charts usually show, in the app's chart number format
    /// (`DashboardWording.number`, which always writes "36.5"): a skin temperature, a percentage and a step
    /// count. Rarer, longer labels ("12,000", "7 h 30 m" with no-break spaces) shrink to fit.
    public static var samples: [String] {
        [DashboardWording.number(36.5, decimals: 1), DashboardWording.number(98.6, decimals: 1),
         DashboardWording.number(100, decimals: 0) + "%", "15k"]
    }

    /// The column's width: `base`, or wider when a sample label measured at the current text size (and
    /// weight) doesn't fit, plus 2 points so its last digit isn't clipped. Widths that aren't finite count
    /// as unknown.
    public static func width(samples: [String], measure: (String) -> Double) -> Double {
        let widest = samples.map(measure).filter(\.isFinite).max() ?? 0
        return max(base, widest + 2)
    }
}
