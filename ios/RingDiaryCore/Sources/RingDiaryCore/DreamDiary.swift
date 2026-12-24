import Foundation

// The dream diary: "What were you dreaming?" right after waking, answered in writing or with a voice recording.
// Off until turned on in Settings. The dreams are kept in dreams.json beside ring.db, each recording in a file of its
// own next to it. They are part of no score, note, answer, report or export, and Raavu says nothing about what a dream
// means. No network, no Bluetooth.

/// One dream: the morning it belongs to, when it was told, and its words, its recording or both.
public struct Dream: Codable, Equatable, Identifiable, Sendable {
    /// "2026-12-24-071502": the phone's date and time when it was told, with "-2" and so on for a second one in the
    /// same second. A recording's file is named after it.
    public let id: String
    /// The day of the wake-up it belongs to, as the night's own page has it.
    public let day: String
    /// The minute of the phone's day when it was told.
    public let minute: Int
    public var text: String
    public var recorded: Bool

    public init(id: String, day: String, minute: Int, text: String, recorded: Bool) {
        self.id = id
        self.day = day
        self.minute = minute
        self.text = text
        self.recorded = recorded
    }

    var isValid: Bool {
        DreamRecording.isID(id) && IsoDay.days(day) != nil && (0..<1440).contains(minute)
    }
}

public struct DreamLog: Equatable, Sendable {
    public private(set) var dreams: [Dream]

    public init(dreams: [Dream] = []) { self.dreams = dreams }

    public func dreams(on day: String) -> [Dream] {
        dreams.filter { $0.day == day }.sorted { $0.id < $1.id }
    }

    /// The days with a dream, newest first.
    public var days: [String] { Set(dreams.map(\.day)).sorted(by: >) }

    /// An identifier no dream of the log has.
    public func freeID(_ told: DreamDiary.Told) -> String {
        guard dreams.contains(where: { $0.id == told.stamp }) else { return told.stamp }
        var number = 2
        while dreams.contains(where: { $0.id == "\(told.stamp)-\(number)" }) { number += 1 }
        return "\(told.stamp)-\(number)"
    }

    /// Adds a dream with words or a recording; one with neither is left out.
    public mutating func add(_ dream: Dream) {
        var dream = dream
        dream.text = DreamDiary.tidy(dream.text)
        guard dream.isValid, dream.recorded || !dream.text.isEmpty, !dreams.contains(where: { $0.id == dream.id })
        else { return }
        dreams.append(dream)
    }

    /// Changes a dream's words. A written dream can't be emptied this way (Delete does that).
    public mutating func setText(_ text: String, id: String) {
        guard let k = dreams.firstIndex(where: { $0.id == id }) else { return }
        let tidy = DreamDiary.tidy(text)
        guard dreams[k].recorded || !tidy.isEmpty else { return }
        dreams[k].text = tidy
    }

    public mutating func remove(id: String) { dreams.removeAll { $0.id == id } }

    /// The log with every recording in `files` that no dream has: Raavu was closed before the dream was written down,
    /// or dreams.json was damaged. It is shown again on the date in its name, so no recording is ever out of reach.
    public func withLostRecordings(files: [String]) -> DreamLog {
        var log = self
        for id in files.compactMap(DreamRecording.id(file:)).sorted() {
            if let k = log.dreams.firstIndex(where: { $0.id == id }) {
                log.dreams[k].recorded = true
            } else if let told = DreamDiary.Told(stamp: id) {
                log.add(Dream(id: id, day: told.date, minute: told.minute, text: "", recorded: true))
            }
        }
        return log
    }
}

/// The recordings' file names, next to dreams.json.
public enum DreamRecording {
    static let prefix = "dream-"
    static let suffix = ".m4a"
    /// A recording ends by itself after this many seconds.
    public static let longest: TimeInterval = 300
    /// A shorter one is a tap by mistake and isn't kept.
    public static let shortest: TimeInterval = 1

    /// Digits and hyphens only, so an identifier read from a file can never point anywhere else.
    static func isID(_ id: String) -> Bool {
        DreamDiary.Told(stamp: id) != nil
            && id.allSatisfy { $0 == "-" || ("0"..."9").contains($0) } && id.count <= 24
    }

    public static func file(id: String) -> String { prefix + id + suffix }

    static func id(file: String) -> String? {
        guard file.hasPrefix(prefix), file.hasSuffix(suffix) else { return nil }
        let id = String(file.dropFirst(prefix.count).dropLast(suffix.count))
        return isID(id) ? id : nil
    }
}

