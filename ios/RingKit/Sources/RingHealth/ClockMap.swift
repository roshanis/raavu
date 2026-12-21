// RingHealth: from the ring's wall clock to real moments. The ring keeps the UTC offset of its last clock
// set until the next one (docs/PROTOCOL.md §4: history is relative to the wall time last written), so the
// clock-set log cut into segments by real moment says which offset a wall time was shown with. Before
// the log's first entry, the phone's zone rules stand in.
// Source of truth: docs/PROTOCOL.md §4, `ClockSet` (ClockSetLog.swift) and RingTime's `WallMinute`.
import RingTime

/// A time zone's rules: its identifier and its UTC offset at any real moment.
public protocol ZoneRules: Sendable {
    var identifier: String { get }
    /// The UTC offset in seconds at the real moment `atUnix` (Unix seconds).
    func secondsFromGMT(atUnix: Int64) -> Int
}

/// Zone rules given as steps: from each step's real moment on, its offset holds until the next step.
/// Before the first step the first step's offset holds; with no step the offset is 0.
public struct FixedRulesZone: ZoneRules {
    public let identifier: String
    private let moments: [Int64]
    private let offsets: [Int]

    /// `steps` in any order; they are sorted by moment.
    public init(identifier: String, steps: [(fromUnix: Int64, offset: Int)]) {
        let sorted = steps.sorted { $0.fromUnix < $1.fromUnix }
        self.identifier = identifier
        self.moments = sorted.map(\.fromUnix)
        self.offsets = sorted.map(\.offset)
    }

    public func secondsFromGMT(atUnix: Int64) -> Int {
        guard var offset = offsets.first else { return 0 }
        for (moment, o) in zip(moments, offsets) where moment <= atUnix { offset = o }
        return offset
    }
}

/// Where a wall-clock slot or night lands in real time.
public enum Placement: Equatable, Sendable {
    /// One offset fits: real moment = wall time read as UTC, less `offset`.
    case placed(offset: Int)
    /// Two or more different offsets fit.
    case ambiguous
    /// No offset fits.
    case outside
}

/// The map from the ring's wall clock to real moments, made from the clock-set log and the phone's zone
/// rules.
///
/// Segments: the entries are sorted by real moment (`ClockSet.moment`); of entries at the same real moment
/// only the last one in the log is kept (the others would cover no time); an entry whose offset equals the
/// one before it is dropped (a set with the same offset only corrects drift). The kept entries e0...en make
/// segments: segment i covers real time [U_i, U_(i+1)) with offset o_i, the last one open-ended. Before U_0
/// lies the pre-log segment, whose offset is the zone's offset (`zoneOffset(at:)`) at the slot's or the
/// night's wall start. When that offset equals o_0, the pre-log segment and segment 0 are one segment.
///
/// A slot or night is read with each segment's offset; the segment is a candidate when that real interval
/// fits it (overlap for a slot, containment for a night). The result counts the different offsets of the
/// candidates: exactly one places with it, none is `.outside`, two or more are `.ambiguous`.
///
/// A set the ring may have taken (written, never answered; `ClockSetLog.parseUnsure`) whose offset is not
/// the one of the segment it falls in adds a span of its own, from its moment to the next set the ring took,
/// beside the segments: until that set the ring kept one offset or the other. When that next set has the same
/// offset, the span goes on to the end of its segment, so a night across it is weighed whole. A slot either offset fits is
/// then `.ambiguous`, and so is a night that started before such a set and, by its offset, ended after it.
///
/// On the days in `unknownDays` the ring's zone was not known (`ClockSetLog.parseUnknown`): a slot that starts on
/// one, and a night that ends on one, is `.ambiguous`.
public struct RingClockMap: Sendable {
    /// The slack at each edge of a segment when a night must lie inside it: ring drift between daily sets
    /// and whole-minute rounding.
    public static let nightEdgeToleranceSeconds: Int64 = 120

    /// The kept entries, in real-moment order.
    public let entries: [ClockSet]
    /// The sets the ring may have taken, each with the moment of the next set it took (nil: none yet).
    private let unsure: [(set: ClockSet, until: Int64?)]
    private let unknownDays: [ClosedRange<RingDay>]
    public let zone: any ZoneRules

    public init(sets: [ClockSet], unsure: [ClockSet] = [], unknownDays: [ClosedRange<RingDay>] = [], zone: any ZoneRules) {
        self.unknownDays = unknownDays
        let sorted = sets.enumerated()
            .sorted { ($0.element.moment, $0.offset) < ($1.element.moment, $1.offset) }
            .map(\.element)
        var kept: [ClockSet] = []
        for set in sorted {
            if let last = kept.last, last.moment == set.moment { kept.removeLast() }
            if let last = kept.last, last.secondsFromGMT == set.secondsFromGMT { continue }
            kept.append(set)
        }
        self.entries = kept
        // The next set taken, also one that is not kept above because it has the same offset as the one before.
        self.unsure = unsure.map { set in (set, sorted.first { $0.moment >= set.moment }?.moment) }
        self.zone = zone
    }

