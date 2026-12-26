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

    /// What the experiment asks, as the card and its list name it.
    public var question: String {
        switch self {
        case .steps: return "Do my nights change when I walk more?"
        case .bedtime: return "What changes when I go to bed later?"
        case .tag(let tag):
            switch tag {
            case .lateMeal: return "Does eating late make a difference for me?"
            case .lateCaffeine: return "How late can I have coffee?"
            case .alcohol: return "Does alcohol change my nights?"
            case .workout: return "What do workouts do to my nights?"
            case .morningWalk: return "Does a morning walk make a difference for me?"
            case .morningSunlight: return "Does morning sunlight make a difference for me?"
            case .magnesium: return "Does magnesium make a difference for me?"
            case .coldShower: return "Does a cold shower make a difference for me?"
            case .travel: return "How do I sleep after travel?"
            case .highStress: return "What do stressful days do to my nights?"
            case .restDay: return "Does a rest day make a difference for me?"
            case .lateScreen: return "Do I go to bed later after evening screens?"
            case .eveningWalk: return "Does an evening walk make a difference for me?"
            case .readingBeforeBed: return "Does reading before bed make a difference for me?"
            case .eveningMeditation: return "Does evening meditation make a difference for me?"
            }
        }
    }

    /// The name kept in experiments.json, which 0.7.0 shows.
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

/// How an experiment on a tag compares.
public enum ExperimentMode: String, CaseIterable, Sendable {
    /// Some days with the tag and some without, all within the experiment.
    case days
    /// Something kept every day, against as many days before it.
    case habit

    /// On the button that chooses it.
    public var label: String { self == .days ? "Compare days" : "Try a habit" }

    /// In the list while `chosen` is picked, for a tag that has one running in this mode: a tag has one at a time.
    public func runningLabel(chosen: ExperimentMode) -> String { self == chosen ? "Running" : "\(label) is running" }
}

/// How a tag reads as something kept every day.
public struct DailyHabit: Equatable, Sendable {
    /// "No alcohol", "Magnesium every day".
    public let title: String
    /// "What changes without alcohol?", "What changes with magnesium every day?"
    public let question: String
    /// Kept by going without the tag, not by tapping it.
    public let goesWithout: Bool
    /// The row of an answer, and its nights in a sentence.
    let name: ExperimentStepName
}

