import Foundation

// MorningCheckIn: a 5-second morning check-in ("How do you feel this morning?") stored locally in
// morning-checkins.json beside ring.db (atomic writes + .damaged preservation), paired with a simple
// local count of how often morning Readiness lined up with how the person felt (docs/SCORES.md
// "Morning check-in"). Never part of a score and never sent with the morning note.
// Pure local wellness logic; no network, no Bluetooth, no score changes, no medical claims.

public enum MorningFeeling: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case low
    case okay
    case good
    case great

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .low: return "Poor"
        case .okay: return "Okay"
        case .good: return "Good"
        case .great: return "Great"
        }
    }

    public var symbol: String {
        switch self {
        case .low: return "battery.25percent"
        case .okay: return "battery.50percent"
        case .good: return "battery.75percent"
        case .great: return "battery.100percent"
        }
    }

    /// The part of Readiness's own scale that goes with the answer: 0 under 70, 1 from 70 to 84, 2 from 85.
    /// Every score belongs to one part only.
    var band: Int {
        switch self {
        case .low: return 0
        case .okay: return 1
        case .good, .great: return 2
        }
    }

    static func band(readiness: Int) -> Int { readiness < 70 ? 0 : readiness < 85 ? 1 : 2 }
}

public struct MorningCheckInLog: Equatable, Sendable {
    public private(set) var days: [String: MorningFeeling]

    public init(days: [String: MorningFeeling] = [:]) {
        self.days = days.filter { IsoDay.days($0.key) != nil }
    }

    public func feeling(on day: String) -> MorningFeeling? {
        days[day]
    }

    public mutating func select(_ feeling: MorningFeeling, on day: String) {
        guard IsoDay.days(day) != nil else { return }
        if days[day] == feeling {
            days[day] = nil // tapping the active pill clears it
        } else {
            days[day] = feeling
        }
    }

    /// Adds the answers of `other` for days without one here, and changes no answer that is here.
    public mutating func add(_ other: MorningCheckInLog) -> AddedEntries { SavedEntries.merge(&days, other.days) }
}

public enum MorningCheckInFile {
    public static let name = "morning-checkins.json"
    public static let kind = "ring-diary-morning-checkins"
    public static let schema = 1
    public static let maxDamagedCopies = 99
    /// Shown above the question when the stored file can't be used.
    public static let damagedNotice = "Your earlier check-ins could not be read by this version of the app. They are "
        + "kept on this iPhone, and new check-ins start a new list."
    public static let someDamagedNotice = "Some of your earlier check-ins could not be read by this version of the app. "
        + "They are kept on this iPhone."

    private struct Envelope: Codable {
        let kind: String
        let schema: Int
        let days: [String: String]
    }

    public enum Contents: Equatable, Sendable {
        case none
        case log(MorningCheckInLog)
        /// The answers that could be read, and the file as it is: the next save would lose the others.
        case partly(MorningCheckInLog, Data)
        case unreadable
        case damaged(Data)

        public var shownLog: MorningCheckInLog? {
            switch self {
            case .none, .damaged: return MorningCheckInLog()
            case .log(let log), .partly(let log, _): return log
            case .unreadable: return nil
            }
        }

        public var isDamaged: Bool {
            if case .damaged = self { return true }
            return false
        }

        /// The bytes to keep in a copy before the file is written again.
        var toKeep: Data? {
            switch self {
            case .damaged(let data), .partly(_, let data): return data
            case .none, .log, .unreadable: return nil
            }
        }

        /// What a card says about the file.
        public var notice: String? {
            switch self {
            case .damaged: return MorningCheckInFile.damagedNotice
            case .partly: return MorningCheckInFile.someDamagedNotice
            case .none, .log, .unreadable: return nil
            }
        }
    }

    public enum SaveError: Error, Equatable {
        case unreadableAtLoad
        case noRoomForCopy
    }

    public static func decode(_ data: Data) -> MorningCheckInLog? { parse(data)?.log }

    /// `skipped`: the answers that could not be read, such as one a newer version added.
    static func parse(_ data: Data) -> (log: MorningCheckInLog, skipped: Int)? {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data),
              env.kind == kind, env.schema == schema else { return nil }
        var out: [String: MorningFeeling] = [:]
        for (day, raw) in env.days {
            if IsoDay.days(day) != nil, let f = MorningFeeling(rawValue: raw) {
                out[day] = f
            }
        }
        return (MorningCheckInLog(days: out), env.days.count - out.count)
    }

    public static func encode(_ log: MorningCheckInLog) -> Data {
        let raw = Dictionary(uniqueKeysWithValues: log.days.map { ($0.key, $0.value.rawValue) })
        let env = Envelope(kind: kind, schema: schema, days: raw)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(env)) ?? Data()
    }

    public static func read(_ url: URL) -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        guard let (log, skipped) = parse(data) else { return .damaged(data) }
        return skipped == 0 ? .log(log) : .partly(log, data)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        let suffix = number <= 1 ? ".damaged" : ".damaged-\(number)"
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
    }

    public static func save(_ log: MorningCheckInLog, to url: URL, was: Contents) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        if let old = was.toKeep { try keepCopy(old, of: url) }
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

public struct CheckInAgreement: Equatable, Sendable {
    public static let minPairedDays = 14

    public let matchedDays: Int
    public let totalPairedDays: Int
    public let summaryLine: String

    public static func evaluate(log: MorningCheckInLog, readinessByDay: [String: Int]) -> CheckInAgreement? {
        var answers = [0, 0, 0], scores = [0, 0, 0], matched = 0
        for (day, feeling) in log.days {
            guard let score = readinessByDay[day] else { continue }
            let band = MorningFeeling.band(readiness: score)
            answers[feeling.band] += 1
            scores[band] += 1
            if feeling.band == band { matched += 1 }
        }
        let total = answers.reduce(0, +)
        guard total >= minPairedDays else { return nil }
        return CheckInAgreement(matchedDays: matched, totalPairedDays: total,
                                summaryLine: summary(matched: matched, answers: answers, scores: scores))
    }

    /// The count, next to what the same answers and scores would give in a random order. It says nothing about
    /// which way they differ: a count of matches doesn't show that.
    private static func summary(matched: Int, answers: [Int], scores: [Int]) -> String {
        let total = answers.reduce(0, +)
        let count = "Your answer matched your Readiness on \(matched) of \(total) mornings"
        if answers.contains(total) { return count + ". Your answers were all in one range, so this can't say more yet. " + bands }
        if scores.contains(total) { return count + ". Your scores were all in one range, so this can't say more yet. " + bands }
        let chance = Double(zip(answers, scores).map { $0 * $1 }.reduce(0, +)) / Double(total)
        return count + ". By chance alone it would be about \(WeekReview.wholeNumber(chance.rounded())). " + bands
    }

    static let bands = "Poor goes with a score under 70, Okay with 70 to 84, Good and Great with 85 and up."
}
