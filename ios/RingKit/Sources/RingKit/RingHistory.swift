// RingKit: the thin facade the app uses. One database, the real decoders, and the day's scores.
// Source of truth: ingest.py (record and re-parse), store.py (what is read back), scores.py,
// note_facts.py, build_dashboard.day_baseline and battery_stats.py (what is computed from it).
//
// RingHistory wires the modules together the way the Mac does:
//   reply packets -> RingIngest (RingDecode's decoders) -> RingStore -> RingScores.
// Its only rules of its own: every write runs under `withNoDeletes` (as the Mac's sync runs under
// store.no_deletes), and a V2 frame whose CRC fails (docs/PROTOCOL.md §3) is stored raw but not decoded.
// The day's numbers are computed from the database with RingScores' ports of store.day_metrics
// and store.sleep_for_day, so the phone shows what the Mac's dashboard would show for the same rows.
import Foundation
import RingDecode
import RingIngest
import RingProtocol
import RingScores
import RingStore
import RingTime

/// Everything the app shows for one wake day.
public struct DayReport: Equatable, Sendable {
    /// Sleep, activity and readiness, with their contributors and the hypnogram (`scores.daily`).
    public var scores: DailyScores
    /// The three one-line summaries (`scores.insights`).
    public var insights: Insights
    /// Mean, spread and day count of each vital over the 14 days before (`day_baseline`).
    public var baseline: DayBaseline
    /// The plain morning note's facts and values (`note_facts.compute`).
    public var note: NoteBundle
    /// The plain morning note (`note_facts.plain_text`).
    public var noteText: String
    /// The fixed sentence shown under the note (`note_facts.fixed_sentence`).
    public var noteFixedSentence: String

    public init(scores: DailyScores, insights: Insights, baseline: DayBaseline, note: NoteBundle,
                noteText: String, noteFixedSentence: String) {
        self.scores = scores
        self.insights = insights
        self.baseline = baseline
        self.note = note
        self.noteText = noteText
        self.noteFixedSentence = noteFixedSentence
    }
}

/// The phone's ring history: stores and decodes replies, and computes a day's scores from what is
/// stored. Use it from one thread or actor at a time (like `RingDatabase`, it is not `Sendable`): the
/// app keeps one per actor or serial queue, and the Bluetooth queue hands replies to that owner.
public final class RingHistory {
    public let database: RingDatabase
    public let ingestor: RingIngestor
    /// Sleep times the person corrected. Every read of a night below goes through them; the stored rows don't.
    public var sleepTimes = SleepTimes()

    /// Wraps an open database. `decoder` defaults to the real decoders (RingDecode).
    public init(database: RingDatabase, decoder: RingReplyDecoding = RingDecodeAdapter()) {
        self.database = database
        self.ingestor = RingIngestor(store: database, decoder: decoder)
    }

    /// Opens (and migrates) the database file at `path`.
    public convenience init(path: String) throws {
        self.init(database: try RingDatabase(path: path))
    }

    /// A read-only history over the database file at `path` while the `RingHistory` that opened it writes
    /// (`RingDatabase.openConcurrentReader`): the file must be in WAL mode.
    public static func openConcurrentReader(path: String) throws -> RingHistory {
        RingHistory(database: try RingDatabase.openConcurrentReader(path: path))
    }

    /// A private in-memory history (tests and previews).
    public static func inMemory() throws -> RingHistory {
        RingHistory(database: try RingDatabase.inMemory())
    }

    // MARK: - Which steps are whole

