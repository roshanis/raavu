import Foundation

/// today.json, written by build_dashboard.py on the Mac each morning (docs/IPHONE.md).
/// Times in it are the Mac's local wall-clock time, without a time zone, as on the dashboard.
public struct TodaySummary: Codable, Equatable, Sendable {
    public static let supportedSchema = 1
    public static let fileName = "today.json"

    public var schema: Int
    public var kind: String
    public var generatedAt: String
    public var day: String
    public var lastSync: String?
    public var battery: Battery
    public var note: Note?
    public var days: [Day]

    /// A summary built on the phone from its own ring data, in the same shape as the Mac's.
    /// Today's summary as the phone builds it from its own ring data (`PhoneRingStore.snapshot`): the days
    /// in order, today's plain note (`noteText`, from `MorningNote.plainText`) when today has a score, and
    /// nil when neither today nor any earlier day has anything to show. `hasToday` says whether today has a
    /// score.
    public static func phone(day: String, midnight: String, lastSync: String?, battery: Int?, days: [Day],
                             noteText: String?) -> (summary: TodaySummary?, hasToday: Bool) {
        let todayRow = days.last { $0.date == day }
        let hasToday = todayRow.map { $0.sleep != nil || $0.readiness != nil || $0.activity != nil } ?? false
        guard hasToday || days.count > 1 else { return (nil, false) }
        let note = Note.phonePlain(day: day, text: noteText, hasScore: hasToday)
        let summary = TodaySummary(generatedAt: lastSync ?? midnight, day: day, lastSync: lastSync,
                                   battery: .init(percent: battery, label: battery.map { "\($0)%" } ?? "\u{2013}"),
                                   note: note, days: days)
        return (summary, hasToday)
    }

    public init(generatedAt: String, day: String, lastSync: String?, battery: Battery, note: Note?, days: [Day]) {
        self.schema = TodaySummary.supportedSchema
        self.kind = "ring-diary-today"
        self.generatedAt = generatedAt
        self.day = day
        self.lastSync = lastSync
        self.battery = battery
        self.note = note
        self.days = days
    }

    public struct Battery: Codable, Equatable, Sendable {
        public var percent: Int?
        public var label: String

        public init(percent: Int?, label: String) {
            self.percent = percent
            self.label = label
        }
    }

    public struct Note: Codable, Equatable, Sendable {
        public var day: String
        public var text: String
        /// "claude" or "plain"
        public var author: String
        public var newerData: Bool

        public init(day: String, text: String, author: String, newerData: Bool) {
            self.day = day
            self.text = text
            self.author = author
            self.newerData = newerData
        }

        enum CodingKeys: String, CodingKey {
            case day, text, author
            case newerData = "newer_data"
        }

        public var writtenByClaude: Bool { author == "claude" }

        /// The author of a plain note the phone wrote from its own ring data.
        public static let phoneAuthor = "phone"
        /// The author of a note Claude worded from this phone's facts (the phone's note ledger). Not
        /// `writtenByClaude`, which means the Mac's note.
        public static let phoneClaudeAuthor = "phone-claude"
        /// The author of a note Apple's on-device model worded on this phone (0.5.x and older). No longer
        /// written since 0.6.0; kept so an older summary still names its author.
        public static let phoneAppleAuthor = "phone-apple"

        /// The note the phone puts on Today from its own ring data: the plain note (`MorningNote.plainText`
        /// in RingKit), with the phone as its author. None on a day with no score, or with no text. Since
        /// 0.6.0 no model words it.
        public static func phonePlain(day: String, text: String?, hasScore: Bool) -> Note? {
            guard hasScore, let text, !text.isEmpty else { return nil }
            return Note(day: day, text: text, author: phoneAuthor, newerData: false)
        }
    }

    public struct Day: Codable, Equatable, Sendable, Identifiable {
        public var date: String
        public var sleep: Int?
        public var readiness: Int?
        public var activity: Int?
        public var calibrating: Bool
        public var steps: Int?
        public var asleepMinutes: Int?
        public var sleepWindow: [String]?
        public var insights: Insights

        public init(date: String, sleep: Int?, readiness: Int?, activity: Int?, calibrating: Bool, steps: Int?,
                    asleepMinutes: Int?, sleepWindow: [String]?, insights: Insights) {
            self.date = date
            self.sleep = sleep
            self.readiness = readiness
            self.activity = activity
            self.calibrating = calibrating
            self.steps = steps
            self.asleepMinutes = asleepMinutes
            self.sleepWindow = sleepWindow
            self.insights = insights
        }

        public var id: String { date }

        enum CodingKeys: String, CodingKey {
            case date, sleep, readiness, activity, calibrating, steps, insights
            case asleepMinutes = "asleep_minutes"
            case sleepWindow = "sleep_window"
        }
    }

    public struct Insights: Codable, Equatable, Sendable {
        public var sleep: String?
        public var readiness: String?
        public var activity: String?

        public init(sleep: String?, readiness: String?, activity: String?) {
            self.sleep = sleep
            self.readiness = readiness
            self.activity = activity
        }
    }

    enum CodingKeys: String, CodingKey {
        case schema, kind, day, battery, note, days
        case generatedAt = "generated_at"
        case lastSync = "last_sync"
    }

    /// The newest day in the file (the Mac writes them oldest first).
    public var latest: Day? { days.last }
}

public enum SummaryError: Error, Equatable, CustomStringConvertible {
    case notASummary
    case newerFormat(Int)
    case unreadable(String)

    public var description: String {
        switch self {
        case .notASummary:
            return "This file isn't a Raavu summary."
        case .newerFormat:
            return "Your Mac wrote a newer kind of summary. The next app refresh will read it."
        case .unreadable:
            return "The summary from your Mac couldn't be read. It will be tried again."
        }
    }
}

public extension TodaySummary {
    /// Decode today.json. Refuses other files and summaries from a newer Mac version.
    static func decode(_ data: Data) throws -> TodaySummary {
        struct Header: Decodable { var schema: Int?; var kind: String? }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: data)
        } catch {
            throw SummaryError.unreadable(String(describing: error))
        }
        guard header.kind == "ring-diary-today", let schema = header.schema else {
            throw SummaryError.notASummary
        }
        guard schema <= supportedSchema else { throw SummaryError.newerFormat(schema) }
        do {
            let summary = try JSONDecoder().decode(TodaySummary.self, from: data)
            for day in summary.days {
                for score in [day.sleep, day.readiness, day.activity].compactMap({ $0 }) {
                    guard (0...100).contains(score) else {
                        throw SummaryError.unreadable("Score outside the supported range")
                    }
                }
            }
            return summary
        } catch let error as SummaryError {
            throw error
        } catch {
            throw SummaryError.unreadable(String(describing: error))
        }
    }
}
