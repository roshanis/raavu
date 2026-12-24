// SleepTimes: sleep times the person corrected, for a night the ring began too early or ended too late. They sit on top
// of what the ring recorded and never change a stored row: without the correction the ring's own night is back.
import Foundation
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

    /// `night` cut to the corrected times. Unchanged when they don't fit it (any more): another night is stored for the
    /// day, or almost nothing would be left.
    public func applied(to night: RingStore.SleepSession) -> RingStore.SleepSession {
        let from = max(night.start, start ?? night.start), to = min(night.end, end ?? night.end)
        guard from != night.start || to != night.end, to.minutes(since: from) >= Self.shortestNight else { return night }
        var stages: [RingStore.SleepStage] = []
        var cursor = night.start
        for s in night.stages {
            let begin = s.start ?? cursor
            let finish = begin.adding(minutes: s.minutes) ?? begin
            cursor = finish
            let a = max(begin, from), b = min(finish, to)
            if a < b { stages.append(RingStore.SleepStage(start: a, stage: s.stage, minutes: b.minutes(since: a))) }
        }
        guard !stages.isEmpty else { return night }
        return RingStore.SleepSession(start: from, end: to, stages: stages)
    }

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
        /// Not a file this version can read. It is left as it is: nothing is saved over it.
        case notReadable
    }

    /// The file at `url`; no corrections when there is none.
    public static func read(_ url: URL) throws -> SleepTimes {
        guard FileManager.default.fileExists(atPath: url.path) else { return SleepTimes() }
        guard let file = try? JSONDecoder().decode(File.self, from: Data(contentsOf: url)), file.kind == kind,
              file.schema == schema else { throw FileError.notReadable }
        var out = SleepTimes()
        for (day, times) in file.nights {
            guard let day = RingDay(iso: day) else { continue }
            out[day] = SleepCorrection(start: times.start.flatMap(WallMinute.init(iso:)),
                                       end: times.end.flatMap(WallMinute.init(iso:)))
        }
        return out
    }

    /// Writes the file whole, in one step.
    public func write(to url: URL) throws {
        var nights: [String: File.Times] = [:]
        for (day, c) in self.nights { nights[day.iso] = File.Times(start: c.start?.iso, end: c.end?.iso) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(File(kind: Self.kind, schema: Self.schema, nights: nights)).write(to: url, options: .atomic)
    }

    private struct File: Codable {
        struct Times: Codable { var start, end: String? }
        var kind: String
        var schema: Int
        var nights: [String: Times]
    }
}
