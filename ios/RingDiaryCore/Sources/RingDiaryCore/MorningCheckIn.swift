import Foundation

// MorningCheckIn: a 5-second morning check-in ("How did you feel this morning?") stored locally in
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

/// Whether an answer came before or after Raavu showed that morning's score (`CheckInFirst.order`).
public enum CheckInOrder: String, Sendable {
    case before, after
}

public struct MorningCheckInLog: Equatable, Sendable {
    public private(set) var days: [String: MorningFeeling]
    /// Only for days with an answer. A day that isn't here is not known: every answer from before 0.7.1, for one.
    public private(set) var order: [String: CheckInOrder]

    public init(days: [String: MorningFeeling] = [:], order: [String: CheckInOrder] = [:]) {
        let days = days.filter { IsoDay.days($0.key) != nil }
        self.days = days
        self.order = order.filter { days[$0.key] != nil }
    }

    public func feeling(on day: String) -> MorningFeeling? {
        days[day]
    }

    /// `order` is this tap's own: a changed answer never keeps that of the one before it.
    public mutating func select(_ feeling: MorningFeeling, on day: String, order: CheckInOrder? = nil) {
        guard IsoDay.days(day) != nil else { return }
        if days[day] == feeling {
            days[day] = nil // tapping the active pill clears it
            self.order[day] = nil
        } else {
            days[day] = feeling
            self.order[day] = order
        }
    }

    /// Adds the answers of `other` for days without one here, each with its order, and changes no answer that is here.
    public mutating func add(_ other: MorningCheckInLog) -> AddedEntries {
        for (day, order) in other.order where days[day] == nil { self.order[day] = order }
        return SavedEntries.merge(&days, other.days)
    }
}

public enum MorningCheckInFile {
    public static let name = "morning-checkins.json"
    public static let kind = "ring-diary-morning-checkins"
    public static let schema = 1
    /// Shown above the question when the stored file can't be used.
    public static let damagedNotice = "Your earlier check-ins could not be read by this version of the app. They are "
        + "kept on this iPhone, and new check-ins start a new list."
    public static let someDamagedNotice = "Some of your earlier check-ins could not be read by this version of the app. "
        + "They are kept on this iPhone."

    private struct Envelope: Encodable {
        let kind: String
        let schema: Int
        let days: [String: String]
        /// Left out when no day has one. 0.7.0 reads the answers without it, and saves them without it.
        let order: [String: String]?
    }

    public enum Contents: Equatable, Sendable {
        case none
        case log(MorningCheckInLog)
        /// What could be read, and the file as it is: the next save would lose the rest. `answers`: whether an answer is
        /// missing, and not just whether one came before or after the score.
        case partly(MorningCheckInLog, Data, answers: Bool)
        case unreadable
        case damaged(Data)

        public var shownLog: MorningCheckInLog? {
            switch self {
            case .none, .damaged: return MorningCheckInLog()
            case .log(let log), .partly(let log, _, _): return log
            case .unreadable: return nil
            }
        }

        /// Whether the file, or an answer in it, could not be read.
        public var isDamaged: Bool { notice != nil }

        /// The bytes to keep in a copy before the file is written again.
        var toKeep: Data? {
            switch self {
            case .damaged(let data), .partly(_, let data, _): return data
            case .none, .log, .unreadable: return nil
            }
        }

        /// What a card says about the file.
        public var notice: String? {
            switch self {
            case .damaged: return MorningCheckInFile.damagedNotice
            case .partly(_, _, answers: true): return MorningCheckInFile.someDamagedNotice
            case .none, .log, .partly, .unreadable: return nil
            }
        }
    }

    public enum SaveError: Error, Equatable {
        case unreadableAtLoad
    }

    public static func decode(_ data: Data) -> MorningCheckInLog? { parse(data)?.log }

    /// `skipped`: the answers that could not be read, such as one a newer version added. The others stay.
    static func parse(_ data: Data) -> (log: MorningCheckInLog, skipped: Int)? {
        parts(data).map { ($0.log, $0.skipped) }
    }

    /// `whole`: whether everything in `order` could be read too. What couldn't is not known, and its answer stays.
    private static func parts(_ data: Data) -> (log: MorningCheckInLog, skipped: Int, whole: Bool)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["kind"] as? String == kind, object["schema"] as? Int == schema,
              let raw = object["days"] as? [String: Any] else { return nil }
        var out: [String: MorningFeeling] = [:]
        for (day, value) in raw where IsoDay.days(day) != nil {
            out[day] = (value as? String).flatMap(MorningFeeling.init(rawValue:))
        }
        let rawOrder = object["order"].map { $0 as? [String: Any] } ?? [:]
        let order = (rawOrder ?? [:]).compactMapValues { ($0 as? String).flatMap(CheckInOrder.init(rawValue:)) }
        let log = MorningCheckInLog(days: out, order: order)
        return (log, raw.count - out.count, log.order.count == rawOrder?.count)
    }

    public static func encode(_ log: MorningCheckInLog) -> Data {
        let raw = Dictionary(uniqueKeysWithValues: log.days.map { ($0.key, $0.value.rawValue) })
        let env = Envelope(kind: kind, schema: schema, days: raw, order: log.order.isEmpty ? nil : log.order.mapValues(\.rawValue))
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(env)) ?? Data()
    }

    public static func read(_ url: URL) -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        guard let (log, skipped, whole) = parts(data) else { return .damaged(data) }
        return skipped == 0 && whole ? .log(log) : .partly(log, data, answers: skipped > 0)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        DayTagFile.damagedCopyURL(for: url, number: number)
    }

    public static func save(_ log: MorningCheckInLog, to url: URL, was: Contents) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        try DayTagFile.keeping(was.toKeep, of: url) { try encode(log).write(to: url, options: .atomic) }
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
