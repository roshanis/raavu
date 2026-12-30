import Foundation

// DailyTags: the Daily tags card on Today. The person taps, for a day, which of a fixed list of things
// happened, or "Nothing to tag"; the entries are kept in day-tags.json next to ring.db (`DayTagFile`).
// Once there are enough of them, the card puts the nights after the days a tag was tapped next to the
// nights after the other days that have an entry, among the nights of the last 30 days (`TagComparison`):
// time in bed and resting heart rate, each with both averages and both counts. A difference is called
// longer, shorter, higher or lower only when it is at least what the other nights' own spread allows; a
// smaller one is "about the same" under a floor and "not clearly" longer (shorter, higher, lower) from the
// floor up. It compares; it does not show what a tag does. It is not part of any score, it changes no
// score, and the Mac's dashboard does not show it. Rules in docs/SCORES.md "Daily tags".

/// The tags on the card, in the card's order.
public enum TagKind: String, CaseIterable, Sendable {
    case lateMeal = "late_meal"
    case lateCaffeine = "late_caffeine"
    case alcohol = "alcohol"
    case workout = "workout"
    case morningWalk = "morning_walk"
    case morningSunlight = "morning_sunlight"
    case magnesium = "magnesium"
    case coldShower = "cold_shower"
    case travel = "travel"
    case highStress = "high_stress"
    case restDay = "rest_day"
    case lateScreen = "late_screen"
    case eveningWalk = "evening_walk"
    case readingBeforeBed = "reading_before_bed"
    case eveningMeditation = "evening_meditation"

    public var label: String {
        switch self {
        case .lateMeal: return "Late meal"
        case .lateCaffeine: return "Late caffeine"
        case .alcohol: return "Alcohol"
        case .workout: return "Workout"
        case .morningWalk: return "Morning walk"
        case .morningSunlight: return "Morning sunlight"
        case .magnesium: return "Magnesium"
        case .coldShower: return "Cold shower"
        case .travel: return "Travel"
        case .highStress: return "High stress"
        case .restDay: return "Rest day"
        case .lateScreen: return "Late screen"
        case .eveningWalk: return "Evening walk"
        case .readingBeforeBed: return "Reading before bed"
        case .eveningMeditation: return "Evening meditation"
        }
    }

    /// The SF Symbol shown before the label.
    public var symbol: String {
        switch self {
        case .lateMeal: return "fork.knife"
        case .lateCaffeine: return "cup.and.saucer"
        case .alcohol: return "wineglass"
        case .workout: return "figure.run"
        case .morningWalk: return "figure.walk"
        case .morningSunlight: return "sun.max"
        case .magnesium: return "pills"
        case .coldShower: return "snowflake"
        case .travel: return "airplane"
        case .highStress: return "bolt"
        case .restDay: return "leaf"
        case .lateScreen: return "iphone"
        case .eveningWalk: return "sunset"
        case .readingBeforeBed: return "book"
        case .eveningMeditation: return "figure.mind.and.body"
        }
    }
}

/// What was tapped for each day, as the ids in day-tags.json: a day ("2026-11-19") and its tags in the
/// order tapped, or `nothing`. An answer about a tag's amount is an id of its own, "alcohol:2" (`TagAnswer`). An id this
/// build does not know (from another version of the app) is kept as it is, whatever is tapped on that day, so a changed
/// tag list never loses a day.
public struct DayTagLog: Equatable, Sendable {
    /// "Nothing to tag": the day was looked at and none of the card's tags happened.
    public static let nothing = "nothing"
    public static let nothingLabel = "Nothing to tag"

    /// Every day with an entry; a day with no entry is not in it.
    public private(set) var days: [String: [String]]

    public init(days: [String: [String]] = [:]) {
        self.days = days.filter { !$0.value.isEmpty }
    }

    /// The known tags tapped for `day`.
    public func tags(on day: String) -> Set<TagKind> {
        Set((days[day] ?? []).compactMap(TagKind.init(rawValue:)))
    }

    /// The ids for `day` that this build does not know, in their order.
    public func unknownIDs(on day: String) -> [String] {
        (days[day] ?? []).filter { $0 != Self.nothing && TagKind(rawValue: $0) == nil && Self.isEntry($0) }
    }

