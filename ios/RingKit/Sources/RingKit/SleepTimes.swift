// SleepTimes: sleep times the person corrected, for a night the ring began too early or ended too late. They sit on top
// of what the ring recorded and never change a stored row: without the correction the ring's own night is back.
import Foundation
import RingScores
import RingStore
import RingTime

/// One night's corrected start, end or both. A side that wasn't corrected follows the ring, so a night that a later sync
/// makes longer keeps growing on that side.
public struct SleepCorrection: Equatable, Sendable {
    public var start: WallMinute?
    public var end: WallMinute?

    public init(start: WallMinute? = nil, end: WallMinute? = nil) {
        self.start = start
        self.end = end
    }

    /// A correction only cuts, and leaves at least this much of the night.
    public static let shortestNight = 60

    /// `night` cut to the corrected times. Unchanged when they don't fit it (any more), see `cut`.
    public func applied(to night: RingStore.SleepSession) -> RingStore.SleepSession { cut(night) ?? night }

    /// Whether the corrected times leave enough of `night`.
    public func fits(_ night: RingStore.SleepSession) -> Bool { cut(night) != nil }

    /// Whether each corrected time also cuts something off `night`. One chosen for a night that a sync has replaced since
    /// can lie outside the new one: it would be kept and change nothing.
    public func isInside(_ night: RingStore.SleepSession) -> Bool {
        fits(night) && start.map { $0 > night.start } != false && end.map { $0 < night.end } != false
    }

    /// Nil when another night is stored for the day, when almost nothing would be left, or when no stage that counts as
    /// sleep would be left in a night that has one: the scores, and the night in Apple Health, would be gone.
    private func cut(_ night: RingStore.SleepSession) -> RingStore.SleepSession? {
        let from = max(night.start, start ?? night.start), to = min(night.end, end ?? night.end)
        guard to.minutes(since: from) >= Self.shortestNight else { return nil }
        guard from != night.start || to != night.end else { return night }
        var stages: [RingStore.SleepStage] = []
        var cursor = night.start
        for s in night.stages {
            let begin = s.start ?? cursor
            let finish = begin.adding(minutes: s.minutes) ?? begin
            cursor = finish
            let a = max(begin, from), b = min(finish, to)
            if a < b { stages.append(RingStore.SleepStage(start: a, stage: s.stage, minutes: b.minutes(since: a))) }
        }
        guard !stages.isEmpty, stages.contains(where: Self.isAsleep) || !night.stages.contains(where: Self.isAsleep) else { return nil }
        return RingStore.SleepSession(start: from, end: to, stages: stages)
    }

    private static func isAsleep(_ stage: RingStore.SleepStage) -> Bool { ["light", "deep", "rem"].contains(stage.stage) }

    /// The times to offer for a corrected start and end: where a stage of the ring's own night begins or ends, each
    /// leaving at least `shortestNight` of it. The ring's own start and end come first and last.
    public static func choices(for night: RingStore.SleepSession) -> (starts: [WallMinute], ends: [WallMinute]) {
        var starts: Set<WallMinute> = [night.start], ends: Set<WallMinute> = [night.end]
        var cursor = night.start
        for s in night.stages {
            let begin = s.start ?? cursor
            let finish = begin.adding(minutes: s.minutes) ?? begin
            cursor = finish
            if begin > night.start, night.end.minutes(since: begin) >= shortestNight { starts.insert(begin) }
            // The night stays the same day's: its last minute decides which morning it is.
            if finish < night.end, finish.minutes(since: night.start) >= shortestNight, finish.ringDay == night.end.ringDay {
                ends.insert(finish)
            }
        }
        return (starts.sorted(), ends.sorted())
    }
}

/// What the "Correct the sleep times" sheet offers for a night.
public struct SleepTimeChoices: Equatable, Sendable {
    public let starts: [WallMinute]
    public let ends: [WallMinute]
    /// The times the pages show now.
    public let start: WallMinute
    public let end: WallMinute
    /// Whether a correction is stored, also one that a later sync made too small for the night.
    public let corrected: Bool
    /// Whether earlier corrections could not be read, so that they don't count now.
    public var earlierLost = false
    private let recorded: RingStore.SleepSession

