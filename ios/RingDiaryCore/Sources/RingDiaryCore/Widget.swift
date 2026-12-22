import Foundation

// The home screen widget's rules, kept apart from SwiftUI and WidgetKit so they are tested on Linux: the
// snapshot file (`widget.json`) and how it is built, what the widget shows at a given time, the times of
// its timeline entries, its wording, and the link a tap opens. Foundation only.

/// The widget's snapshot file (`widget.json`): the sync facts and today's and yesterday's Readiness and
/// Sleep from the phone's own summary. No insights, notes, steps, vitals, battery, ring name or identifier.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public static let supportedSchema = 1
    public static let kindName = "ring-diary-widget"

    public var schema: Int
    public var kind: String
    /// When the file was written. Not part of `sameContent`.
    public var writtenAt: Date
    /// A ring is chosen on this phone.
    public var ringChosen: Bool
    /// The person's wake time, minutes after midnight (`AutoSyncPolicy.forWake`).
    public var wakeMinute: Int
    /// The start of the last whole sync that stored data.
    public var lastSync: Date?
    /// The last complete full pull (`PhoneSyncLog.lastFullSync`).
    public var lastFullSync: Date?
    /// When this copy of the app stops opening (`AppExpiry`), nil without a profile.
    public var appExpires: Date?
    /// When the night stored for the writing day ended, by the ring's record (`NightOnPhone.end`), or,
    /// when no read worked, that of `previous` (`make`).
    public var nightEnd: Date?
    /// Yesterday's and today's rows by the phone's clock at writing, oldest first, or, when no read
    /// worked, those of `previous` (`make`). A day without a row is left out.
    public var days: [Day]
    /// True while Privacy mode is on in the app (promise P2): then `days` is empty, so the entry holds no
    /// score at all, and the widget draws its placeholder. Nil (left out of the file) otherwise, so an entry
    /// written before this field existed reads the same.
    public var readingsHidden: Bool?

    public struct Day: Codable, Equatable, Sendable {
        /// The ring's wall-clock day, "2026-11-19".
        public var date: String
        public var readiness: Int?
        public var sleep: Int?
        /// Readiness is still calibrating.
        public var calibrating: Bool
        /// 0 to 3, only on today's row and only while calibrating.
        public var calibrationNights: Int?
        /// A night that ended on this day is stored.
        public var night: Bool

        public init(date: String, readiness: Int?, sleep: Int?, calibrating: Bool, calibrationNights: Int?,
                    night: Bool) {
            self.date = date
            self.readiness = readiness
            self.sleep = sleep
            self.calibrating = calibrating
            self.calibrationNights = calibrationNights
            self.night = night
        }

        enum CodingKeys: String, CodingKey {
            case date, readiness, sleep, calibrating, night
            case calibrationNights = "calibration_nights"
        }
    }

    enum CodingKeys: String, CodingKey {
        case schema, kind, days
        case writtenAt = "written_at"
        case ringChosen = "ring_chosen"
        case wakeMinute = "wake_minute"
        case lastSync = "last_sync"
        case lastFullSync = "last_full_sync"
        case appExpires = "app_expires"
        case nightEnd = "night_end"
        case readingsHidden = "readings_hidden"
    }

    /// Every date is cut to whole seconds, as the file holds them, so a snapshot compares equal to the
    /// same snapshot read back from the file.
    init(writtenAt: Date, ringChosen: Bool, wakeMinute: Int, lastSync: Date?, lastFullSync: Date?,
         appExpires: Date?, nightEnd: Date?, days: [Day], readingsHidden: Bool? = nil) {
        self.schema = WidgetSnapshot.supportedSchema
        self.kind = WidgetSnapshot.kindName
        self.writtenAt = WidgetDays.wholeSeconds(writtenAt)
        self.ringChosen = ringChosen
        self.wakeMinute = wakeMinute
        self.lastSync = lastSync.map(WidgetDays.wholeSeconds)
        self.lastFullSync = lastFullSync.map(WidgetDays.wholeSeconds)
        self.appExpires = appExpires.map(WidgetDays.wholeSeconds)
        self.nightEnd = nightEnd.map(WidgetDays.wholeSeconds)
        self.days = days
        self.readingsHidden = readingsHidden == true ? true : nil
    }

    /// Today's and yesterday's rows of the phone's summary, and the sync facts. `read` is false when no
    /// read of the phone's data has worked since launch: then `days` and `nightEnd` come from
    /// `previous` (the entry this install last wrote), so a good list is never replaced by an empty one; without
    /// `previous`, `days` is empty. With `read` true and no summary, `days` is empty: the phone has
    /// nothing. `calibrationNights` is `todayReadinessNights` clamped to 0...3, on today's row only and
    /// only while it calibrates. "Today" and "yesterday" are the days of `now` in `calendar`.
    /// With `readingsHidden` (Privacy mode on, promise P2) `days` is empty and the entry says so.
    public static func make(summary: TodaySummary?, todayReadinessNights: Int?, nightEnd: Date?, read: Bool,
                            ringChosen: Bool, wakeMinute: Int, lastSync: Date?, lastFullSync: Date?,
                            appExpires: Date?, previous: WidgetSnapshot?,
                            now: Date, calendar: Calendar, readingsHidden: Bool = false) -> WidgetSnapshot {
        if readingsHidden {
            return WidgetSnapshot(writtenAt: now, ringChosen: ringChosen, wakeMinute: wakeMinute, lastSync: lastSync,
                                  lastFullSync: lastFullSync, appExpires: appExpires, nightEnd: nil, days: [],
                                  readingsHidden: true)
        }
        let today = WidgetDays.day(of: now, calendar: calendar)
        let yesterday = WidgetDays.dayBefore(today)
        let days: [Day]
        let end: Date?
        if read {
            days = (summary?.days ?? [])
                .filter { $0.date == today || $0.date == yesterday }
                .sorted { $0.date < $1.date }
                .map { d in
                    let nights = d.date == today && d.calibrating
                        ? todayReadinessNights.map { max(0, min($0, 3)) } : nil
                    return Day(date: d.date, readiness: d.readiness, sleep: d.sleep, calibrating: d.calibrating,
                               calibrationNights: nights, night: d.sleepWindow != nil)
                }
            end = nightEnd
        } else {
            days = previous?.days ?? []
            end = previous?.nightEnd
        }
        return WidgetSnapshot(writtenAt: now, ringChosen: ringChosen, wakeMinute: wakeMinute, lastSync: lastSync,
                              lastFullSync: lastFullSync, appExpires: appExpires, nightEnd: end, days: days)
    }

    /// The made-up example: Readiness 81 and Sleep 77 yesterday, 86 and 90 today (calibrating, 2 of 3
    /// nights), a wake time of 07:30, a night that ended at 07:05, the last sync and the last full pull at
    /// 07:31:12, and `appExpires` at 19:05 five days later. The times are wall-clock times on `now`'s day
    /// in `calendar` (the expiry five days after it); `writtenAt` is `now`. Synthetic values only.
    public static func example(now: Date, calendar: Calendar) -> WidgetSnapshot {
        let today = WidgetDays.day(of: now, calendar: calendar)
        let start = calendar.startOfDay(for: now)
        func at(days: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date? {
            guard let day = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
            return calendar.date(bySettingHour: hour, minute: minute, second: second, of: day)
        }
        let synced = at(days: 0, 7, 31, 12)
        return WidgetSnapshot(
            writtenAt: now, ringChosen: true, wakeMinute: 7 * 60 + 30, lastSync: synced, lastFullSync: synced,
            appExpires: at(days: 5, 19, 5, 0), nightEnd: at(days: 0, 7, 5, 0),
            days: [Day(date: WidgetDays.dayBefore(today), readiness: 81, sleep: 77, calibrating: false,
                       calibrationNights: nil, night: true),
                   Day(date: today, readiness: 86, sleep: 90, calibrating: true, calibrationNights: 2, night: true)])
    }

    /// Sorted keys, dates in ISO 8601 UTC with seconds, no spaces: the same bytes for the same content.
    /// A nil value is left out of the file.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// Refuses another kind, no kind or a missing schema (`WidgetSnapshotError.notASnapshot`) and a newer
    /// schema (`.newerFormat`); anything else that does not decode, such as a kind or schema of the wrong
    /// JSON type, is `.unreadable`.
    public static func decode(_ data: Data) throws -> WidgetSnapshot {
        struct Header: Decodable { var schema: Int?; var kind: String? }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else {
            throw WidgetSnapshotError.unreadable
        }
        guard header.kind == kindName, let schema = header.schema else { throw WidgetSnapshotError.notASnapshot }
        guard schema <= supportedSchema else { throw WidgetSnapshotError.newerFormat(schema) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data) else {
            throw WidgetSnapshotError.unreadable
        }
        return snapshot
    }

    /// Equal in every field except `writtenAt`.
    public func sameContent(as other: WidgetSnapshot) -> Bool {
        var mine = self
        mine.writtenAt = other.writtenAt
        return mine == other
    }
}