    /// What was tapped for `day`, by name, in the card's order: "Nothing to tag" too, and ids this build does not know as
    /// they are. For the file of all days.
    public func names(on day: String) -> [String] {
        (isNothing(on: day) ? [Self.nothingLabel] : [])
            + TagKind.allCases.filter { tags(on: day).contains($0) }.map(\.label) + unknownIDs(on: day)
    }

    public func isNothing(on day: String) -> Bool {
        days[day]?.contains(Self.nothing) ?? false
    }

    /// Whether `day` has an entry: a tag, "Nothing to tag", or an id this build does not know. An answer about one tag
    /// alone (`TagAnswer`) is none.
    public func hasEntry(_ day: String) -> Bool {
        (days[day] ?? []).contains(where: Self.isEntry)
    }

    /// Taps `tag` on or off for `day`. Tapping a tag ends "Nothing to tag" for that day, and what was said about its
    /// amount.
    public mutating func toggle(_ tag: TagKind, on day: String) {
        let was = days[day] ?? []
        var ids = was.filter { $0 != Self.nothing && $0 != tag.rawValue && !Self.answerIDs(for: tag).contains($0) }
        if !was.contains(tag.rawValue) { ids.append(tag.rawValue) }
        tapped(ids, on: day)
    }

    /// Taps "Nothing to tag" on or off for `day`. On, it ends the day's tags from the card's list, and what was said about
    /// them. Off, a "No" that was said beside it stays. Ids this build does not know are kept either way.
    public mutating func toggleNothing(on day: String) {
        let unknown = unknownIDs(on: day)
        let said = TagKind.allCases.compactMap { Self.answerID(.no, for: $0) }.filter { days[day]?.contains($0) == true }
        tapped(unknown + (isNothing(on: day) ? said : [Self.nothing]), on: day)
    }

    /// Adds the days of `other` that have nothing here, and changes no day that has.
    public mutating func add(_ other: DayTagLog) -> AddedEntries { SavedEntries.merge(&days, other.days) }

    /// What a tap on the card's tags leaves of a day. The four new in 0.7.1 were there too, and the day says so (`offers`).
    mutating func tapped(_ ids: [String], on day: String) {
        let own = ids.filter { $0 != Self.newTagsShown }
        setIDs(own.isEmpty ? [] : own + [Self.newTagsShown], on: day)
    }

    /// The day as given, without adding that mark: for Undo, and for an answer about one tag.
    mutating func setIDs(_ ids: [String], on day: String) {
        days[day] = ids.isEmpty ? nil : ids
    }
}

/// Undo on the Daily tags card: one day as it was before a tap. It holds only while that day is as the tap left it, so
/// what a restored backup brought back since is never undone.
public struct DayTagUndo: Equatable, Sendable {
    let day: String
    private let before: [String], after: [String]

    public init(day: String, before: DayTagLog, after: DayTagLog) {
        self.day = day
        self.before = before.days[day] ?? []
        self.after = after.days[day] ?? []
    }

    public func holds(in log: DayTagLog) -> Bool { log.days[day] ?? [] == after }

    /// Every other day stays, and so does this one once it has changed again.
    public func apply(to log: inout DayTagLog) {
        if holds(in: log) { log.setIDs(before, on: day) }
    }
}

/// day-tags.json: `{"days": {"2026-12-27": ["alcohol", "alcohol:2", "new_tags_shown"]}, "kind": "ring-diary-tags",
/// "schema": 1}`, in the folder ring.db is in. Written whole, in one step, after each tap. A file that could not be read is never
/// written over. One that is damaged, in whole or in one day, or written by a newer build, is kept in a copy before the
/// next save, and a copy is never written over.
public enum DayTagFile {
    public static let name = "day-tags.json"
    public static let kind = "ring-diary-tags"
    public static let schema = 1
    /// The most copies of damaged files kept: day-tags.json.damaged, then .damaged-2 up to .damaged-99.
    public static let maxDamagedCopies = 99