    /// The days from `first` to `last` whose stored steps are all there will be. A reply for a day that was over, by the
    /// ring's clock and by the phone's, came in with nothing missing, and what is stored for its date is what it said. The
    /// replies are kept for good and come along with a backup and an import, so this holds for days read by an earlier
    /// version too. A day that got more steps since (a flight west over midnight), or has some of another ring, isn't whole.
    public func wholeStepDays(from first: RingDay, through last: RingDay) throws -> Set<RingDay> {
        // A ring sends a day's steps for less than a month after it.
        guard let end = last.midnight.adding(days: 1), let lastReply = last.adding(days: 32) else { return [] }
        var stored: [RingDay: [WallMinute: Double]] = [:]
        for slot in try database.series(kind: "steps", start: first.midnight, end: end) where slot.value != 0 {
            stored[slot.ts.ringDay, default: [:]][slot.ts] = slot.value
        }
        var out: Set<RingDay> = []
        for batch in RingIngestor.batches(try database.rawActivityOfEarlierDays(since: first, before: lastReply)) {
            guard let packets = batch.packets else { continue }
            let reply = ActivityReply(packets)
            guard reply.whole, let day = reply.day, !out.contains(day), String(batch.syncedAt.prefix(10)) > day.iso,
                  let have = stored[day] else { continue }
            var said: [WallMinute: Double] = [:]
            for slot in ingestor.decoder.steps(packets) where slot.start.ringDay == day && slot.steps != 0 {
                said[slot.start] = Double(slot.steps)
            }
            if said == have { out.insert(day) }
        }
        return out
    }

    // MARK: - Writing

    /// The live path for one reply batch: stores the packets verbatim, then decodes and upserts them,
    /// all inside `withNoDeletes`, so the sync can only add or update rows. A V2 frame whose CRC fails
    /// is kept raw but not decoded (it counts under "skipped_frames"), so one corrupt notification can
    /// never replace a stored night. `at` is when the reply arrived. Returns the batch number and the
    /// rows written per kind. A sync engine uses `syncSession(at:_:)`, which also logs the run.
    @discardableResult
    public func record(_ label: RingLabel, packets: [[UInt8]], at: WallMinute) throws -> (batch: Int64, rows: [String: Int]) {
        try record(label: label.text, packets: packets, at: at)
    }

    /// The same, for a label already in its stored text form ("steps:0", "hr:2026-06-14", "big:sleep").
    @discardableResult
    public func record(label: String, packets: [[UInt8]], at: WallMinute) throws -> (batch: Int64, rows: [String: Int]) {
        try database.withNoDeletes {
            try ingestor.record(label: label, packets: packets, at: at, keepFrame: Self.frameIsIntact)
        }
    }

    /// Adds a battery reading (`store.add_battery`).
    public func recordBattery(percent: Int, charging: Bool?, at: WallMinute, source: String) throws {
        try database.addBattery(ts: at, percent: percent, charging: charging, source: source)
    }

    /// Imports a backup of the Mac's ring.db (`ring-YYYY-MM-DD.db`; `MacBackupName.newest(in:)` picks the
    /// newest from a folder listing) into this history: `RingDatabase.importHistory(fromBackupAt:now:)`.
    /// Pass a private copy of the file; it is opened read-only and never changed. Only rows the phone
    /// does not have are added, under `withNoDeletes`, and a file imported before is checked again and then adds nothing.
    @discardableResult
    public func importMacBackup(atPath path: String, now: WallMinute) throws -> HistoryImportReport {
        try database.withNoDeletes {
            try database.importHistory(fromBackupAt: path, now: now)
        }
    }

    /// Imports a backup this phone (or an earlier install) saved in its backups folder
    /// (`ring-phone-YYYY-MM-DD.db`) by the same path as `importMacBackup`: only rows the phone does not
    /// have are added, under `withNoDeletes`; the ledger records it as `HistoryImport.phoneBackupKind`.
    @discardableResult
    public func importPhoneBackup(atPath path: String, now: WallMinute) throws -> HistoryImportReport {
        try database.withNoDeletes {
            try database.importHistory(fromBackupAt: path, now: now, kind: HistoryImport.phoneBackupKind)
        }
    }

