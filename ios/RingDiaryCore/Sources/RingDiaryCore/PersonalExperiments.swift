import Foundation

// PersonalExperiments: experiments the person starts on Trends, over 14 or 28 days. An experiment follows one habit: a
// Daily tag, or something the ring reads by itself (steps, bedtime). What it found is in ExperimentResults.swift. Pure
// local arithmetic, saved to experiments.json beside day-tags.json; no network, no scores changed, no medical claims.

/// What an experiment follows.
public enum ExperimentHabit: Hashable, Sendable {
    /// Tapped on the Daily tags card.
    case tag(TagKind)
    /// Read by the ring: nothing to tap, so it looks back over nights that are already on the phone.
    case steps, bedtime

    /// In the order of the list: what the ring reads first, then the tags in the card's order.
    public static let all: [ExperimentHabit] = [.steps, .bedtime] + TagKind.allCases.map(ExperimentHabit.tag)

    /// The id in experiments.json. A tag keeps the id it has had from the start.
    public var key: String {
        switch self {
        case .tag(let tag): return tag.rawValue
        case .steps: return "ring_steps"
        case .bedtime: return "ring_bedtime"
        }
    }

    public init?(key: String) {
        guard let found = Self.all.first(where: { $0.key == key }) else { return nil }
        self = found
    }

    public var tag: TagKind? {
        if case .tag(let tag) = self { return tag }
        return nil
    }

    public var symbol: String {
        switch self {
        case .tag(let tag): return tag.symbol
        case .steps: return "shoeprints.fill"
        case .bedtime: return "bed.double"
        }
    }

    public var title: String {
        switch self {
        case .steps: return "Steps & sleep"
        case .bedtime: return "Bedtime & sleep"
        case .tag(.alcohol): return "Alcohol & overnight recovery"
        case .tag(.workout): return "Workout & overnight recovery"
        case .tag(.lateScreen): return "Evening screens & sleep"
        case .tag(let tag): return "\(tag.label) & sleep"
        }
    }
}

/// One user-started personal experiment.
public struct PersonalExperiment: Equatable, Identifiable, Sendable {
    public static let minTargetDays = 7
    public static let maxTargetDays = 60
    /// 28 days unless the person picks 14: three steps need more nights than two.
    public static let defaultDays = 28

    public var id: String
    public var habit: ExperimentHabit
    public var title: String
    public var startDay: String
    public var targetDays: Int
    public var endedDay: String?

    public init(id: String? = nil, habit: ExperimentHabit, title: String? = nil, startDay: String,
                targetDays: Int = defaultDays, endedDay: String? = nil) {
        self.id = id ?? "\(habit.key)-\(startDay)"
        self.habit = habit
        self.title = title ?? habit.title
        self.startDay = startDay
        self.targetDays = max(Self.minTargetDays, min(Self.maxTargetDays, targetDays))
        self.endedDay = endedDay
    }

    /// The day numbers it covers, first to last. Its last night ends the morning after. Nil for a damaged first day.
    var span: ClosedRange<Int>? {
        guard let first = IsoDay.days(startDay) else { return nil }
        let planned = first + targetDays - 1
        let last = endedDay.flatMap(IsoDay.days).map { min($0, planned) } ?? planned
        return first...max(first, last)
    }

    /// Whether `today` is one of its days and it wasn't finished.
    public func isRunning(today: String) -> Bool {
        endedDay == nil && habit.tag != nil && IsoDay.days(today).map { span?.contains($0) == true } == true
    }

    /// Whether its last night is over: read, or its morning is past.
    public func isOver(today: String, lastNightIn: Bool) -> Bool {
        guard let last = span?.upperBound, let now = IsoDay.days(today) else { return endedDay != nil }
        return now > last + 1 || (now == last + 1 && lastNightIn)
    }
}

/// Persisted list of personal experiments.
public struct ExperimentLog: Equatable, Sendable {
    public var experiments: [PersonalExperiment]

    public init(experiments: [PersonalExperiment] = []) {
        self.experiments = experiments
    }

    /// Starts an experiment on `today`. An earlier one for the same habit that has `today` in it ends the day before, so
    /// no day counts twice. A habit the ring reads looks back over the `defaultDays` days before `today`, so its answer is there at once; asked again on
    /// the same day it stays the one in the list.
    @discardableResult
    public mutating func start(_ habit: ExperimentHabit, today: String,
                               targetDays: Int = PersonalExperiment.defaultDays) -> PersonalExperiment? {
        guard let now = IsoDay.days(today) else { return nil }
        let looksBack = habit.tag == nil
        let days = looksBack ? PersonalExperiment.defaultDays : targetDays
        guard let startDay = IsoDay.iso(looksBack ? now - days : now) else { return nil }
        for i in experiments.indices where experiments[i].habit == habit {
            if looksBack, experiments[i].startDay == startDay { return experiments[i] }
            guard !looksBack, let span = experiments[i].span, span.contains(now) else { continue }
            experiments[i].endedDay = IsoDay.iso(max(span.lowerBound, now - 1))
        }
        var id = "\(habit.key)-\(startDay)"
        var suffix = 2
        while experiments.contains(where: { $0.id == id }) {
            id = "\(habit.key)-\(startDay)-\(suffix)"
            suffix += 1
        }
        let started = PersonalExperiment(id: id, habit: habit, startDay: startDay, targetDays: days)
        experiments.insert(started, at: 0)
        return started
    }

    /// Marks an experiment finished on `day`.
    public mutating func finish(id: String, on day: String) {
        guard let i = experiments.firstIndex(where: { $0.id == id }) else { return }
        if experiments[i].endedDay == nil {
            experiments[i].endedDay = day
        }
    }