public enum WidgetSnapshotError: Error, Equatable {
    case notASnapshot
    case newerFormat(Int)
    case unreadable
}

/// The two scores of a widget state, and what its lines say about them.
public struct WidgetScores: Equatable, Sendable {
    public enum Label: Equatable, Sendable { case today, yesterday, example }
    public var label: Label
    /// The day shown ("2026-11-18"), for the tap; nil for `.example`.
    public var day: String?
    public var readiness: Int?
    public var sleep: Int?
    public var calibrating: Bool
    public var calibrationNights: Int?
    public var night: Bool
    /// "07:42" when the last sync was today, otherwise nil.
    public var syncedClock: String?
    /// The wake time, "07:30".
    public var wakeClock: String

    public init(label: Label, day: String?, readiness: Int?, sleep: Int?, calibrating: Bool,
                calibrationNights: Int?, night: Bool, syncedClock: String?, wakeClock: String) {
        self.label = label
        self.day = day
        self.readiness = readiness
        self.sleep = sleep
        self.calibrating = calibrating
        self.calibrationNights = calibrationNights
        self.night = night
        self.syncedClock = syncedClock
        self.wakeClock = wakeClock
    }
}

/// The widget's states.
public enum WidgetState: Equatable, Sendable {
    case openApp
    case noRing
    case scores(WidgetScores)
    case waitingForMorning(wakeClock: String)
    case notInYet
    /// The day of the last sync, "2026-11-16".
    case stale(sinceDay: String)
}