extension TagKind {
    /// Nil for what nobody does every day: travel, high stress and rest days.
    public var daily: DailyHabit? {
        func every(_ title: String) -> DailyHabit {
            DailyHabit(title: title, question: "What changes with \(title.prefix(1).lowercased() + title.dropFirst())?", goesWithout: false,
                       name: .init(row: label, phrase: experimentWords.after))
        }
        func no(_ title: String, _ without: String, _ all: String? = nil) -> DailyHabit {
            DailyHabit(title: title, question: "What changes without \(all ?? without)?", goesWithout: true,
                       name: .init(row: title, phrase: "after a day without \(without)"))
        }
        switch self {
        case .alcohol: return no("No alcohol", "alcohol")
        case .lateCaffeine: return no("No late caffeine", "late caffeine")
        case .lateMeal: return no("No late meals", "a late meal", "late meals")
        case .lateScreen: return no("No late screens", "late screen time")
        case .workout: return every("A workout every day")
        case .morningWalk: return every("A morning walk every day")
        case .morningSunlight: return every("Morning sunlight every day")
        case .magnesium: return every("Magnesium every day")
        case .coldShower: return every("A cold shower every day")
        case .eveningWalk: return every("An evening walk every day")
        case .readingBeforeBed: return every("Reading before bed every day")
        case .eveningMeditation: return every("Evening meditation every day")
        case .travel, .highStress, .restDay: return nil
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
    public var mode: ExperimentMode
    /// It counts on after its planned days, until it is finished. One from 0.7.0 ended with them.
    public var goesOn: Bool

    public init(id: String? = nil, habit: ExperimentHabit, title: String? = nil, startDay: String,
                targetDays: Int = defaultDays, endedDay: String? = nil, mode: ExperimentMode = .days, goesOn: Bool = false) {
        self.id = id ?? "\(habit.key)-\(startDay)"
        self.habit = habit
        self.mode = mode
        self.title = title ?? (mode == .habit ? habit.tag?.daily?.title : nil) ?? habit.title
        self.startDay = startDay
        self.targetDays = max(Self.minTargetDays, min(Self.maxTargetDays, targetDays))
        self.endedDay = endedDay
        self.goesOn = goesOn
    }

    public var question: String { (mode == .habit ? habit.tag?.daily?.question : nil) ?? habit.question }

    /// The last day number of one that goes on and was not finished, after its first: a hundred years.
    private static let noEnd = 36_500

    /// The day numbers it covers, first to last. Its last night ends the morning after. Nil for a damaged first day.
    var span: ClosedRange<Int>? {
        guard let first = IsoDay.days(startDay) else { return nil }
        let planned = first + targetDays - 1, ended = endedDay.flatMap(IsoDay.days)
        let last = goesOn ? ended ?? first + Self.noEnd : ended.map { min($0, planned) } ?? planned
        return first...max(first, last)
    }

    /// The day numbers whose nights it needs: its own, and for a habit as many before them.
    var readSpan: ClosedRange<Int>? {
        guard let span else { return nil }
        return mode == .habit ? span.lowerBound - targetDays...span.upperBound : span
    }

    /// "6 of 28", and "41" past its planned days.
    func dayText(_ number: Int) -> String { number > targetDays ? "\(number)" : "\(number) of \(targetDays)" }

    /// Whether `today` is one of its days and it wasn't finished.
    public func isRunning(today: String) -> Bool {
        endedDay == nil && habit.tag != nil && IsoDay.days(today).map { span?.contains($0) == true } == true
    }

    /// How long a finished experiment stays among the others, in days after its last one.
    static let shownDays = 7

    /// Whether it ended so long ago that the card folds it away.
    public func isPast(today: String) -> Bool {
        guard let last = span?.upperBound, let now = IsoDay.days(today) else { return false }
        return now > last + Self.shownDays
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
    /// no day counts twice; one that began today has no other day, so the new one takes its place. A habit the ring reads looks back over the `defaultDays` days before `today`, so its answer is there at once; asked again on
    /// the same day it stays the one in the list.
    @discardableResult
    public mutating func start(_ habit: ExperimentHabit, today: String, targetDays: Int = PersonalExperiment.defaultDays,
                               mode: ExperimentMode = .days) -> PersonalExperiment? {
        guard let now = IsoDay.days(today), mode == .days || habit.tag?.daily != nil else { return nil }
        let looksBack = habit.tag == nil
        let days = looksBack ? PersonalExperiment.defaultDays : targetDays
        guard let startDay = IsoDay.iso(looksBack ? now - days : now) else { return nil }
        if looksBack {
            if let same = experiments.first(where: { $0.habit == habit && $0.startDay == startDay }) { return same }
        } else {
            experiments.removeAll { $0.habit == habit && $0.span?.lowerBound == now }
            for i in experiments.indices where experiments[i].habit == habit && experiments[i].span?.contains(now) == true {
                experiments[i].endedDay = IsoDay.iso(now - 1)
            }
        }
        var id = "\(habit.key)-\(startDay)"
        var suffix = 2
        while experiments.contains(where: { $0.id == id }) {
            id = "\(habit.key)-\(startDay)-\(suffix)"
            suffix += 1
        }
        let started = PersonalExperiment(id: id, habit: habit, startDay: startDay, targetDays: days, mode: mode, goesOn: !looksBack)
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

    /// Whether an experiment on a tag that is over can count on: until a week after its last day, and not when another one
    /// on the same tag has followed.
    public func canKeepGoing(_ experiment: PersonalExperiment, today: String) -> Bool {
        guard let now = IsoDay.days(today), let last = experiment.span?.upperBound, experiment.habit.tag != nil,
              last...(last + PersonalExperiment.shownDays) ~= now else { return false }
        return !experiments.contains {
            $0.id != experiment.id && $0.habit == experiment.habit && $0.span.map { $0.upperBound > last } == true
        }
    }

    /// Lets it count on until it is finished. The days since its last one count too, where they were tagged.
    public mutating func keepGoing(id: String, today: String) {
        guard let i = experiments.firstIndex(where: { $0.id == id }), canKeepGoing(experiments[i], today: today) else { return }
        experiments[i].endedDay = nil
        experiments[i].goesOn = true
    }

    /// Removes an experiment from the list.
    public mutating func remove(id: String) {
        experiments.removeAll { $0.id == id }
    }

    /// Adds the experiments of `other` that are not here, after the ones that are, and changes none of these.
    public mutating func add(_ other: ExperimentLog) -> AddedEntries {
        var counts = AddedEntries()
        for e in other.experiments {
            if let mine = experiments.first(where: { $0.id == e.id }) {
                if mine == e { counts.same += 1 } else { counts.kept += 1 }
            } else {
                experiments.append(e)
                counts.new += 1
            }
        }
        return counts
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
        // Days in a row are one stretch, whichever experiment they are for, so that few reads are needed.
        var stretches: [ClosedRange<Int>] = []
        for span in experiments.compactMap(\.readSpan).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            // The night of an experiment's last day ends the day after.
            let end = min(span.upperBound + 1, limit - 1)
            guard span.lowerBound <= end else { continue }
            if let last = stretches.last, span.lowerBound <= last.upperBound + 1 {
                stretches[stretches.count - 1] = last.lowerBound...max(last.upperBound, end)
            } else {
                stretches.append(span.lowerBound...end)
            }
        }
        return stretches.flatMap { s in
            stride(from: s.lowerBound, through: s.upperBound, by: most).map { $0...min(s.upperBound, $0 + most - 1) }
        }
    }
}

/// experiments.json, next to day-tags.json and ring.db. A save reads the new file back before it takes the old one's place
/// (promise D4), and a file that is damaged, in whole or in one entry, is kept in a copy first, as `DayTagFile` does. A list with something 0.7.0 doesn't know is written as schema 2:
/// 0.7.0 then keeps the file aside as it is, where in schema 1 it would drop those experiments at its next save.
public enum ExperimentFile {
    public static let name = "experiments.json"
    public static let kind = "ring-diary-experiments"
    /// The newest this build reads.
    public static let schema = 2
    public static let maxDamagedCopies = 99
    /// Tags that 0.7.0 doesn't know.
    static let newTags: Set<TagKind> = [.morningSunlight, .eveningWalk, .readingBeforeBed, .eveningMeditation]

    public enum Contents: Equatable, Sendable {
        case none
        case log(ExperimentLog)
        /// The entries that could be read, and the file as it is: the next save would lose the others.
        case partly(ExperimentLog, Data)
        case unreadable
        case damaged(Data)

        public var shownLog: ExperimentLog? {
            switch self {
            case .none, .damaged: return ExperimentLog()
            case .log(let log), .partly(let log, _): return log
            case .unreadable: return nil
            }
        }

        /// The bytes to keep in a copy before the file is written again.
        var toKeep: Data? {
            switch self {
            case .damaged(let data), .partly(_, let data): return data
            case .none, .log, .unreadable: return nil
            }
        }

        /// What the card says above the list.
        public var notice: String? {
            switch self {
            case .damaged: return ExperimentEvaluator.damagedNotice
            case .partly: return ExperimentEvaluator.someDamagedNotice
            case .none, .log, .unreadable: return nil
            }
        }
    }

    public enum SaveError: Error, Equatable {
        case unreadableAtLoad
        /// What was written did not read back the same. The old file is still there.
        case notReadBack
    }

    /// The entries that can be read; nil when the file as a whole can't.
    public static func decode(_ data: Data) -> ExperimentLog? { parse(data)?.log }

    /// `skipped`: the entries that could not be read as they were written. One that can't be, from its first day to the day
    /// it was stopped, is left out: with another end it would give another answer.
    static func parse(_ data: Data) -> (log: ExperimentLog, skipped: Int)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["kind"] as? String == kind,
              let version = object["schema"] as? Int, (1...schema).contains(version),
              let rawList = object["experiments"] as? [Any] else { return nil }
        var out: [PersonalExperiment] = []
        var seen: Set<String> = []
        for raw in rawList {
            guard let item = raw as? [String: Any], let id = item["id"] as? String, !id.isEmpty, !seen.contains(id),
                  let key = item["tag"] as? String, let habit = ExperimentHabit(key: key),
                  let startDay = item["start_day"] as? String, IsoDay.days(startDay) != nil,
                  let targetDays = item["target_days"] as? Int,
                  (PersonalExperiment.minTargetDays...PersonalExperiment.maxTargetDays).contains(targetDays),
                  item["ended_day"] == nil || (item["ended_day"] as? String).flatMap(IsoDay.days) != nil else { continue }
            var mode = ExperimentMode.days
            if let raw = item["mode"] {
                guard let known = (raw as? String).flatMap(ExperimentMode.init(rawValue:)),
                      known == .days || habit.tag?.daily != nil else { continue }
                mode = known
            }
            var goesOn = false
            if let raw = item["goes_on"] {
                guard let known = raw as? Bool else { continue }
                goesOn = known
            }
            let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            seen.insert(id)
            out.append(PersonalExperiment(id: id, habit: habit, title: title, startDay: startDay,
                                          targetDays: targetDays, endedDay: item["ended_day"] as? String, mode: mode, goesOn: goesOn))
        }
        return (ExperimentLog(experiments: out), rawList.count - out.count)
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
            if e.mode != .days { dict["mode"] = e.mode.rawValue }
            // 0.7.0 doesn't know it, and ends the experiment with its planned days.
            if e.goesOn { dict["goes_on"] = true }
            return dict
        }
        let old = log.experiments.allSatisfy { $0.habit.tag.map { !newTags.contains($0) } == true && $0.mode == .days }
        let object: [String: Any] = ["kind": kind, "schema": old ? 1 : 2, "experiments": items]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    public static func read(_ url: URL) -> Contents {
        read(url, reading: { try Data(contentsOf: $0) })
    }

    static func read(_ url: URL, reading: (URL) throws -> Data) -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? reading(url) else { return .unreadable }
        guard let (log, skipped) = parse(data) else { return .damaged(data) }
        return skipped == 0 ? .log(log) : .partly(log, data)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        DayTagFile.damagedCopyURL(for: url, number: number)
    }

    public static func save(_ log: ExperimentLog, to url: URL, was: Contents) throws {
        try save(log, to: url, was: was, reading: { try Data(contentsOf: $0) })
    }

    /// The new list goes into a file beside the old one, is read back from there, and only then takes its place.
    static func save(_ log: ExperimentLog, to url: URL, was: Contents, reading: (URL) throws -> Data) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        let new = stagedURL(for: url), bytes = encode(log)
        try DayTagFile.keeping(was.toKeep, of: url) {
            do {
                try bytes.write(to: new, options: .atomic)
                guard let back = try? reading(new), back == bytes, let read = parse(back), read.log == log, read.skipped == 0,
                      rename(new.path, url.path) == 0 else { throw SaveError.notReadBack }
            } catch {
                try? FileManager.default.removeItem(at: new)
                throw error
            }
        }
    }

    private static func stagedURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".new")
    }

    /// A new list that never took the old one's place, because the app was stopped in the middle of a save. Called where
    /// saves happen, never during one.
    public static func removeStaged(beside url: URL) {
        try? FileManager.default.removeItem(at: stagedURL(for: url))
    }
}
