//
// Whether a difference between two sets of nights is still there when weekday nights are compared with
// weekday nights and weekend nights with weekend nights. A habit that happens mostly on weekends would
// otherwise get the credit for the weekend's longer sleep. Used by Daily tags (and so by Ask Raavu) and by
// Personal experiments, so that they agree. A night belongs to the morning it ended on, as in Weekdays vs weekends.
//

import Foundation

/// What comparing like with like leaves of a difference that is otherwise large enough to be named.
public enum DayTypeCheck: Equatable, Sendable {
    /// Still clearly there, in the same direction and at least half as large.
    case holds
    /// Smaller, or not clear any more.
    case unclear
    /// It goes the other way.
    case reversed
    /// One side has only weekday nights and the other only weekend nights: there is nothing alike to compare.
    case noOverlap

    struct Reading: Equatable {
        var value: Double
        var weekend: Bool
    }

    /// `difference` is the one shown (tagged minus other). `floor` and `noiseFactor` are those of the comparison
    /// it comes from. Each day type counts by the nights it has on both sides, n1 x n2 / (n1 + n2), and the
    /// allowance for chance uses the other nights' spread within their own day type.
    static func of(difference: Int, tagged: [Reading], other: [Reading], floor: Int, noiseFactor: Double) -> DayTypeCheck {
        var sum = 0.0, weight = 0.0, squares = 0.0, free = 0
        for weekend in [false, true] {
            let a = tagged.filter { $0.weekend == weekend }.map(\.value)
            let b = other.filter { $0.weekend == weekend }.map(\.value)
            guard !b.isEmpty else { continue }
            let mean = WeekReview.mean(b)
            squares += b.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            free += b.count - 1
            guard !a.isEmpty else { continue }
            let w = Double(a.count * b.count) / Double(a.count + b.count)
            sum += w * (WeekReview.mean(a) - mean)
            weight += w
        }
        guard weight > 0 else { return .noOverlap }
        guard free > 0 else { return .unclear }
        let matched = (sum / weight).rounded()   // whole minutes or bpm, as the averages shown
        if abs(matched) >= Double(floor), (matched > 0) != (difference > 0) { return .reversed }
        let limit = max(Double(floor), noiseFactor * (squares / Double(free) / weight).squareRoot())
        let same = (matched > 0) == (difference > 0) && 2 * abs(matched) >= Double(abs(difference))
        return same && abs(matched) >= limit ? .holds : .unclear
    }

    /// The sentence after the two averages, nil when the difference holds.
    var note: String? {
        let alike = "With weekdays compared to weekdays and weekends to weekends, "
        switch self {
        case .holds: return nil
        case .unclear: return alike + "no clear difference is left."
        case .reversed: return alike + "the difference goes the other way, so this doesn't point either way yet."
        case .noOverlap:
            return "One side has only weekday nights and the other only weekend nights, so they can't be compared fairly yet."
        }
    }
}