    /// Imports a phone backup that may be locked (#128): a locked copy is opened with whichever of `keys`
    /// locked it, into a temporary file that is removed afterwards, then imported as `importPhoneBackup`
    /// does; a plain copy from before locking is imported as it is. Throws `BackupLockError.wrongKey`
    /// when none of `keys` locked it (nothing is imported), `.damaged` when it does not open.
    @discardableResult
    public func importPhoneBackup(atPath path: String, keys: [Data], sealer: BackupSealer,
                                  now: WallMinute) throws -> HistoryImportReport {
        let file = try Data(contentsOf: URL(fileURLWithPath: path))
        guard BackupLock.isLocked(file) else { return try importPhoneBackup(atPath: path, now: now) }
        guard let key = BackupLock.key(for: file, among: keys) else {
            _ = try BackupLockHeader.read(file)   // a newer version says so first
            throw BackupLockError.wrongKey
        }
        let plain = try BackupLock.unlock(file, key: key, sealer: sealer)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("phone-restore-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let opened = dir.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
        guard FileManager.default.createFile(atPath: opened.path, contents: plain) else { throw BackupLockError.damaged }
        return try importPhoneBackup(atPath: opened.path, now: now)
    }

    /// A checked copy of the whole history in the new file `path`, made through SQLite's own backup
    /// (`RingDatabase.writeBackup`), with the app's own `files` beside it. It only reads: no row changes.
    public func writeBackup(toPath path: String, files: [String: Data] = [:]) throws -> PhoneBackupCopy {
        try database.writeBackup(toPath: path, files: files)
    }

    /// Rebuilds all derived rows from the stored replies (`ingest.reparse`). Like the live path, V2
    /// frames whose CRC fails are not decoded, so a re-parse gives the same rows as the live sync did.
    public func reparse() throws -> ReparseResult { try ingestor.reparse(keepFrame: Self.frameIsIntact) }

    /// Whether a reassembled V2 frame has a matching length and CRC-16/MODBUS (docs/PROTOCOL.md §3).
    static func frameIsIntact(_ frame: [UInt8]) -> Bool {
        (try? BigDataFrame(validating: frame)) != nil
    }

    // MARK: - Reading

    /// The first day with a reading or a night.
    public func firstDay() throws -> RingDay? { try database.firstDay() }

    /// How many nights of the usual range are learned on `day`, for the line at the top of Today. Only in someone's first
    /// 35 days, the days the range looks at: in them the number doesn't go down from one morning to the next, unless a stored
    /// night changes. Later it could, or stay below the whole for good, when the ring stays off for some nights, and would
    /// only count the nights left out.
    public func learnedNights(_ ranges: ReadinessRanges?, on day: RingDay) throws -> Int? {
        guard let nights = ranges?.learnedNights, let first = try firstDay(),
              day.days(since: first) < Scores.rangeRecentDays + Scores.rangeBaselineDays else { return nil }
        return nights
    }

    /// The night that ended on `day` (`store.sleep_for_day`), as RingScores reads it.
    public func sleepRecord(for day: RingDay) throws -> SleepRecord? {
        guard let session = try database.sleepForDay(day) else { return nil }
        return Self.night(sleepTimes.applied(to: session, on: day))
    }

    /// The night that ended on `day` as the ring recorded it, whatever the person corrected.
    public func recordedNight(for day: RingDay) throws -> RingStore.SleepSession? { try database.sleepForDay(day) }

    /// The times to choose from for the night that ended on `day`; nil without one.
    public func sleepTimeChoices(for day: RingDay) throws -> SleepTimeChoices? {
        try recordedNight(for: day).map { SleepTimeChoices(recorded: $0, correction: sleepTimes[day]) }
    }

    /// `store.day_metrics(day)`, computed by RingScores from the stored rows.
    public func metrics(for day: RingDay) throws -> RingScores.DayMetrics {
        let reader = MetricsReader(database: database, sleepTimes: sleepTimes)
        let m = reader.metrics(day)
        if let error = reader.error { throw error }
        return m
    }

    /// Days before a report's day that it reads: the scores' 35, or the early-warning nudge's 49.
    static let reportLookBack = max(35, BodyDrift.lookBackNights + BodyDrift.usualGapDays + BodyDrift.usualDays)

    /// Every correction of a night that `day`'s scores read, its own and earlier ones, as one text; nil without any. Two
    /// scores of a day with different texts differ because the person changed the times, whatever the ring sent.
    public func correctionStamp(for day: RingDay) -> String? {
        let first = day.adding(days: -Self.reportLookBack) ?? day
        let nights = sleepTimes.nights.filter { $0.key >= first && $0.key <= day }.sorted { $0.key < $1.key }
        guard !nights.isEmpty else { return nil }
        return nights.map { "\($0.key.iso) \($0.value.start?.iso ?? "")/\($0.value.end?.iso ?? "")" }.joined(separator: " ")
    }

    /// Scores, insights, baseline and the plain note for one wake day.
    public func report(for day: RingDay) throws -> DayReport {
        let reader = MetricsReader(database: database, sleepTimes: sleepTimes)
        if let start = day.adding(days: -Self.reportLookBack) {
            reader.preload(from: start, to: day)
        }
        let report = Self.buildReport(for: day, reader: reader)
        if let error = reader.error { throw error }
        return report
    }

    /// Scores, insights, baseline and the plain note for the last `count` calendar days through `today`
    /// (oldest first), sharing one bulk-preloaded `MetricsReader` across all days instead of re-querying
    /// the 35-day lookback window per day.
    public func reports(through today: RingDay, count: Int) throws -> [DayReport] {
        guard count > 0 else { return [] }
        let reader = MetricsReader(database: database, sleepTimes: sleepTimes)
        let oldest = today.adding(days: -(count - 1)) ?? today
        if let start = oldest.adding(days: -Self.reportLookBack) {
            reader.preload(from: start, to: today)
        }
        var out: [DayReport] = []
        for back in stride(from: count - 1, through: 0, by: -1) {
            guard let day = today.adding(days: -back) else { continue }
            out.append(Self.buildReport(for: day, reader: reader))
        }
        if let error = reader.error { throw error }
        return out
    }

    /// One day's report from `reader`'s metrics, preloaded or not (the tests compare both).
    static func buildReport(for day: RingDay, reader: MetricsReader) -> DayReport {
        let daily = Scores.daily(day: day, metricsFor: reader.metrics)
        let note = RingScores.MorningNote.compute(today: day, metricsFor: reader.metrics)
        // The early-warning nudge also says take it easy, so it caps Readiness's line too (promise S12).
        let drift = BodyDrift.compute(day: day, metricsFor: reader.metrics)
        let insights = Scores.insights(daily, sleepRecord: daily.metrics.sleep,
                                       bodySignals: note.facts.bodySignals || drift != nil)
        let baseline = DayBaseline.compute(day: day, metricsFor: reader.metrics)
        return DayReport(scores: daily, insights: insights, baseline: baseline, note: note,
                         noteText: RingScores.MorningNote.plainText(note, corrected: reader.isCorrected(day)),
                         noteFixedSentence: RingScores.MorningNote.fixedSentence(note))
    }

    /// Battery readings in `store.battery_history` order (ts, then source), as RingScores reads them.
    /// Rows whose time is not readable are left out.
    public func batteryReadings(since: WallMinute? = nil) throws -> [RingScores.BatteryReading] {
        try database.batteryHistory(since: since).compactMap { r in
            r.second.map { RingScores.BatteryReading(second: $0, percent: r.percent, charging: r.charging) }
        }
    }

    /// Battery used per hour over the last 48 hours and the time left (`battery_stats.projection`).
    public func batteryProjection(now: WallMinute) throws -> BatteryProjection {
        BatteryStats.projection(try batteryReadings(), now: now)
    }

    // MARK: - The dashboard (build_dashboard.build_data)

    /// The dashboard's days up to `today`, oldest first: the `count` calendar days up to `today` that
    /// have data, today always included (`build_data`'s "days", without the intraday series), or, with
    /// `keepEmpty`, all of them. One pass over the database: every day's metrics are read once and shared by
    /// the scores and baselines.
    public func dashboardDays(through today: RingDay, count: Int = DashboardDay.defaultDays,
                              keepEmpty: Bool = false) throws -> [DashboardDay] {
        let reader = MetricsReader(database: database, sleepTimes: sleepTimes)
        let oldest = today.adding(days: -(max(1, count) - 1)) ?? today
        if let start = oldest.adding(days: -Self.reportLookBack) {
            reader.preload(from: start, to: today)
        }
        let days = DashboardDay.days(through: today, count: count, keepEmpty: keepEmpty, metricsFor: reader.metrics)
        if let error = reader.error { throw error }
        return days
    }

    /// One day of the dashboard (`build_data`'s entry for that day).
    public func dashboardDay(for day: RingDay) throws -> DashboardDay {
        let reader = MetricsReader(database: database, sleepTimes: sleepTimes)
        if let start = day.adding(days: -Self.reportLookBack) {
            reader.preload(from: start, to: day)
        }
        let entry = DashboardDay.compute(day: day, metricsFor: reader.metrics)
        if let error = reader.error { throw error }
        return entry
    }

    /// The early-warning nudge for `day` alone (`BodyDrift.compute`, the same value as `dashboardDay(for:)`'s
    /// `drift`), for the optional notification after a sync. Preloads the days the rule can read: its 14
    /// nights back, each with a usual of 28 days ending 7 days before.
    public func bodyDrift(for day: RingDay) throws -> BodyDrift? {
        let reader = MetricsReader(database: database, sleepTimes: sleepTimes)
        let back = BodyDrift.lookBackNights + BodyDrift.usualGapDays + BodyDrift.usualDays
        if let start = day.adding(days: -back) {
            reader.preload(from: start, to: day)
        }
        let drift = BodyDrift.compute(day: day, metricsFor: reader.metrics)
        if let error = reader.error { throw error }
        return drift
    }

    /// Sleep debt and regularity for the night that ended on `day` (RingScores.SleepBalance): reads only
    /// the sleep records of the 35 days up to `day` in one bulk query. `ownNeed` is the need the person set
    /// in the Ring tab, or nil for the automatic one.
    public func sleepBalance(for day: RingDay, ownNeed: Int? = nil) throws -> RingScores.SleepBalance {
        let start = day.adding(days: -35)
        let preloaded = try start.map { try database.sleepSessions(from: $0, to: day) } ?? [:]
        func night(_ s: RingStore.SleepSession, _ d: RingDay) -> SleepRecord { RingHistory.night(sleepTimes.applied(to: s, on: d)) }
        var failure: Error?
        let balance = RingScores.SleepBalance.compute(day: day, ownNeed: ownNeed) { d in
            if let start, d >= start, d <= day { return preloaded[d].map { night($0, d) } }
            do {
                return try database.sleepForDay(d).map { night($0, d) }
            } catch {
                failure = failure ?? error
                return nil
            }
        }
        if let failure { throw failure }
        return balance
    }

    /// `build_dashboard._intraday`: the day's series from 18:00 the evening before to midnight after,
    /// its steps per clock hour and its calories.
    public func intraday(for day: RingDay) throws -> DayIntraday {
        let day0 = day.midnight
        guard let t0 = day0.adding(minutes: -DayIntraday.eveningHours * 60),
              let t1 = day0.adding(days: 1) else {
            return DayIntraday(day: day, start: day0, end: day0)
        }
        let kinds = ["hr", "hrv", "spo2", "stress", "temp", "steps", "calories"]
        let raw = try database.series(kinds: kinds, start: t0, end: t1)
        let byKind = raw.mapValues { $0.map { Sample(time: $0.ts, value: $0.value) } }
        return DayIntraday.compute(day: day) { kind, start, end in
            guard let list = byKind[kind] else { return [] }
            if start == t0 && end == t1 { return list }
            return list.filter { $0.time >= start && $0.time < end }
        }
    }

    /// The ring's battery at `now`: the last level of the `count` calendar days up to `today` (from
    /// midnight `count` days before), its label, and the projection over every reading.
    /// `ringSince`: when another ring was chosen; the readings before it are the other ring's and don't
    /// count. They stay stored.
    public func batteryOverview(through today: RingDay, count: Int = DashboardDay.defaultDays,
                                now: WallMinute, ringSince: WallMinute? = nil) throws -> BatteryOverview {
        guard let since = today.adding(days: -count)?.midnight, let after = today.adding(days: 1)?.midnight else {
            return BatteryOverview(latest: nil, label: BatteryStats.levelLabel(nil), lastPercent: nil,
                                   projection: .unavailable)
        }
        let ringSecond = ringSince.map { WallSecond(minute: $0) }
        let readings = try batteryReadings().filter { r in ringSecond.map { r.second >= $0 } ?? true }
        let nowSecond = WallSecond(minute: now), sinceSecond = WallSecond(minute: since)
        let inWindow = readings.contains { $0.second >= sinceSecond && $0.second <= nowSecond }
        let fallback: [Sample] = try inWindow ? [] : database.series(kind: "battery", start: max(since, ringSince ?? since), end: after)
            .map { Sample(time: $0.ts, value: $0.value) }
        return BatteryOverview.compute(readings: readings, since: since, now: now, fallback: fallback)
    }

    /// The battery readings stored for one minute.
    public func batteryReadings(at minute: WallMinute) throws -> [RingScores.BatteryReading] {
        try batteryReadings(since: minute).filter { $0.time == minute }
    }

    /// Where the battery card starts after a sync that began in the very minute of a change of ring. The card starts a
    /// minute after the change (`since`), because the ring before may have a reading in that minute (`before`). It starts
    /// with that minute once its readings are all the new ring's.
    public func batteryStart(_ since: WallMinute, before: [RingScores.BatteryReading]) throws -> WallMinute {
        guard let minute = since.adding(minutes: -1) else { return since }
        let now = try batteryReadings(at: minute)
        return now.isEmpty || now.contains(where: before.contains) ? since : minute
    }

    /// Whether the database holds any reading or night at all.
    public func hasReadings() throws -> Bool { try database.hasReadings() }

    /// The stored rows for sending to Health over `window`: the "steps" series from 00:00 of the first day
    /// (inclusive) to 00:00 of the day after the last (exclusive), oldest first, and for each day in the
    /// window that has one, the longest night that ended on it (`sleepForDay`). When the last day is
    /// 9999-12-31, the steps end at 23:59 of that day (exclusive). Reads only.
    public func healthRows(window: ClosedRange<RingDay>) throws
        -> (steps: [SeriesPoint], nights: [RingDay: RingStore.SleepSession]) {
        let last = window.upperBound
        let end = last.adding(days: 1)?.midnight
            ?? last.midnight.adding(minutes: WallMinute.perDay - 1) ?? last.midnight
        let steps = try database.series(kind: "steps", start: window.lowerBound.midnight, end: end)
        let nights = try database.sleepSessions(from: window.lowerBound, to: last)
        return (steps, nights.reduce(into: [:]) { $0[$1.key] = sleepTimes.applied(to: $1.value, on: $1.key) })
    }

    // MARK: - Conversions

    /// A stored night as RingScores reads it. Stored stages always carry a start; a missing one
    /// follows the previous stage, as store.upsert_sleep fills it in.
    static func night(_ session: RingStore.SleepSession) -> SleepRecord {
        var cursor = session.start
        var stages: [RingScores.SleepStage] = []
        for s in session.stages {
            let start = s.start ?? cursor
            stages.append(RingScores.SleepStage(start: start, stage: s.stage, minutes: s.minutes))
            cursor = start.adding(minutes: s.minutes) ?? start
        }
        return SleepRecord(start: session.start, end: session.end, stages: stages)
    }
}

/// A history belongs to one thread or actor at a time (see `SQLiteConnection`).
@available(*, unavailable)
extension RingHistory: Sendable {}

/// Reads `DayMetrics` for any day from the database, once per day. RingScores takes a non-throwing
/// `(RingDay) -> DayMetrics`, so the first database error is kept here and thrown by the caller
/// after the computation; days read after an error count as empty.
final class MetricsReader {
    let database: RingDatabase
    private(set) var error: Error?
    private var cache: [RingDay: RingScores.DayMetrics] = [:]
    private var preloadedSleepRange: ClosedRange<RingDay>?
    private var preloadedSleeps: [RingDay: SleepRecord] = [:]
    private var preloadedSampleRange: (start: WallMinute, end: WallMinute)?
    private var preloadedSamples: [String: [Sample]] = [:]