public enum DreamDiary {
    /// The switches (UserDefaults, this iPhone only). All off when never set.
    public static let enabledKey = "dreams.ask"
    public static let nightKey = "dreams.ask-at-night"
    public static let noticeKey = "dreams.notice"
    /// The day "I don't remember" was tapped for.
    public static let skippedDayKey = "dreams.skipped-day"
    public static let longestText = 5_000

    /// How long before and after the wake-up time the question stands on Today.
    static let minutesBefore = 120
    static let minutesAfter = 240
    /// With "Also at night", from this long before the wake-up time.
    static let nightMinutes = 600

    /// When a dream was told, on the phone's own clock.
    public struct Told: Equatable, Sendable {
        public let date: String
        public let minute: Int
        public let second: Int

        public init(_ now: Date, calendar: Calendar) {
            var g = Calendar(identifier: .gregorian)
            g.timeZone = calendar.timeZone
            let c = g.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
            date = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            second = min(59, c.second ?? 0)
        }

        /// From an identifier: "2026-12-24-071502" or "2026-12-24-071502-2".
        init?(stamp: String) {
            let parts = stamp.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4 || parts.count == 5, parts[3].count == 6, let time = Int(parts[3]), time >= 0,
                  parts.count == 4 || Int(parts[4]) != nil else { return nil }
            date = parts[0...2].joined(separator: "-")
            minute = time / 10_000 * 60 + time / 100 % 100
            second = time % 100
            guard IsoDay.days(date) != nil, time / 10_000 < 24, time / 100 % 100 < 60, second < 60 else { return nil }
        }

        public var stamp: String {
            date + String(format: "-%02d%02d%02d", minute / 60, minute % 60, second)
        }
    }

    /// Minutes since the last wake-up time, 0 to 1439.
    private static func sinceWake(_ minute: Int, _ wakeMinute: Int) -> Int {
        (((minute - wakeMinute) % 1440) + 1440) % 1440
    }

    /// Whether Today asks now: around the wake-up time, or also through the night when that is on. Raavu never opens
    /// or makes a sound by itself; the person has opened it.
    public static func asks(enabled: Bool, atNight: Bool, minute: Int, wakeMinute: Int, skippedDay: String,
                            day: String) -> Bool {
        guard enabled, skippedDay != day else { return false }
        let since = sinceWake(minute, wakeMinute)
        return since <= minutesAfter || since >= 1440 - (atNight ? nightMinutes : minutesBefore)
    }

    /// The day a dream told to Today's question belongs to: at 23:30, before a wake-up at 07:30, that is tomorrow.
    public static func day(_ told: Told, wakeMinute: Int) -> String {
        guard sinceWake(told.minute, wakeMinute) >= 1440 - nightMinutes, told.minute > wakeMinute,
              let days = IsoDay.days(told.date) else { return told.date }
        return IsoDay.iso(days + 1) ?? told.date
    }

    /// Without spaces and empty lines around it, and never longer than the diary keeps.
    static func tidy(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longestText))
    }
}

/// The morning question as a notification. Passive and silent: iOS puts it in the list without lighting the screen
/// or making a sound, so it wakes nobody.
public enum DreamNotice {
    public static let idPrefix = "dream-"
    public static let category = "dream-diary"
    public static let title = "Raavu"
    public static let body = "What were you dreaming?"
    static let ahead = 7

    /// The wake-up times of the next days, without the days in `done`.
    public static func dates(now: Date, wakeMinute: Int, done: Set<String>, calendar: Calendar) -> [Date] {
        var g = Calendar(identifier: .gregorian)
        g.timeZone = calendar.timeZone
        let today = g.startOfDay(for: now)
        return (0..<ahead).compactMap { offset in
            guard let day = g.date(byAdding: .day, value: offset, to: today),
                  let fire = g.date(bySettingHour: wakeMinute / 60 % 24, minute: wakeMinute % 60, second: 0, of: day),
                  fire > now, !done.contains(DreamDiary.Told(fire, calendar: calendar).date) else { return nil }
            return fire
        }
    }

    public static func id(_ date: Date, calendar: Calendar) -> String {
        idPrefix + DreamDiary.Told(date, calendar: calendar).date
    }
}