    /// Removes an experiment from the list.
    public mutating func remove(id: String) {
        experiments.removeAll { $0.id == id }
    }

    /// Days to read from the ring's history, both included.
    public struct DayRange: Hashable, Sendable {
        public let first: String
        public let last: String
    }

    /// The days to read from the ring's history for these experiments: those before the trend days up to `today`, which
    /// are at hand (`TagComparison.windowDays`), oldest first and at most `most` days at a time. A finished experiment
    /// keeps its answer this way, however long ago it was: its nights are read again, and no result is stored.
    public func olderDays(today: String, most: Int = 30) -> [DayRange] {
        older(today: today, most: most).compactMap { range in
            guard let first = IsoDay.iso(range.lowerBound), let last = IsoDay.iso(range.upperBound) else { return nil }
            return DayRange(first: first, last: last)
        }
    }

    /// Whether `read` holds all the older days of `experiment`.
    public static func isRead(_ experiment: PersonalExperiment, today: String, read: [DayRange]) -> Bool {
        let ranges = read.compactMap { r in
            IsoDay.days(r.first).flatMap { first in IsoDay.days(r.last).flatMap { first <= $0 ? first...$0 : nil } }
        }
        return ExperimentLog(experiments: [experiment]).older(today: today, most: 30).joined()
            .allSatisfy { day in ranges.contains { $0.contains(day) } }
    }

    private func older(today: String, most: Int) -> [ClosedRange<Int>] {
        guard let now = IsoDay.days(today), most > 0 else { return [] }
        let limit = now - TagComparison.windowDays + 1
        var out: [ClosedRange<Int>] = []
        // The night of an experiment's last day ends the day after.
        for span in experiments.compactMap(\.span).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            var from = max(span.lowerBound, (out.last?.upperBound ?? Int.min + 1) + 1)
            let end = min(span.upperBound + 1, limit - 1)
            while from <= end {
                let to = min(end, from + most - 1)
                out.append(from...to)
                from = to + 1
            }
        }
        return out
    }
}

/// experiments.json, next to day-tags.json and ring.db. Atomic writes with damaged-file preservation,
/// mirroring `DayTagFile`'s data-safety guarantees. A list with something 0.7.0 doesn't know is written as schema 2:
/// 0.7.0 then keeps the file aside as it is, where in schema 1 it would drop those experiments at its next save.
public enum ExperimentFile {
    public static let name = "experiments.json"
    public static let kind = "ring-diary-experiments"
    /// The newest this build reads.
    public static let schema = 2
    public static let maxDamagedCopies = 99

    public enum Contents: Equatable, Sendable {
        case none
        case log(ExperimentLog)
        case unreadable
        case damaged(Data)

        public var shownLog: ExperimentLog? {
            switch self {
            case .none, .damaged: return ExperimentLog()
            case .log(let log): return log
            case .unreadable: return nil
            }
        }

        public var isDamaged: Bool {
            if case .damaged = self { return true }
            return false
        }
    }

    public enum SaveError: Error, Equatable {
        case unreadableAtLoad
        case noRoomForCopy
    }

    public static func decode(_ data: Data) -> ExperimentLog? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["kind"] as? String == kind,
              let version = object["schema"] as? Int, (1...schema).contains(version),
              let rawList = object["experiments"] as? [[String: Any]] else { return nil }
        var out: [PersonalExperiment] = []
        var seen: Set<String> = []
        for item in rawList {
            guard let id = item["id"] as? String, !id.isEmpty, !seen.contains(id),
                  let key = item["tag"] as? String, let habit = ExperimentHabit(key: key),
                  let startDay = item["start_day"] as? String, IsoDay.days(startDay) != nil,
                  let targetDays = item["target_days"] as? Int else { continue }
            let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let endedRaw = item["ended_day"] as? String
            let endedDay = endedRaw.flatMap { IsoDay.days($0) != nil ? $0 : nil }
            seen.insert(id)
            out.append(PersonalExperiment(id: id, habit: habit, title: title, startDay: startDay,
                                          targetDays: targetDays, endedDay: endedDay))
        }
        return ExperimentLog(experiments: out)
    }

    public static func encode(_ log: ExperimentLog) -> Data {
        let items: [[String: Any]] = log.experiments.map { e in
            var dict: [String: Any] = [
                "id": e.id,
                "tag": e.habit.key,
                "title": e.title,
                "start_day": e.startDay,
                "target_days": e.targetDays,
            ]
            if let ended = e.endedDay { dict["ended_day"] = ended }
            return dict
        }
        let old = log.experiments.allSatisfy { $0.habit.tag != nil }
        let object: [String: Any] = ["kind": kind, "schema": old ? 1 : 2, "experiments": items]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    public static func read(_ url: URL) -> Contents {
        read(url, reading: { try Data(contentsOf: $0) })
    }

    static func read(_ url: URL, reading: (URL) throws -> Data) -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? reading(url) else { return .unreadable }
        guard let log = decode(data) else { return .damaged(data) }
        return .log(log)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        let suffix = number <= 1 ? ".damaged" : ".damaged-\(number)"
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
    }

    public static func save(_ log: ExperimentLog, to url: URL, was: Contents) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        if case .damaged(let old) = was { try keepCopy(old, of: url) }
        try encode(log).write(to: url, options: .atomic)
    }

    static func keepCopy(_ bytes: Data, of url: URL) throws {
        for number in 1...maxDamagedCopies {
            let copy = damagedCopyURL(for: url, number: number)
            guard FileManager.default.fileExists(atPath: copy.path) else {
                try bytes.write(to: copy, options: .atomic)
                return
            }
            if (try? Data(contentsOf: copy)) == bytes { return }
        }
        throw SaveError.noRoomForCopy
    }
}