/// The line about the app's expiry, shown under any state.
public enum WidgetExpiry: Equatable, Sendable {
    case soon(Date, daysLeft: Int)
    case expired
}

/// The widget's state at a time, its expiry line, and the dates of its timeline entries.
public enum WidgetDisplay {
    /// The expiry line shows from this many days before the app stops opening, as the line on Today.
    public static let expiryLineDays = 2
    /// How far ahead `entryDates` looks.
    public static let horizon: TimeInterval = 26 * 3600
    /// The shortest gap between two entry dates after the first (`now`).
    public static let minimumEntryGap: TimeInterval = 5 * 60

    /// The first rule that matches decides:
    /// 1. no snapshot, another kind or a newer schema: `.openApp`;
    /// 2. no ring chosen, or no last sync and no days: `.noRing`;
    /// 3. today's row is the one dated today, or the newest row when it is dated later than today (the
    ///    clock went back across midnight);
    /// 4. last night is in by the app's own rule (`AutoSyncPolicy.lastNightSynced` with the stored night
    ///    end): today's scores, both empty without today's row;
    /// 5. before the wake time: yesterday's scores when yesterday's row has Readiness or Sleep, otherwise
    ///    `.waitingForMorning` when the last sync was yesterday or today;
    /// 6. from the wake time on: `.notInYet` when the last sync was yesterday or today;
    /// 7. otherwise `.stale` with the day of the last sync, or `.noRing` when there was none.
    /// Days and times are those of `calendar`.
    public static func state(_ s: WidgetSnapshot?, at t: Date, calendar: Calendar) -> WidgetState {
        guard let s, s.kind == WidgetSnapshot.kindName, s.schema <= WidgetSnapshot.supportedSchema else {
            return .openApp
        }
        guard s.ringChosen, !(s.lastSync == nil && s.days.isEmpty) else { return .noRing }
        let policy = AutoSyncPolicy.forWake(s.wakeMinute, calendar: calendar)
        let wakeClock = AutoSyncPolicy.clock(policy.wakeMinute)
        let today = WidgetDays.day(of: t, calendar: calendar)
        let yesterday = WidgetDays.dayBefore(today)
        let syncDay = s.lastSync.map { WidgetDays.day(of: $0, calendar: calendar) }
        let syncedClock = syncDay == today
            ? s.lastSync.map { RingWording.hourMinute($0, timeZone: calendar.timeZone) } : nil

        func scores(_ label: WidgetScores.Label, _ row: WidgetSnapshot.Day?, day: String) -> WidgetState {
            .scores(WidgetScores(label: label, day: day, readiness: row?.readiness, sleep: row?.sleep,
                                 calibrating: row?.calibrating ?? false, calibrationNights: row?.calibrationNights,
                                 night: row?.night ?? false, syncedClock: syncedClock, wakeClock: wakeClock))
        }

        var todayRow = s.days.first { $0.date == today }
        if let newest = s.days.max(by: { $0.date < $1.date }), newest.date > today { todayRow = newest }

        if policy.lastNightSynced(PhoneSyncLog(lastFullSync: s.lastFullSync), now: t, nightEnd: s.nightEnd) {
            return scores(.today, todayRow, day: todayRow?.date ?? today)
        }
        let syncedRecently = syncDay == today || syncDay == yesterday
        if t < policy.wake(on: t) {
            if let row = s.days.first(where: { $0.date == yesterday }), row.readiness != nil || row.sleep != nil {
                return scores(.yesterday, row, day: yesterday)
            }
            if syncedRecently { return .waitingForMorning(wakeClock: wakeClock) }
        } else if syncedRecently {
            return .notInYet
        }
        guard let syncDay else { return .noRing }
        return .stale(sinceDay: syncDay)
    }