    private let sleepTimes: SleepTimes

    init(database: RingDatabase, sleepTimes: SleepTimes = SleepTimes()) {
        self.database = database
        self.sleepTimes = sleepTimes
    }

    /// The kinds of reading `RingScores.DayMetrics.compute` asks for, which `preload` reads
    /// (`BulkReadTests` checks the list against `compute`). Any other kind falls back to `database`.
    static let preloadedKinds = ["steps", "distance", "stress", "hr", "hrv", "temp", "spo2"]

    /// Bulk-loads the sleep sessions and the readings `DayMetrics` uses for `startDay...endDay`: the
    /// sessions in 2 queries and each kind in `preloadedKinds` in one, through the same (kind, ts) key
    /// as a one-day read, so the cost follows the span and not the size of the history. That replaces
    /// 2 queries a day for the nights and 7 for the readings. Any query outside the preloaded range falls
    /// back to `database`.
    func preload(from startDay: RingDay, to endDay: RingDay) {
        guard startDay <= endDay else { return }
        do {
            let sessions = try database.sleepSessions(from: startDay, to: endDay)
            var nights: [RingDay: SleepRecord] = [:]
            var earliestSample = (startDay.adding(days: -1) ?? startDay).midnight
            let endExclusive = (endDay.adding(days: 1) ?? endDay).midnight
            for (day, session) in sessions {
                let record = RingHistory.night(sleepTimes.applied(to: session, on: day))
                nights[day] = record
                if record.start < earliestSample { earliestSample = record.start }
            }
            let batched = try database.series(kinds: Self.preloadedKinds, start: earliestSample, end: endExclusive)
            var mapped: [String: [Sample]] = [:]
            mapped.reserveCapacity(Self.preloadedKinds.count)
            for kind in Self.preloadedKinds {
                mapped[kind] = (batched[kind] ?? []).map { Sample(time: $0.ts, value: $0.value) }
            }
            preloadedSleepRange = startDay...endDay
            preloadedSleeps = nights
            preloadedSampleRange = (earliestSample, endExclusive)
            preloadedSamples = mapped
        } catch {
            self.error = self.error ?? error
        }
    }

