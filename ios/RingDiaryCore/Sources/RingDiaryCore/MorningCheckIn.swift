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

    /// Whether a morning Readiness score falls in the matching subjective band.
    public func aligns(with readiness: Int) -> Bool {
        switch self {
        case .low: return readiness < 75
        case .okay: return (65...84).contains(readiness)
        case .good: return readiness >= 75
        case .great: return readiness >= 80
        }
    }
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
}

public enum MorningCheckInFile {
    public static let name = "morning-checkins.json"
    public static let kind = "ring-diary-morning-checkins"
    public static let schema = 1
    public static let maxDamagedCopies = 99
    /// Shown above the question when the stored file can't be used.
    public static let damagedNotice = "Your earlier check-ins could not be read by this version of the app. They are "
        + "kept on this iPhone, and new check-ins start a new list."

    private struct Envelope: Codable {
        let kind: String
        let schema: Int
        let days: [String: String]
    }

    public enum Contents: Equatable, Sendable {
        case none
        case log(MorningCheckInLog)
        case unreadable
        case damaged(Data)

        public var shownLog: MorningCheckInLog? {
            switch self {
            case .none, .damaged: return MorningCheckInLog()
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

    public static func decode(_ data: Data) -> MorningCheckInLog? {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data),
              env.kind == kind, env.schema == schema else { return nil }
        var out: [String: MorningFeeling] = [:]
        for (day, raw) in env.days {
            if IsoDay.days(day) != nil, let f = MorningFeeling(rawValue: raw) {
                out[day] = f
            }
        }
        return MorningCheckInLog(days: out)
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
        guard let log = decode(data) else { return .damaged(data) }
        return .log(log)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        let suffix = number <= 1 ? ".damaged" : ".damaged-\(number)"
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
    }

    public static func save(_ log: MorningCheckInLog, to url: URL, was: Contents) throws {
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

public struct CheckInAgreement: Equatable, Sendable {
    public static let minPairedDays = 14

    public let matchedDays: Int
    public let totalPairedDays: Int
    public let summaryLine: String

    public static func evaluate(log: MorningCheckInLog, readinessByDay: [String: Int]) -> CheckInAgreement? {
        var matched = 0
        var total = 0
        for (day, feeling) in log.days {
            guard let score = readinessByDay[day] else { continue }
            total += 1
            if feeling.aligns(with: score) { matched += 1 }
        }
        guard total >= minPairedDays else { return nil }
        return CheckInAgreement(
            matchedDays: matched,
            totalPairedDays: total,
            summaryLine: "Your Readiness lined up with how you felt on \(matched) of \(total) mornings."
        )
    }
}