    /// The gallery preview: the example's today, labelled `.example`, with no tap day, no calibration and
    /// no sync time, so it holds only the made-up scores.
    public static func previewState(now: Date, calendar: Calendar) -> WidgetState {
        let example = WidgetSnapshot.example(now: now, calendar: calendar)
        let row = example.days.last
        return .scores(WidgetScores(label: .example, day: nil, readiness: row?.readiness, sleep: row?.sleep,
                                    calibrating: false, calibrationNights: nil, night: row?.night ?? false,
                                    syncedClock: nil, wakeClock: AutoSyncPolicy.clock(example.wakeMinute)))
    }

    /// The expiry line's state at `t` (`AppExpiry.status`): `.soon` with 2 days left or fewer, `.expired`
    /// once the app stops opening, otherwise nil.
    public static func expiry(_ s: WidgetSnapshot?, at t: Date, calendar: Calendar) -> WidgetExpiry? {
        switch AppExpiry.status(expiration: s?.appExpires, now: t, calendar: calendar) {
        case .noProfile:
            return nil
        case .expired:
            return .expired
        case .worksUntil(let date, let daysLeft):
            return daysLeft <= expiryLineDays ? .soon(date, daysLeft: daysLeft) : nil
        }
    }

    /// `now`, then the boundaries that fall after `now` and at most `horizon` after it: every midnight
    /// (the start of each day), every wake time (that of `AutoSyncPolicy.forWake` with the snapshot's wake
    /// minute, as `state` uses it, on each day), the starts of the days on which 2 and 1 days are left
    /// before the app stops opening, and that moment itself. Days and times are those of `calendar`.
    /// Sorted, each time once. A boundary is never dropped for being close to `now`. When two boundaries
    /// are less than `minimumEntryGap` apart, the earlier one is dropped and the later one kept, so the
    /// state after both shows at most `minimumEntryGap` late; this is applied from the last boundary
    /// backwards, so a run of close boundaries keeps a well-spaced set that ends with the last one.
    public static func entryDates(_ s: WidgetSnapshot?, now: Date, calendar: Calendar) -> [Date] {
        let policy = AutoSyncPolicy.forWake(s?.wakeMinute, calendar: calendar)
        let startOfToday = calendar.startOfDay(for: now)
        func dayStart(_ days: Int) -> Date {
            calendar.date(byAdding: .day, value: days, to: startOfToday).map { calendar.startOfDay(for: $0) }
                ?? startOfToday.addingTimeInterval(TimeInterval(days) * 86_400)
        }
        let end = now.addingTimeInterval(horizon)
        // The start and the wake time of today and of each following day that starts by `end` (at most 7
        // more).
        var times: [Date] = []
        for days in 0...7 {
            let start = dayStart(days)
            if start > end { break }
            times += [start, policy.wake(on: start)]
        }
        if let expires = s?.appExpires {
            let expiryDay = calendar.startOfDay(for: expires)
            // These are midnights the loop above also adds; they stay so the list holds them whatever
            // the loop's range.
            for daysLeft in [2, 1] {
                if let day = calendar.date(byAdding: .day, value: -daysLeft, to: expiryDay) {
                    times.append(calendar.startOfDay(for: day))
                }
            }
            times.append(expires)
        }
        return [now] + spaced(Set(times.filter { $0 > now && $0 <= end }).sorted())
    }