    init(recorded: RingStore.SleepSession, correction: SleepCorrection?) {
        let shown = correction?.applied(to: recorded) ?? recorded
        let choices = SleepCorrection.choices(for: recorded)
        // A corrected time stays on offer when a later sync moved the stages.
        starts = Set(choices.starts + [shown.start]).sorted()
        ends = Set(choices.ends + [shown.end]).sorted()
        start = shown.start
        end = shown.end
        corrected = correction != nil
        self.recorded = recorded
    }

    /// The correction for the chosen times: only the sides that differ from the ring's, so the other one goes on
    /// following the ring.
    public func correction(start: WallMinute, end: WallMinute) -> SleepCorrection {
        SleepCorrection(start: start == recorded.start ? nil : start, end: end == recorded.end ? nil : end)
    }

    public func fits(start: WallMinute, end: WallMinute) -> Bool { correction(start: start, end: end).fits(recorded) }

    /// Whether such a night is too short for the averages, the report and Ask (docs/ACCURACY.md, "A valid night").
    public func isShort(start: WallMinute, end: WallMinute) -> Bool {
        end.minutes(since: start) < RingScores.MorningNote.minNightMinutes
    }
}

/// The corrected nights by the day they ended on, as kept in `sleep-times.json` beside ring.db:
/// `{"kind": "raavu-sleep-times", "nights": {"2026-11-19": {"start": "2026-11-18T23:10"}}, "schema": 1}`.
public struct SleepTimes: Equatable, Sendable {
    public private(set) var nights: [RingDay: SleepCorrection] = [:]

    public init() {}

    public subscript(day: RingDay) -> SleepCorrection? {
        get { nights[day] }
        set { nights[day] = newValue.flatMap { $0 == SleepCorrection() ? nil : $0 } }
    }

    /// The night of `day` with its correction, when it has one.
    func applied(to night: RingStore.SleepSession, on day: RingDay) -> RingStore.SleepSession { nights[day]?.applied(to: night) ?? night }

    public static let fileName = "sleep-times.json"
    static let kind = "raavu-sleep-times"
    static let schema = 1

    public enum FileError: Error, Equatable {
        /// The bytes can't be read now. The file is left as it is: nothing is saved over it.
        case notReadable
        /// The file isn't one this version writes. Its bytes, to be kept beside the next file (`write(to:keeping:)`).
        case damaged(Data)
        case noRoomForCopy
    }

    /// The file at `url`; no corrections when there is none. One night that makes no sense counts as a damaged file, so
    /// nothing is dropped from it by the next save.
    public static func read(_ url: URL) throws -> SleepTimes {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return SleepTimes()
        } catch {
            throw FileError.notReadable
        }
        return try parse(data)
    }

    /// The file's bytes, also from a backup. Throws `FileError.damaged`.
    static func parse(_ data: Data) throws -> SleepTimes {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.kind == kind, file.schema == schema else {
            throw FileError.damaged(data)
        }
        var out = SleepTimes()
        for (iso, times) in file.nights {
            let c = SleepCorrection(start: times.start.flatMap(WallMinute.init(iso:)), end: times.end.flatMap(WallMinute.init(iso:)))
            guard let day = RingDay(iso: iso), c != SleepCorrection(), (c.start == nil) == (times.start == nil),
                  (c.end == nil) == (times.end == nil) else { throw FileError.damaged(data) }
            out[day] = c
        }
        return out
    }

    /// Writes the file whole, in one step. `damaged`: the bytes that were found in its place, which are kept first as
    /// `sleep-times.json.damaged` (`-2` and so on for a later one).
    public func write(to url: URL, keeping damaged: Data? = nil) throws {
        if let damaged { try Self.keep(damaged, beside: url) }
        var nights: [String: File.Times] = [:]
        for (day, c) in self.nights { nights[day.iso] = File.Times(start: c.start?.iso, end: c.end?.iso) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(File(kind: Self.kind, schema: Self.schema, nights: nights)).write(to: url, options: .atomic)
    }

    private static func keep(_ bytes: Data, beside url: URL) throws {
        for number in 1...99 {
            let copy = url.appendingPathExtension(number == 1 ? "damaged" : "damaged-\(number)")
            guard let there = try? Data(contentsOf: copy) else {
                if FileManager.default.fileExists(atPath: copy.path) { continue }
                try bytes.write(to: copy, options: .atomic)
                return
            }
            if there == bytes { return }
        }
        throw FileError.noRoomForCopy
    }

    private struct File: Codable {
        struct Times: Codable { var start, end: String? }
        var kind: String
        var schema: Int
        var nights: [String: Times]
    }
}
