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
        // A room that isn't a finite number, or is negative, is no room.
        let leadingRoom = leadingRoom.isFinite ? max(leadingRoom, 0) : 0
        let trailingRoom = trailingRoom.isFinite ? max(trailingRoom, 0) : 0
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

/// Which labels a time axis draws so that none runs into the next (Codex, issue 182: at large text sizes the
/// wider y axis column left "00:00" 79 points wide with 71 points between six-hour lines). The lines all
/// stay; only their labels thin out: every label from the first, or every second, third, and so on. The
/// clock and night axes start each label at its line and run it to the right (`Placement.fromLine`); the
/// battery axis centres each date on its line (`Placement.centred`).
public enum AxisThinning {
    /// The smallest step (1 is every label) at which labels that far apart are at least `labelWidth` +
    /// `gap` points apart, for labels at `positions` (each a share of the plot's width, 0 to 1, in order) on
    /// a plot `plotWidth` points wide. Every label (1) while the plot's width isn't known yet (0 or less, or
    /// not a number), as before the first layout. Only the first (the count) when a label width, the gap or
    /// a position isn't a finite number, or the width or gap is negative.
    public static func step(positions: [Double], labelWidth: Double, gap: Double, plotWidth: Double) -> Int {
        let count = positions.count
        guard count > 1 else { return 1 }
        guard plotWidth.isFinite, plotWidth > 0 else { return 1 }
        guard labelWidth.isFinite, gap.isFinite, labelWidth >= 0, gap >= 0,
              positions.allSatisfy(\.isFinite) else { return count }
        let need = labelWidth + gap
        for step in 1..<count {
            let kept = stride(from: 0, to: count, by: step).map { positions[$0] }
            if zip(kept, kept.dropFirst()).allSatisfy({ ($1 - $0) * plotWidth >= need }) { return step }
        }
        return count
    }

    /// Every `step`-th of `items`, from the first. A step below 1 counts as 1.
    public static func kept<T>(_ items: [T], step: Int) -> [T] {
        stride(from: 0, to: items.count, by: max(step, 1)).map { items[$0] }
    }

    /// Where a label sits against its line: starting at the line and running right (the clock axes), or
    /// centred under it (the battery dates).
    public enum Placement: Sendable {
        case fromLine
        case centred
    }

    /// Whether a label `labelWidth` points wide at `position` (a share of the plot's width) stays inside a
    /// plot `plotWidth` points wide: from its line it needs its width before the right end; centred, half
    /// its width on each side. True while the plot's width isn't known yet (0 or less, or not a number), as
    /// `step` keeps every label then; false for a width or position that isn't a finite number.
    public static func fits(position: Double, labelWidth: Double, plotWidth: Double, placement: Placement) -> Bool {
        guard plotWidth.isFinite, plotWidth > 0 else { return true }
        guard position.isFinite, labelWidth.isFinite, labelWidth >= 0 else { return false }
        let x = position * plotWidth
        switch placement {
        case .fromLine: return x >= 0 && x + labelWidth <= plotWidth
        case .centred: return x - labelWidth / 2 >= 0 && x + labelWidth / 2 <= plotWidth
        }
    }

    /// The labels that fit inside the plot (`fits`), each still at its own position, then thinned
    /// (`step`) so that none runs into the next. A lone label at an edge is left out rather than cut off.
    public static func shown<T>(_ items: [T], positions: [Double], labelWidth: Double, gap: Double,
                                plotWidth: Double, placement: Placement) -> [T] {
        let inside = zip(items, positions).filter {
            fits(position: $0.1, labelWidth: labelWidth, plotWidth: plotWidth, placement: placement)
        }
        let step = Self.step(positions: inside.map(\.1), labelWidth: labelWidth, gap: gap, plotWidth: plotWidth)
        return kept(inside.map(\.0), step: step)
    }

    /// The share of the domain at which `date` falls, for `step(positions:...)`.
    public static func position(_ date: Date, in domain: ClosedRange<Date>) -> Double {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        return span > 0 ? date.timeIntervalSince(domain.lowerBound) / span : 0
    }
}