    /// `times`, sorted, without each one that comes less than `minimumEntryGap` before the next one kept,
    /// going from the last backwards: the last one is always kept.
    static func spaced(_ times: [Date]) -> [Date] {
        var kept: [Date] = []
        for time in times.reversed() {
            if let next = kept.last, next.timeIntervalSince(time) < minimumEntryGap { continue }
            kept.append(time)
        }
        return kept.reversed()
    }
}

/// The widget's texts, shown and spoken. Wellness wording only, times as `ClockText` shows them.
public enum WidgetWording {
    public static let galleryName = "Readiness and Sleep"
    public static let galleryDescription = "Today's Readiness and Sleep from your ring."
    public static let appName = "Raavu"
    public static let readinessName = "Readiness"
    public static let sleepName = "Sleep"
    /// A missing score, as the app's score ring draws it: an en dash.
    public static let noScore = "\u{2013}"
    static let needsYourMac = "Needs your Mac"

    /// "86", or the en dash for a missing score.
    public static func number(_ score: Int?) -> String {
        score.map(String.init) ?? noScore
    }

    /// "Today", "Yesterday" or "Example".
    public static func header(_ scores: WidgetScores) -> String {
        switch scores.label {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .example: return "Example"
        }
    }

    /// The small size's header: "Needs your Mac" with 1 day left or fewer, or once the app has stopped
    /// opening (`WidgetAccessory.needsYourMac`; the small size has no footer); otherwise the scores' header,
    /// and nil for any other state. A score that is not today's ("Yesterday", "Example") always keeps its own
    /// header, so it is never read as today's; VoiceOver still says the expiry line (`spoken`).
    public static func smallHeader(_ state: WidgetState, _ expiry: WidgetExpiry?) -> String? {
        if case .scores(let scores) = state, scores.label != .today { return header(scores) }
        if WidgetAccessory.needsYourMac(expiry) { return needsYourMac }
        if case .scores(let scores) = state { return header(scores) }
        return nil
    }

    /// The band word: `Wording.band`, or "Calibrating" for a score while Readiness calibrates. A missing
    /// score is "No score yet" either way.
    public static func band(_ score: Int?, calibrating: Bool) -> String {
        if calibrating && score != nil { return "Calibrating" }
        return Wording.band(score).rawValue
    }

    /// The medium size's one footer line, the first that applies: the expiry line; for today, "No sleep
    /// recorded" without a night, then the calibration line while calibrating with a count of nights;
    /// "Synced 07:42" when the last sync was today; for yesterday, when last night syncs. Nil when none
    /// applies.
    public static func footer(_ state: WidgetState, _ expiry: WidgetExpiry?,
                              calendar: Calendar, locale: Locale) -> String? {
        if let expiry { return expiryLine(expiry, calendar: calendar, locale: locale) }
        guard case .scores(let scores) = state else { return nil }
        return scoresLine(scores, calibration: true)
    }