    /// The zone's offset at wall time `wall`: of the zone's offsets one day before and one day after `wall`
    /// read as UTC, keep each offset o for which the zone shows `wall` at moment `wall` - o. If both fit
    /// (the repeated hour), the larger (the earlier moment); if neither fits (the missing hour), the one
    /// from a day before.
    public func zoneOffset(at wall: WallMinute) -> Int {
        let w = wall.timegm
        let before = zone.secondsFromGMT(atUnix: w - 86_400)
        let after = zone.secondsFromGMT(atUnix: w + 86_400)
        let fits = [before, after].filter { zone.secondsFromGMT(atUnix: w - Int64($0)) == $0 }
        return fits.max() ?? before
    }

    /// The slot [start, start + `minutes`) on the ring's clock. A segment is a candidate when the slot read
    /// with its offset overlaps the segment's real span (both half-open, no tolerance). A slot of 0 minutes
    /// or fewer overlaps nothing.
    public func placeSlot(start: WallMinute, minutes: Int) -> Placement {
        if minutes > 0, unknownDays.contains(where: { $0.contains(start.ringDay) }) { return .ambiguous }
        let a = start.timegm
        let length = Int64(minutes) * 60
        let certain = spans(preLog: zoneOffset(at: start))
        let fitting = (certain + unsureSpans(beside: certain)).filter { span in
            let low = a - Int64(span.offset)
            let high = low + length
            return length > 0
                && (span.from.map { high > $0 } ?? true)
                && (span.to.map { low < $0 } ?? true)
        }
        return Self.decide(fitting)
    }

    /// The night [start, end] on the ring's clock, placed with one offset. A segment is a candidate when the
    /// whole night read with its offset lies inside the segment's real span, allowing
    /// `nightEdgeToleranceSeconds` at each edge. A night whose end is before its start fits nothing.
    public func placeNight(start: WallMinute, end: WallMinute) -> Placement {
        let s = start.timegm
        let e = end.timegm
        guard e >= s else { return .outside }
        if unknownDays.contains(where: { $0.contains(end.ringDay) }) { return .ambiguous }
        let tolerance = Self.nightEdgeToleranceSeconds
        let certain = spans(preLog: zoneOffset(at: start))
        let uncertain = unsureSpans(beside: certain)
        for span in uncertain {
            guard let from = span.from else { continue }
            let o = Int64(span.offset)
            if s - o < from - tolerance, e - o > from + tolerance,
               span.to.map({ e - o <= $0 + tolerance }) ?? true { return .ambiguous }
        }
        let fitting = (certain + uncertain).filter { span in
            let o = Int64(span.offset)
            return (span.from.map { s - o >= $0 - tolerance } ?? true)
                && (span.to.map { e - o <= $0 + tolerance } ?? true)
        }
        return Self.decide(fitting)
    }

    // MARK: - Segments

    /// A real span [from, to) with its offset; nil is open-ended.
    private struct Span {
        var from: Int64?
        var to: Int64?
        var offset: Int
    }

    /// The pre-log segment with offset `preLog`, then one segment per kept entry. The pre-log segment joins
    /// segment 0 when their offsets are equal.
    private func spans(preLog: Int) -> [Span] {
        guard let first = entries.first else { return [Span(from: nil, to: nil, offset: preLog)] }
        var out: [Span] = []
        for (i, entry) in entries.enumerated() {
            let to = i + 1 < entries.count ? entries[i + 1].moment : nil
            out.append(Span(from: entry.moment, to: to, offset: entry.secondsFromGMT))
        }
        if preLog == first.secondsFromGMT {
            out[0].from = nil
        } else {
            out.insert(Span(from: nil, to: first.moment, offset: preLog), at: 0)
        }
        return out
    }

    /// The spans of the sets the ring may have taken, but for those that would not have changed its offset.
    private func unsureSpans(beside certain: [Span]) -> [Span] {
        unsure.compactMap { set, until in
            let now = certain.first { span in
                (span.from.map { set.moment >= $0 } ?? true) && (span.to.map { set.moment < $0 } ?? true)
            }
            guard now?.offset != set.secondsFromGMT, until.map({ $0 > set.moment }) ?? true else { return nil }
            // The segment the next set starts, or falls in; with the same offset the ring's clock only went on.
            let next = until.flatMap { until in
                certain.first { span in
                    (span.from.map { until >= $0 } ?? true) && (span.to.map { until < $0 } ?? true)
                }
            }
            return Span(from: set.moment, to: next?.offset == set.secondsFromGMT ? next?.to : until, offset: set.secondsFromGMT)
        }
    }

    private static func decide(_ candidates: [Span]) -> Placement {
        let offsets = Set(candidates.map(\.offset))
        guard let offset = offsets.first else { return .outside }
        return offsets.count == 1 ? .placed(offset: offset) : .ambiguous
    }
}
