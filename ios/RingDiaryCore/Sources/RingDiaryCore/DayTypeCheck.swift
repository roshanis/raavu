//
// Whether a difference between two sets of nights is still there when weekday nights are compared with
// weekday nights and weekend nights with weekend nights. A habit that happens mostly on weekends would
// otherwise get the credit for the weekend's longer sleep. Used by Daily tags (and so by Ask Raavu) and by
// Personal experiments, so that they agree. A night belongs to the morning it ended on, as in Weekdays vs weekends.
//

import Foundation

/// What comparing like with like leaves of a difference.
public struct DayTypeCheck: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        /// Still clearly there, in the same direction and at least half as large.
        case holds
        /// Smaller, or not clear any more.
        case unclear
        /// It clearly goes the other way.
        case reversed
        /// So few nights have one of their own kind on the other side that one or two would decide it.
        case tooFew
        /// One side has only weekday nights and the other only weekend nights: there is nothing alike to compare.
        case noOverlap
    }

    /// The nights of one kind of day on both sides.
    struct Nights: Equatable, Sendable {
        var tagged = 0, other = 0
        /// How many pairs of like nights there are at most. A single night on either side counts for none: it would
        /// decide this kind of day alone.
        var pairs: Int { min(tagged, other) < 2 ? 0 : min(tagged, other) }
        var meet: Bool { tagged > 0 && other > 0 }
    }

    /// Fewer pairs of like nights than this are `tooFew`.
    static let minPairs = 3

    public var verdict: Verdict
    var weekdays: Nights
    var weekends: Nights
    /// How the nights on the tagged side are named: "3 weekday nights after and 19 others".
    var side = "after"
    /// Pairs of like nights over both kinds of day.
    var pairs: Int { weekdays.pairs + weekends.pairs }

    struct Reading: Equatable {
        var value: Double
        var weekend: Bool
    }

    /// `difference` is tagged minus other: as shown for Daily tags, and unrounded for an experiment, whose averages are
    /// compared as they are (`rounds` false). `floor` and `noiseFactor` are those of the comparison it comes from. Each day type counts by the nights it has on both sides, n1 x n2 / (n1 + n2), and the
    /// allowance for chance uses the other nights' spread within the day types compared. `minPairs` is one less when an
    /// experiment tries its answer without one of the nights.
    static func of(difference: Double, tagged: [Reading], other: [Reading], floor: Int, noiseFactor: Double,
                   rounds: Bool = true, minPairs: Int = DayTypeCheck.minPairs) -> DayTypeCheck {
        var sum = 0.0, weight = 0.0, squares = 0.0, free = 0
        var check = DayTypeCheck(verdict: .noOverlap, weekdays: Nights(), weekends: Nights())
        for weekend in [false, true] {
            let a = tagged.filter { $0.weekend == weekend }.map(\.value)
            let b = other.filter { $0.weekend == weekend }.map(\.value)
            let nights = Nights(tagged: a.count, other: b.count)
            if weekend { check.weekends = nights } else { check.weekdays = nights }
            if nights.meet { check.verdict = .tooFew }
            guard nights.pairs > 0 else { continue }
            let mean = WeekReview.mean(b)
            squares += b.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            free += b.count - 1
            let w = Double(a.count * b.count) / Double(a.count + b.count)
            sum += w * (WeekReview.mean(a) - mean)
            weight += w
        }
        guard check.pairs >= minPairs, free > 0 else { return check }
        let matched = rounds ? (sum / weight).rounded() : sum / weight
        let limit = max(Double(floor), noiseFactor * (squares / Double(free) / weight).squareRoot())
        if abs(matched) < limit - hair {
            check.verdict = .unclear
        } else if difference != 0, (matched > 0) != (difference > 0) {
            check.verdict = .reversed
        } else {
            check.verdict = 2 * abs(matched) >= abs(difference) - hair ? .holds : .unclear
        }
        return check
    }

    /// Averages that are 2 bpm apart can come out as 1.9999999999999.
    static let hair = 1e-9

    /// Whether the two averages can be put next to each other at all.
    var canCompare: Bool { verdict != .tooFew && verdict != .noOverlap }

    /// Only the kinds of day that were compared.
    private var alike: String {
        if weekends.pairs == 0 { return "Among weekday nights alone, " }
        if weekdays.pairs == 0 { return "Among weekend nights alone, " }
        return "With weekdays compared to weekdays and weekends to weekends, "
    }

    /// "1 weekday night after and 19 others".
    private var counts: String {
        [(weekdays, "weekday"), (weekends, "weekend")].filter { verdict == .tooFew ? $0.0.meet : $0.0.pairs > 0 }.map { nights, kind in
            "\(nights.tagged) \(kind) \(nights.tagged == 1 ? "night" : "nights") \(side) and "
                + "\(nights.other) \(nights.other == 1 ? "other" : "others")"
        }.joined(separator: ", ")
    }

    /// The sentence after the two averages, nil when the difference holds.
    var note: String? {
        switch verdict {
        case .holds: return nil
        case .unclear: return alike + "no clear difference is left."
        case .reversed: return alike + "it looks different, so the day of the week may play a part."
        case .tooFew: return "Too few nights are from the same kind of day to compare fairly yet: \(counts)."
        case .noOverlap:
            return "One side has only weekday nights and the other only weekend nights, so they can't be compared fairly yet."
        }
    }

    /// For a difference that holds, when nights of one kind of day are on one side alone: what it rests on.
    var basis: String? {
        guard verdict == .holds, weekdays.pairs == 0 || weekends.pairs == 0, weekdays != Nights(), weekends != Nights() else { return nil }
        return "It also holds between like days: \(counts)."
    }
}