    static func scoresLine(_ scores: WidgetScores, calibration: Bool) -> String? {
        if scores.label == .today && !scores.night { return "No sleep recorded" }
        if calibration, scores.label == .today, scores.calibrating, let nights = scores.calibrationNights {
            return "Calibrating · \(max(0, min(nights, 3))) of 3 nights · Readiness is a rough estimate"
        }
        if let clock = scores.syncedClock { return "Synced " + clock }
        if scores.label == .yesterday { return syncsAfter(scores.wakeClock) }
        return nil
    }

    static func syncsAfter(_ wakeClock: String) -> String {
        "Last night syncs after " + wakeClock
    }

    /// The lines of a state without scores; empty for `.scores`.
    public static func lines(_ state: WidgetState, locale: Locale) -> [String] {
        switch state {
        case .openApp:
            return ["Open Raavu to show your scores here"]
        case .noRing:
            return ["Scores appear here once this phone syncs your ring"]
        case .scores:
            return []
        case .waitingForMorning(let wakeClock):
            return [syncsAfter(wakeClock)]
        case .notInYet:
            return ["Last night isn't in yet", "Tap to load it"]
        case .stale(let day):
            return ["Not synced since " + DashboardWording.longDay(day, locale: locale),
                    "Open Raavu with your ring nearby"]
        }
    }

    /// "Works until " with 2 days left or more, "Stops opening after " with 1 or 0, each followed by
    /// `AppExpiry.when`; "Needs installing again from your Mac" once expired.
    public static func expiryLine(_ expiry: WidgetExpiry, calendar: Calendar, locale: Locale) -> String {
        switch expiry {
        case .expired:
            return "Needs installing again from your Mac"
        case .soon(let date, let daysLeft):
            let when = AppExpiry.when(date, calendar: calendar, locale: locale)
            return daysLeft <= 1 ? "Stops opening after " + when : "Works until " + when
        }
    }

    /// The VoiceOver text for the whole widget, one sentence per part: "Raavu.", then for scores the
    /// header, Readiness, Sleep and the footer line it would show with no expiry, passing over the
    /// calibration line; for any other state its lines; then the expiry line, if any.
    public static func spoken(_ state: WidgetState, _ expiry: WidgetExpiry?,
                              calendar: Calendar, locale: Locale) -> String {
        var parts = [appName]
        if case .scores(let scores) = state {
            parts.append(header(scores))
            parts.append(spokenScore(readinessName, scores.readiness, calibrating: scores.calibrating))
            parts.append(spokenScore(sleepName, scores.sleep, calibrating: false))
            if let line = scoresLine(scores, calibration: false) { parts.append(line) }
        } else {
            parts += lines(state, locale: locale)
        }
        if let expiry { parts.append(expiryLine(expiry, calendar: calendar, locale: locale)) }
        return parts.map { $0 + "." }.joined(separator: " ")
    }

    /// "Readiness 86, good", "Readiness 86, good, calibrating: a rough estimate", "Sleep, no score yet".
    static func spokenScore(_ name: String, _ score: Int?, calibrating: Bool) -> String {
        guard let score else { return name + ", no score yet" }
        let said = "\(name) \(score), " + Wording.band(score).rawValue.lowercased()
        return calibrating ? said + ", calibrating: a rough estimate" : said
    }
}