    func metrics(_ day: RingDay) -> RingScores.DayMetrics {
        if let m = cache[day] { return m }
        let m: RingScores.DayMetrics
        do {
            let sleep: SleepRecord?
            if let range = preloadedSleepRange, range.contains(day) {
                sleep = preloadedSleeps[day]
            } else {
                sleep = try database.sleepForDay(day).map { RingHistory.night(sleepTimes.applied(to: $0, on: day)) }
            }
            m = RingScores.DayMetrics.compute(day: day, sleep: sleep, series: series)
        } catch {
            self.error = self.error ?? error
            m = RingScores.DayMetrics(date: day)
        }
        cache[day] = m
        return m
    }

    /// Whether the night of `day` has a start or an end that the person chose. A choice that doesn't fit the night any
    /// more changes nothing (`SleepCorrection.applied`), so it doesn't count.
    func isCorrected(_ day: RingDay) -> Bool {
        guard let chosen = sleepTimes[day], let night = metrics(day).sleep else { return false }
        return night.start == chosen.start || night.end == chosen.end
    }

    private func series(_ kind: String, _ start: WallMinute, _ end: WallMinute) -> [Sample] {
        // A kind `preload` did not read has no list here, and is read from the database.
        if let bounds = preloadedSampleRange, start >= bounds.start && end <= bounds.end,
           let list = preloadedSamples[kind] {
            let lo = Self.lowerBound(list, target: start)
            let hi = Self.lowerBound(list, target: end)
            return lo < hi ? Array(list[lo..<hi]) : []
        }
        do {
            return try database.series(kind: kind, start: start, end: end).map { Sample(time: $0.ts, value: $0.value) }
        } catch {
            self.error = self.error ?? error
            return []
        }
    }

    private static func lowerBound(_ list: [Sample], target: WallMinute) -> Int {
        var lo = 0
        var hi = list.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if list[mid].time < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }
}