    public enum Contents: Equatable, Sendable {
        /// No file yet: nothing was ever tapped.
        case none
        case log(DayTagLog)
        /// The days that could be read, and the file as it is: the next save would lose the others.
        case partly(DayTagLog, Data)
        /// The file is there but reading it failed. `save` throws and writes nothing; read again later.
        case unreadable
        /// The file was read but is not a day-tags file this build can read (damaged, or written by a
        /// newer build): the bytes as read. The card says so, and the next `save` keeps them in a copy first.
        case damaged(Data)

        /// The tags to show and change: none for no file or a damaged one; nil when the file could not
        /// be read, so nothing can be changed.
        public var shownLog: DayTagLog? {
            switch self {
            case .none, .damaged: return DayTagLog()
            case .log(let log), .partly(let log, _): return log
            case .unreadable: return nil
            }
        }

        /// Whether the file, or a day in it, was damaged or written by a newer build.
        public var isDamaged: Bool { toKeep != nil }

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
            case .damaged: return TagComparison.damagedNotice
            case .partly: return TagComparison.someDamagedNotice
            case .none, .log, .unreadable: return nil
            }
        }
    }

    public enum SaveError: Error, Equatable {
        /// What was read was `.unreadable`: that file may still be good, so it is not written over.
        case unreadableAtLoad
        /// A damaged file's bytes had to be kept, and every copy name up to `maxDamagedCopies` is taken: nothing
        /// is written. The check-ins' and experiments' files throw it too.
        case noRoomForCopy
    }

    /// The log in `data`, or nil when it is not a day-tags file this build can read. Entries that are not
    /// a day with a list of ids are left out; repeated ids count once.
    public static func decode(_ data: Data) -> DayTagLog? { parse(data)?.log }

    /// `skipped`: the days that could not be read as they were written, in whole or in one id.
    static func parse(_ data: Data) -> (log: DayTagLog, skipped: Int)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["kind"] as? String == kind,
              let version = object["schema"] as? Int, version == schema,
              let raw = object["days"] as? [String: Any] else { return nil }
        var days: [String: [String]] = [:], skipped = 0
        for (day, value) in raw {
            guard IsoDay.days(day) != nil, let list = value as? [Any] else {
                skipped += 1
                continue
            }
            var ids: [String] = []
            for case let id as String in list where !id.isEmpty && !ids.contains(id) { ids.append(id) }
            if !ids.isEmpty { days[day] = ids }
            if !list.allSatisfy({ ($0 as? String)?.isEmpty == false }) { skipped += 1 }
        }
        return (DayTagLog(days: days), skipped)
    }

    public static func encode(_ log: DayTagLog) -> Data {
        let object: [String: Any] = ["kind": kind, "schema": schema, "days": log.days]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    public static func read(_ url: URL) -> Contents {
        read(url, reading: { try Data(contentsOf: $0) })
    }

    /// `read(_:)` with the read itself passed in, so a test can make it fail.
    static func read(_ url: URL, reading: (URL) throws -> Data) -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? reading(url) else { return .unreadable }
        guard let (log, skipped) = parse(data) else { return .damaged(data) }
        return skipped == 0 ? .log(log) : .partly(log, data)
    }

    /// Copy `number` of a damaged file, next to it: the file's own name with ".damaged" added for the first,
    /// then ".damaged-2", ".damaged-3" and so on.
    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        let suffix = number <= 1 ? ".damaged" : ".damaged-\(number)"
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
    }

    /// Writes `log` to `url` in one step. `was` is what `read` gave for that file. Throws
    /// `SaveError.unreadableAtLoad`, before touching anything, when it was `.unreadable`. After `.damaged` or `.partly` it
    /// first keeps the bytes read (`keeping`); when that fails it throws and writes nothing. Any other
    /// failure to write throws.
    public static func save(_ log: DayTagLog, to url: URL, was: Contents) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        try keeping(was.toKeep, of: url) { try encode(log).write(to: url, options: .atomic) }
    }

    /// Runs `write`, which puts a new file at `url`, once `old`, the bytes of the damaged one there, are in a copy. When
    /// `write` fails and the damaged file is still there, that copy goes again: the next try makes it anew.
    static func keeping(_ old: Data?, of url: URL, write: () throws -> Void) throws {
        let copy = try old.flatMap { try keepCopy($0, of: url) }
        do { try write() } catch {
            if let copy, (try? Data(contentsOf: url)) == old { try? FileManager.default.removeItem(at: copy) }
            throw error
        }
    }

    /// Keeps `bytes` in the first copy name of `url` not yet used (`damagedCopyURL(for:number:)`), so an earlier copy is
    /// never written over, and returns it. Each time a file is damaged gets its own copy, also with bytes that an earlier
    /// one holds, as `SavedEntries.damage` goes by them. Nil when the file is seen to have been written since and a copy holds them.
    /// Throws `SaveError.noRoomForCopy` when every name up to `maxDamagedCopies` is taken, and any failure to write the copy.
    private static func keepCopy(_ bytes: Data, of url: URL) throws -> URL? {
        let copies = damagedCopies(of: url)
        if let now = try? Data(contentsOf: url), now != bytes, copies.contains(where: { (try? Data(contentsOf: $0)) == bytes }) { return nil }
        guard copies.count < maxDamagedCopies else { throw SaveError.noRoomForCopy }
        let copy = damagedCopyURL(for: url, number: copies.count + 1)
        try bytes.write(to: copy, options: .atomic)
        return copy
    }

    /// The copies kept of `url`, the oldest first.
    static func damagedCopies(of url: URL) -> [URL] {
        (1...maxDamagedCopies).map { damagedCopyURL(for: url, number: $0) }.prefix { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// The nights after the days a tag was tapped, next to the nights after the other days with an entry.
public enum TagComparison {
    /// Nights needed after days with the tag, and after the other days with an entry.
    public static let minTagged = 7
    public static let minOther = 14
    /// Only the nights of the last 30 days are compared: the trend days the card is given
    /// (`DashboardDay.defaultDays` in RingKit; tests/test_daily_tags_docs.py checks that the two agree).
    public static let windowDays = 30
    /// The allowance for chance: larger than the weekly summary's 2, because the card makes many
    /// comparisons at once (up to two for each of the 15 tags).
    public static let noiseFactor = 3.5
    /// The smallest difference not called "about the same": 20 minutes in bed, 2 bpm.
    public static let inBedFloor = 20
    public static let restingHRFloor = 2
    /// Nights shorter or longer than this are left out, as Sleep debt leaves them out (a ring taken off
    /// early, a nap read as a night).
    public static let nightMinutes = 180...960

    /// The night that ended on `day` ("2026-11-20"): its length, start to end of the sleep record with
    /// awake minutes inside it (Sleep debt's night; nil when the day has no sleep record), and the resting
    /// heart rate.
    public struct Night: Equatable, Sendable {
        public var day: String
        public var inBedMinutes: Int?
        public var restingHR: Double?

        public init(day: String, inBedMinutes: Int?, restingHR: Double?) {
            self.day = day
            self.inBedMinutes = inBedMinutes
            self.restingHR = restingHR
        }
    }

    public enum Measure: CaseIterable, Sendable {
        case inBed, restingHR
    }

    public enum Direction: Equatable, Sendable {
        /// The two averages differ by less than the floor (20 minutes, 2 bpm).
        case aboutTheSame
        /// They differ by at least the floor but by less than the limit: "not clearly" longer, shorter,
        /// higher or lower, as the other nights vary enough for a gap that size to come by chance.
        case notClear
        /// They differ by at least the limit.
        case higher, lower
    }

    public struct Comparison: Equatable, Sendable {
        public var measure: Measure
        /// The two averages as shown: whole minutes in bed, whole bpm.
        public var tagged: Int
        public var other: Int
        public var taggedNights: Int
        public var otherNights: Int
        /// The smallest difference called longer, shorter, higher or lower for these nights.
        public var limit: Int
        /// `.notClear` too when the difference reaches the limit but `dayType` doesn't hold.
        public var direction: Direction
        /// Set for a difference that reaches the limit, and always when the nights can't be compared fairly.
        public var dayType: DayTypeCheck? = nil
    }

    public struct Row: Equatable, Sendable {
        public var tag: TagKind
        /// Time in bed, then resting heart rate: each one only with enough nights.
        public var comparisons: [Comparison]
    }

    /// One day with an entry and the night after it.
    struct Pair {
        var tags: Set<TagKind>
        var inBed: DayTypeCheck.Reading
        var restingHR: DayTypeCheck.Reading?
    }

    /// The day the card's taps go to on the page for `page`, and a line saying so when that is not the
    /// page's own day. On today's page from midnight to the wake-up time (`minuteOfDay` before `wakeMinute`)
    /// it is yesterday, as the widget shows yesterday then: an evening's tags tapped after midnight go on
    /// that evening, and the night after it is the one being slept.
    public static func tagDay(page: String, today: String, minuteOfDay: Int,
                              wakeMinute: Int) -> (day: String, note: String?) {
        guard page == today, minuteOfDay < wakeMinute, let t = IsoDay.days(today),
              let yesterday = IsoDay.iso(t - 1) else { return (page, nil) }
        return (yesterday, "Until \(AutoSyncPolicy.clock(wakeMinute)), your wake-up time, this card is for yesterday.")
    }

    /// The day numbers of the nights compared: those that ended in the `windowDays` days up to `today`, the
    /// one that ended today only once last night is in (`lastNightIn`: a complete full pull today after the
    /// wake-up time or after the end of the stored night, the rule the widget uses). A full pull in the night
    /// or during a lie-in can count a night that is cut short; it is compared as it is until a later sync
    /// reads it again.
    static func nightDays(today: String, lastNightIn: Bool) -> ClosedRange<Int>? {
        guard let t = IsoDay.days(today) else { return nil }
        return (t - windowDays + 1)...(lastNightIn ? t : t - 1)
    }

    /// Each day with an entry, with the night that ended the next calendar day, when that night is one of
    /// those compared (`nightDays`) and has a sleep record of a usable length (`nightMinutes`). A day whose
    /// next day has no such night is left out: it is never paired with a later night, and a day with no
    /// sleep record is not a night, whatever resting heart rate it has (without a record that is the lowest
    /// reading from 00:00 to 07:00, perhaps awake).
    static func pairs(log: DayTagLog, nights: [Night], today: String, lastNightIn: Bool) -> [Pair] {
        guard let window = nightDays(today: today, lastNightIn: lastNightIn) else { return [] }
        var byDay: [Int: Night] = [:]
        for n in nights {
            if let d = IsoDay.days(n.day), window.contains(d) { byDay[d] = n }
        }
        var out: [Pair] = []
        for day in log.days.keys.sorted() where log.hasEntry(day) {
            guard let d = IsoDay.days(day), let night = byDay[d + 1], let minutes = night.inBedMinutes,
                  nightMinutes.contains(minutes) else { continue }
            let weekend = StepPaceComparison.isWeekend(night.day)
            out.append(Pair(tags: log.tags(on: day), inBed: .init(value: Double(minutes), weekend: weekend),
                            restingHR: night.restingHR.flatMap { $0 > 0 ? .init(value: $0, weekend: weekend) : nil }))
        }
        return out
    }

    /// For each tag, in the card's order, that has at least one comparison with enough nights: time in bed,
    /// then resting heart rate, each only when it has enough nights of its own.
    public static func rows(log: DayTagLog, nights: [Night], today: String, lastNightIn: Bool) -> [Row] {
        let all = pairs(log: log, nights: nights, today: today, lastNightIn: lastNightIn)
        return TagKind.allCases.compactMap { tag in
            let with = all.filter { $0.tags.contains(tag) }
            guard with.count >= minTagged else { return nil }
            let since = log.offering(tag)
            let without = (since == log ? all : pairs(log: since, nights: nights, today: today, lastNightIn: lastNightIn))
                .filter { !$0.tags.contains(tag) }
            let comparisons = [
                compareAlike(.inBed, tagged: with.map(\.inBed), other: without.map(\.inBed)),
                compareAlike(.restingHR, tagged: with.compactMap(\.restingHR), other: without.compactMap(\.restingHR)),
            ].compactMap { $0 }
            return comparisons.isEmpty ? nil : Row(tag: tag, comparisons: comparisons)
        }
    }

    /// `compare`, but only between nights that can be compared fairly, and a difference named clearly has to hold
    /// between like days (`DayTypeCheck`).
    static func compareAlike(_ measure: Measure, tagged: [DayTypeCheck.Reading], other: [DayTypeCheck.Reading]) -> Comparison? {
        guard var c = compare(measure, tagged: tagged.map(\.value), other: other.map(\.value)) else { return nil }
        let check = DayTypeCheck.of(difference: Double(c.tagged - c.other), tagged: tagged, other: other,
                                    floor: gapFloor(measure), noiseFactor: noiseFactor)
        // A small difference is said too when like days clearly turn it round.
        guard c.direction == .higher || c.direction == .lower || !check.canCompare || check.verdict == .reversed else { return c }
        c.dayType = check
        if check.verdict != .holds { c.direction = .notClear }
        return c
    }

    /// The comparison of two sets of nights, or nil with fewer than `minTagged` or `minOther`.
    static func compare(_ measure: Measure, tagged: [Double], other: [Double]) -> Comparison? {
        guard tagged.count >= minTagged, other.count >= minOther else { return nil }
        let a = WeekReview.wholeNumber(WeekReview.mean(tagged).rounded())
        let b = WeekReview.wholeNumber(WeekReview.mean(other).rounded())
        let lim = limit(measure, other: other, taggedCount: tagged.count)
        let gap = abs(a - b)
        let direction: Direction = gap < gapFloor(measure) ? .aboutTheSame
            : gap < lim ? .notClear
            : a > b ? .higher : .lower
        return Comparison(measure: measure, tagged: a, other: b, taggedNights: tagged.count,
                          otherNights: other.count, limit: lim, direction: direction)
    }

    /// The floor for `measure`: 20 minutes in bed, 2 bpm.
    static func gapFloor(_ measure: Measure) -> Int {
        measure == .inBed ? inBedFloor : restingHRFloor
    }

    /// The weekly summary's allowance with `noiseFactor`: the larger of the floor and
    /// noiseFactor x the sample standard deviation of the other nights x sqrt(1/tagged + 1/other), rounded up.
    public static func limit(_ measure: Measure, other: [Double], taggedCount: Int) -> Int {
        let least = gapFloor(measure)
        guard taggedCount > 0, !other.isEmpty else { return least }
        let noise = noiseFactor * WeekReview.sampleSD(other)
            * (1 / Double(taggedCount) + 1 / Double(other.count)).squareRoot()
        return max(least, WeekReview.wholeNumber(noise.rounded(.up)))
    }

    /// For the line shown before any comparison: the days with an entry and a night after them that is
    /// compared, and how many of those each tag has (tags with none are left out). `later`: the tags that some of these
    /// days are too early for (`DayTagLog.offering`).
    public static func progress(log: DayTagLog, nights: [Night], today: String,
                                lastNightIn: Bool) -> (days: Int, tags: [(TagKind, Int)], later: [TagKind]) {
        func days(_ log: DayTagLog) -> [Pair] { pairs(log: log, nights: nights, today: today, lastNightIn: lastNightIn) }
        let all = days(log)
        let counts = TagKind.allCases.map { tag in (tag, all.filter { $0.tags.contains(tag) }.count) }.filter { $0.1 > 0 }
        return (all.count, counts, counts.map(\.0).filter { ExperimentFile.newTags.contains($0) && days(log.offering($0)).count < all.count })
    }

    // MARK: wording

    /// "Tap what happened on Thu 19 Nov, or Nothing to tag. Once one is on, the tags you leave out count as no, also those
    /// under More. The day is compared with the night after it."
    public static func prompt(day: String, locale: Locale = .current) -> String {
        "Tap what happened on \(DashboardWording.longDay(day, locale: locale)), or \(DayTagLog.nothingLabel). "
            + "Once one is on, the tags you leave out count as no, also those under More. "
            + "The day is compared with the night after it."
    }

    public static let footer = "These compare your own nights of the last \(windowDays) days. Days differ for many "
        + "reasons, so this does not show what a tag does."

    /// Shown while the file is damaged or from a newer build, before a tap writes a new one.
    public static let damagedNotice = "Your earlier tags could not be read by this version of the app. They are "
        + "kept on this iPhone, and new taps start a new list."
    public static let someDamagedNotice = "Some of your earlier tags could not be read by this version of the app. "
        + "They are kept on this iPhone."

    public static let unreadable = "Your tags could not be read just now."
    public static let saveFailed = "That tap could not be saved. Try again."

    /// "This day also has 1 tag from another version of the app." (ids this build does not know).
    public static func unknownLine(_ count: Int) -> String {
        "This day also has \(count) \(count == 1 ? "tag" : "tags") from another version of the app."
    }

    /// The second sentence after "not clearly".
    public static let chance = "Your other nights vary enough that a gap this size can happen by chance."

    /// "Time in bed was shorter on the 8 nights after: 6 h 15 m, against 7 h 30 m on 21 other nights.",
    /// "Time in bed was about the same on ...", or, from the floor up to the limit, "Time in bed was not
    /// clearly shorter on ... on 14 other nights." followed by `chance`. A difference that doesn't hold between
    /// like days is given as two averages: "Time in bed averaged 7 h 52 m on ..." followed by the reason.
    public static func sentence(_ c: Comparison) -> String {
        let name: String, more: String, less: String, shown: (Int) -> String
        switch c.measure {
        case .inBed:
            name = "Time in bed"
            more = "longer"
            less = "shorter"
            shown = { DashboardWording.shortDuration($0) }
        case .restingHR:
            name = "Resting heart rate"
            more = "higher"
            less = "lower"
            shown = { "\($0) bpm" }
        }
        if let note = c.dayType?.note {
            return "\(name) averaged \(shown(c.tagged)) on the \(c.taggedNights) nights after, against "
                + "\(shown(c.other)) on \(c.otherNights) other nights. \(note)"
        }
        let word: String
        switch c.direction {
        case .aboutTheSame: word = "about the same"
        case .higher: word = more
        case .lower: word = less
        case .notClear: word = "not clearly " + (c.tagged > c.other ? more : less)
        }
        let line = "\(name) was \(word) on the \(c.taggedNights) nights after: \(shown(c.tagged)), against "
            + "\(shown(c.other)) on \(c.otherNights) other nights."
        if c.direction == .notClear { return line + " " + chance }
        return c.dayType?.basis.map { line + " " + $0 } ?? line
    }

    /// `progressLine` in short, while the rest of the tags and the whole rule are behind "More": "Comparisons need
    /// at least 21 of the last 30 days with a tap and a night after them. So far: 9." From 21 such days on it says what
    /// one tag needs: with 21 days of the same tag it is the days without it that are missing.
    public static func progressShort(days: Int) -> String {
        let least = minTagged + minOther
        guard days < least else {
            return "A comparison needs \(minTagged) days with a tag and \(minOther) without it. No tag has both yet."
        }
        return "Comparisons need at least \(least) of the last \(windowDays) days with a tap and a night after them."
            + (days > 0 ? " So far: \(days)." : "")
    }

    /// Why there are fewer other days for a tag that 0.7.0 didn't offer.
    static func laterNote(_ tag: TagKind) -> String { "For \(tag.label), days before you could tag it don't count." }

    /// "Comparisons use the nights of the last 30 days. Only days with a tap count (a tag, or Nothing to
    /// tag). They start once a tag has 7 such days with a night after them, and there are 14 other such days.
    /// There are 9 such days now: Late meal 2, Travel 3." A day with nothing tapped has no entry (`pairs`),
    /// so the line says that the other days need a tap too.
    public static func progressLine(days: Int, tags: [(TagKind, Int)], later: [TagKind] = []) -> String {
        let start = "Comparisons use the nights of the last \(windowDays) days. "
            + "Only days with a tap count (a tag, or \(DayTagLog.nothingLabel)). "
            + "They start once a tag has \(minTagged) such days with a night after them, "
            + "and there are \(minOther) other such days."
        guard days > 0 else { return start }
        let list = tags.map { "\($0.0.label) \($0.1)" }.joined(separator: ", ")
        let now = days == 1 ? "There is 1 such day now" : "There are \(days) such days now"
        return start + " " + now + (list.isEmpty ? "." : ": " + list + ".")
            + later.map { " " + laterNote($0) }.joined()
    }
}
