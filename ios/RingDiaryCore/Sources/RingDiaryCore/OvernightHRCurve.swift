import Foundation

// OvernightHRCurve: one sentence under the overnight heart rate chart on the Last night card. It says when
// the heart rate came within 2 bpm of its lowest inside the sleep record, and in which third of the night,
// or that it stayed in a narrow band. It describes the readings and nothing else: no cause, no judgement.
// It is not part of any score, and the Mac's dashboard does not show it. Rules in docs/SCORES.md
// "Overnight heart rate sentence". The ring logs heart rate about every 30 minutes, so the sentence rests
// on a small number of readings.

/// One overnight heart rate reading.
public struct OvernightReading: Equatable, Sendable {
    /// The reading's moment, on the same clock as the sleep record's start and end.
    public var time: Date
    /// The wall-clock minute, "2026-11-16T03:10", for the sentence.
    public var iso: String
    public var bpm: Double

    public init(time: Date, iso: String, bpm: Double) {
        self.time = time
        self.iso = iso
        self.bpm = bpm
    }
}

/// The sleep record the sentence is about.
public struct OvernightRecord: Equatable, Sendable {
    /// Its start and end, on the same clock as the readings' `time`.
    public var start: Date
    public var end: Date
    /// The same two as wall-clock minutes, "2026-11-16T23:40", for the steady sentence.
    public var startISO: String
    public var endISO: String

    public init(start: Date, end: Date, startISO: String, endISO: String) {
        self.start = start
        self.end = end
        self.startISO = startISO
        self.endISO = endISO
    }
}

/// What the readings inside one sleep record show.
public enum OvernightHRShape: Equatable, Sendable {
    /// Every reading within `OvernightHRCurve.steadySpreadBPM` of every other: the lowest and the highest.
    case steady(low: Double, high: Double)
    /// The first reading within `OvernightHRCurve.nearLowestBPM` of the night's lowest: its clock time
    /// ("00:30") and the third of the night it fell in (0 the first, 1 the middle, 2 the last).
    case nearLowest(clock: String, third: Int)
}

public enum OvernightHRCurve {
    /// Readings outside 30 to 180 bpm are left out.
    public static let bpmRange = 30.0...180.0
    /// Sleep records from 3 to 16 hours long get a sentence (the morning note's valid night).
    public static let shortestNightMinutes = 180.0
    public static let longestNightMinutes = 960.0
    /// Readings needed inside the record: in all, and in each third of it.
    public static let minReadings = 6
    public static let minPerThird = 2
    /// Readings that span at most this many bpm make a steady night.
    public static let steadySpreadBPM = 3.0
    /// "Within 2 bpm of its lowest". A later reading at most 2 bpm under the reading named never moves the
    /// time. A later reading further under it can: to later in the night, and into another third.
    public static let nearLowestBPM = 2.0

    /// The readings from `start` to `end` (both included) within `bpmRange`, by time.
    static func readingsInside(_ readings: [OvernightReading], start: Date, end: Date) -> [OvernightReading] {
        readings
            .filter { $0.time >= start && $0.time <= end && bpmRange.contains($0.bpm) }
            .sorted { $0.time < $1.time }
    }

    /// The shape of the readings from `start` to `end` of the sleep record (both included), or nil when the
    /// record is under 3 or over 16 hours long, or has fewer than 6 readings or fewer than 2 in a third.
    public static func shape(_ readings: [OvernightReading], start: Date, end: Date) -> OvernightHRShape? {
        let length = end.timeIntervalSince(start)
        guard length >= shortestNightMinutes * 60, length <= longestNightMinutes * 60 else { return nil }
        let inside = readingsInside(readings, start: start, end: end)
        guard inside.count >= minReadings else { return nil }
        func third(_ r: OvernightReading) -> Int { min(2, Int(3 * r.time.timeIntervalSince(start) / length)) }
        var perThird = [0, 0, 0]
        for r in inside { perThird[third(r)] += 1 }
        guard perThird.allSatisfy({ $0 >= minPerThird }) else { return nil }
        let values = inside.map(\.bpm)
        guard let low = values.min(), let high = values.max() else { return nil }
        if high - low <= steadySpreadBPM { return .steady(low: low, high: high) }
        // The first reading of the night, by time, within 2 bpm of the lowest.
        guard let first = inside.first(where: { $0.bpm <= low + nearLowestBPM }),
              let clock = WallClock.shown(first.iso) else { return nil }
        return .nearLowest(clock: clock, third: third(first))
    }

    /// The sentence for a shape. `from` and `to` are the sleep record's start and end on the clock ("23:40"):
    /// the steady sentence names them, since the chart also draws the readings from before sleep.
    public static func sentence(_ shape: OvernightHRShape, from: String, to: String) -> String {
        switch shape {
        case let .steady(low, high):
            let a = DashboardWording.number(low, decimals: 0), b = DashboardWording.number(high, decimals: 0)
            return a == b ? "From \(from) to \(to) your heart rate stayed at \(a) bpm."
                : "From \(from) to \(to) your heart rate stayed between \(a) and \(b) bpm."
        case let .nearLowest(clock, third):
            let part = third <= 0 ? "first" : third == 1 ? "middle" : "last"
            return "Your heart rate came within \(DashboardWording.number(nearLowestBPM, decimals: 0)) bpm of its "
                + "lowest by \(clock), in the \(part) third of the night."
        }
    }

    /// The sentence for `readings`, every reading the chart draws, or nil: see `shape`. Nil as well unless
    /// `chartLowest`, the point the chart marks as its lowest ("Lowest 54 bpm at 01:15", the first of the
    /// lowest of every reading it draws, from the start of the hour the record began), lies inside the record
    /// and within `bpmRange`, and is the lowest of the readings the sentence uses. So the sentence's "lowest"
    /// is always the one the chart marks. A steady night has none either when a reading inside the record is
    /// outside `bpmRange` (one over 180): the chart draws it, and the sentence would say the heart rate stayed
    /// in a band the chart shows it leaving.
    public static func sentence(_ readings: [OvernightReading], record: OvernightRecord,
                                chartLowest: OvernightReading?) -> String? {
        guard let chartLowest, chartLowest.time >= record.start, chartLowest.time <= record.end,
              bpmRange.contains(chartLowest.bpm),
              let low = readingsInside(readings, start: record.start, end: record.end).map(\.bpm).min(),
              low == chartLowest.bpm,
              let shape = shape(readings, start: record.start, end: record.end),
              let from = WallClock.shown(record.startISO), let to = WallClock.shown(record.endISO)
        else { return nil }
        if case .steady = shape, readings.contains(where: {
            $0.time >= record.start && $0.time <= record.end && !bpmRange.contains($0.bpm)
        }) {
            return nil
        }
        return sentence(shape, from: from, to: to)
    }
}