public enum DreamWording {
    public static let title = "Dream diary"
    public static let question = "What were you dreaming?"
    public static let write = "Write it down"
    public static let record = "Record it"
    public static let stop = "Stop and save"
    public static let forgot = "I don't remember"
    public static let another = "Add another"
    public static let open = "Open the diary"
    public static let add = "Add a dream"
    public static let placeholder = "Anything you remember"
    public static let recording = "Recording"
    public static let voice = "Voice recording"
    public static let play = "Play"
    public static let stopPlaying = "Stop"
    public static let edit = "Edit"
    public static let addWords = "Add words"
    public static let delete = "Delete"
    public static let deleteTitle = "Delete this dream?"
    public static let deleteNote = "Its words and its recording are deleted from this iPhone. It can't be undone."
    public static let empty = "No dreams yet. Turn on \"\(switchTitle)\" in Ring tab > Settings, or add one here."
    public static let kept = "Your dreams stay on this iPhone. They are part of no score, and Raavu doesn't interpret them."

    public static let switchTitle = "Ask about dreams"
    public static let switchNote = "Around your wake-up time, Today asks what you were dreaming. You write it down or record your voice. Both stay on this iPhone."
    public static let noticeSwitch = "Morning notification"
    public static let noticeNote = "Comes at your wake-up time, without a sound and without lighting the screen."
    public static let nightSwitch = "Also at night"
    public static let nightNote = "Today asks too when you open Raavu in the night. Raavu never wakes you for it."

    public static let damaged = "Your earlier dreams could not be read by this version of the app. They are kept on this iPhone, and new ones start a new list."
    public static let unreadable = "Your dreams could not be read just now."
    public static let saveFailed = "That could not be saved. Try again."
    public static let deleteFailed = "That could not be deleted. Try again."
    public static let noMicrophone = "Raavu may not use the microphone. Turn it on in iPhone Settings > Apps > Raavu > Microphone, or write the dream down."
    public static let recordFailed = "The recording could not start. Try again, or write the dream down."
    public static let playFailed = "This recording can't be played."
    public static let sampleRecording = "Sample mode doesn't record."

    /// Under the question once a dream is saved for the morning.
    public static func saved(_ count: Int) -> String { count == 1 ? "1 dream saved" : "\(count) dreams saved" }

    /// The night beside its dreams: "Asleep for 7 h 12 min". Nil without a night.
    public static func night(asleepMinutes: Int?) -> String? {
        Wording.duration(minutes: asleepMinutes).map { "Asleep for \($0)" }
    }

    /// "0:42".
    public static func length(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return "\(whole / 60):\(whole % 60 < 10 ? "0" : "")\(whole % 60)"
    }
}

/// dreams.json: written whole at each change, and a file that can't be read is kept (`MorningCheckInFile`'s rules).
public enum DreamFile {
    public static let name = "dreams.json"
    static let kind = "ring-diary-dreams"
    static let schema = 1
    static let maxDamagedCopies = 99

    private struct Envelope: Codable {
        let kind: String
        let schema: Int
        let dreams: [Dream]
    }

    public enum Contents: Equatable, Sendable {
        case none
        case log(DreamLog)
        case unreadable
        case damaged(Data)

        public var shownLog: DreamLog? {
            switch self {
            case .none, .damaged: return DreamLog()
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

    /// Nil when any part is not what this version writes: a dream that would be dropped counts as a damaged file,
    /// so its words stay in the copy.
    public static func decode(_ data: Data) -> DreamLog? {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data), env.kind == kind, env.schema == schema,
              env.dreams.allSatisfy(\.isValid), Set(env.dreams.map(\.id)).count == env.dreams.count else { return nil }
        return DreamLog(dreams: env.dreams)
    }

    public static func encode(_ log: DreamLog) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Envelope(kind: kind, schema: schema, dreams: log.dreams))
    }

    public static func read(_ url: URL) -> Contents {
        switch FilePresence.of(url.path) {
        case .absent: return .none
        case .unknown: return .unreadable
        case .present: break
        }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        return decode(data).map { .log($0) } ?? .damaged(data)
    }

    public static func save(_ log: DreamLog, to url: URL, was: Contents) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        if case .damaged(let old) = was { try keepCopy(old, of: url) }
        try encode(log).write(to: url, options: .atomic)
    }

    static func keepCopy(_ bytes: Data, of url: URL) throws {
        for number in 1...maxDamagedCopies {
            let suffix = number == 1 ? ".damaged" : ".damaged-\(number)"
            let copy = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
            guard FileManager.default.fileExists(atPath: copy.path) else {
                try bytes.write(to: copy, options: .atomic)
                return
            }
            if (try? Data(contentsOf: copy)) == bytes { return }
        }
        throw SaveError.noRoomForCopy
    }
}