/// What the app and its widget share: the widget's kind, the snapshot's name, the keychain entry that holds
/// it, and the link for a tap on the widget. The entry sits in the app's own keychain group (its application
/// identifier, which every app has), and the widget joins that group (Config/RingWidget.entitlements), so
/// neither names a group in code.
public enum WidgetShare {
    /// The widget's kind. Never change it: placed widgets look for it.
    public static let widgetKind = "ringdiary.scores"
    /// The snapshot's name: the keychain entry's account, and the name the docs use.
    public static let fileName = "widget.json"
    /// The widget's bundle id is the app's plus this (`RING_BUNDLE_SUFFIX` of the widget's target).
    public static let extensionSuffix = ".widget"
    /// The keychain entry that holds the snapshot: a generic password with this service and account. Never
    /// change them: the widget finds the app's entry by them.
    public static let keychainService = "ringdiary.widget"
    /// The entry of the Simulator's app with pretend rings (a Debug build).
    public static let pretendKeychainService = "ringdiary.widget.pretend"
    public static let keychainAccount = fileName
    /// The app's settings key that says this install has written the keychain entry. An entry can outlive
    /// deleting the app; the app's settings cannot, so the app trusts the entry only after it wrote it.
    public static let writtenKey = "widgetEntryWritten"
    /// How long the widget waits before reading again when the keychain refuses its read because the phone
    /// has not been unlocked since it restarted: 15 minutes.
    public static let lockedRetry: TimeInterval = 15 * 60
    public static let urlScheme = "raavu"
    /// The scheme the widget used before the app was called Raavu. A widget already on the Home Screen keeps
    /// its old link until WidgetKit reloads it, so a tap on it still opens the requested day.
    public static let legacyURLSchemes: Set<String> = ["roshiring"]
    static let todayHost = "today"
    static let dayItem = "day"

    /// What the widget makes of the keychain's answer to its read.
    public enum ReadOutcome: Equatable, Sendable {
        case found, absent, locked
    }

    /// errSecSuccess (0) is found; errSecInteractionNotAllowed (-25308), the phone not unlocked since it
    /// restarted, is locked; anything else (errSecItemNotFound -25300, errSecMissingEntitlement -34018 in an
    /// unsigned build, any other failure) is absent. The codes are written out because RingDiaryCore builds on
    /// Linux, which has no Security module.
    public static func readOutcome(status: Int32) -> ReadOutcome {
        switch status {
        case 0: return .found
        case -25308: return .locked
        default: return .absent
        }
    }

    /// "raavu://today", or "raavu://today?day=2026-11-18" for a day the tile shows. A `day` that
    /// is not a "yyyy-MM-dd" date is left out.
    public static func openURL(day: String?) -> URL {
        var parts = URLComponents()
        parts.scheme = urlScheme
        parts.host = todayHost
        if let day, WidgetDays.isDay(day) { parts.queryItems = [URLQueryItem(name: dayItem, value: day)] }
        return parts.url ?? URL(string: urlScheme + "://" + todayHost)!
    }

    /// Whether `url` is a widget link to Today: the scheme of `openURL` (or a legacy one) and its host, with no path.
    public static func opensToday(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased() else { return false }
        return (scheme == urlScheme || legacyURLSchemes.contains(scheme)) && parts.host == todayHost
            && (parts.path.isEmpty || parts.path == "/")
    }

    /// The day in a widget link when it is one "yyyy-MM-dd" date, otherwise nil.
    public static func requestedDay(_ url: URL) -> String? {
        guard opensToday(url),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let days = items.filter { $0.name == dayItem }
        guard days.count == 1, let day = days[0].value, WidgetDays.isDay(day) else { return nil }
        return day
    }
}

/// Day texts ("2026-11-19") as the widget's rules use them.
enum WidgetDays {
    private static let utc = TimeZone(identifier: "UTC")!

    /// The day of `date` in `calendar`'s time zone (`WallClock.isoMinute`, its first 10 characters).
    static func day(of date: Date, calendar: Calendar) -> String {
        String(WallClock.isoMinute(date, timeZone: calendar.timeZone).prefix(10))
    }

    /// The day before `day`; `day` itself when it is not a day.
    static func dayBefore(_ day: String) -> String {
        guard isDay(day) else { return day }
        return WallClock.withParser("yyyy-MM-dd", utc) { parser in
            guard let date = parser.date(from: day) else { return day }
            return parser.string(from: date.addingTimeInterval(-86_400))
        }
    }

    /// Whether `text` is exactly one real "yyyy-MM-dd" date.
    static func isDay(_ text: String) -> Bool {
        guard text.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return false }
        return WallClock.withParser("yyyy-MM-dd", utc) { parser in
            guard let date = parser.date(from: text) else { return false }
            return parser.string(from: date) == text
        }
    }

    /// `date` cut to whole seconds.
    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}
