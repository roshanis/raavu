import Foundation
import os
import RingDiaryCore
import RingHealth
import RingKit
import RingReport
import RingSync

/// The phone's own ring database (`Application Support/Ring/ring.db`, the Mac's schema) and the only
/// code that touches it. One `RingHistory` that reads and writes, owned by this actor (RingKit's rule is
/// one owner at a time), and in WAL mode a second, read-only one (`reader`).
///
/// Every call except `sync` runs start to finish without waiting, so it cannot interleave with another.
/// `sync` waits while the engine works on the same history, so while it runs the other calls refuse
/// (`busy`) instead of touching the history at the same time; the app asks again afterwards. Five reads
/// are the exception (`night`, `snapshot`, `dashboardIndex`, `dayPage`, `newestBattery`): during a sync they read a
/// second, read-only connection to the same file (`reader`), held at the moment the sync started, so
/// the screens keep the data as it was and never show a sync half written. That needs the file in WAL
/// mode, where a held read never stops a write; when WAL could not be turned on there is no reader, and
/// those five refuse during a sync too.
actor PhoneRingStore {
    enum StoreError: Error {
        case busy
    }

    /// What the Today screen needs from the phone's data.
    struct Snapshot: Sendable {
        var summary: TodaySummary?
        /// Whether today has at least one score worked out on the phone.
        var hasToday: Bool
        /// What the phone holds of last night: when it ended, as the ring recorded it, or that no night
        /// which ended today is stored (for "is last night in?" and "is it read again?"). `.unknown`
        /// only when today's date could not be worked out.
        var night: NightOnPhone
        /// Whether the phone holds any ring data at all (then Today shows the phone's dashboard).
        var hasData: Bool = false
        /// How many nights Readiness's baseline has today (`ReadinessScore.nights`), for the home screen
        /// widget's "2 of 3 nights". Nil when there is no summary.
        var todayReadinessNights: Int? = nil
        /// Today's early-warning nudge (`RingHistory.bodyDrift`), for the optional notice; nil when none.
        var drift: BodyDrift? = nil
    }

    private let history: RingHistory
    /// A second, read-only connection to the same file, read only while a sync runs (`readHistory`). Nil
    /// when the file could not be put in WAL mode or the reader could not be opened, and in sample mode.
    private let reader: RingHistory?
    /// Whether `reader` holds the data as it was when the running sync started (`sync`).
    private var readerHeld = false
    private var syncing = false
    /// The running engine, so the background-time expiration handler can stop it from any thread.
    nonisolated let running = RunningEngine()

    /// Bumped whenever the database may have changed (a sync or an import ran), which empties the
    /// dashboard caches below.
    private var generation = 0
    /// The dashboard's days, worked out once per day and generation.
    private var dashboardCache: (today: RingDay, generation: Int, days: [DashboardDay], wholeSteps: Set<RingDay>)?
    /// The pages already worked out for this generation, by day, so moving between days stays fast.
    private var pageCache: [String: DayPage] = [:]
    /// The own sleep need the cached pages were worked out with (`ownNeed`).
    private var pageCacheNeed: Int?
    /// The sleep need the person set (Ring tab > Settings > Your sleep need), or nil for Automatic. `RingSyncModel` sets
    /// it at once (not through the actor's queue), when the store opens and when the setting changes, so the
    /// next page never reads an older value; in sample mode it is never stored in the app's settings.
    nonisolated let ownNeed = OSAllocatedUnfairLock<Int?>(initialState: nil)
    /// Last week's summary, worked out once per week end and generation (nil: no day of the 35 had data).
    private var weekCache: (end: RingDay, generation: Int, review: WeekReview?)?

    private init(history: RingHistory, reader: RingHistory? = nil, sleepTimes file: URL? = nil) {
        self.history = history
        self.reader = reader
        sleepTimesFile = file
        guard let file else { return }
        do {
            let times = try SleepTimes.read(file)
            history.sleepTimes = times
            reader?.sleepTimes = times
        } catch {
            sleepTimesProblem = error as? SleepTimes.FileError ?? .notReadable
        }
    }

    // MARK: corrected sleep times

    /// Where the corrected sleep times are kept; nil in sample mode, where they last until the app closes.
    private var sleepTimesFile: URL?
    /// Why the file could not be read; the ring's own times show then. A damaged one is kept beside the next file, one that
    /// can't be opened now is left alone and nothing is saved.
    private(set) var sleepTimesProblem: SleepTimes.FileError?

    private func setSleepTimes(_ times: SleepTimes) {
        history.sleepTimes = times
        reader?.sleepTimes = times
    }

    /// The times to choose from for the night that ended on `iso`, and the ones it has now.
    func sleepTimeChoices(_ iso: String) throws -> SleepTimeChoices? {
        guard !syncing else { throw StoreError.busy }
        guard let day = RingDay(iso: iso), var choices = try history.sleepTimeChoices(for: day) else { return nil }
        choices.earlierLost = sleepTimesProblem != nil
        return choices
    }

    /// Keeps the corrected times of one night (nil for the ring's own), on the disk first. The ring's rows don't change.
    func correctSleep(_ iso: String, to correction: SleepCorrection?) throws {
        guard !syncing else { throw StoreError.busy }
        guard sleepTimesProblem != .notReadable, let day = RingDay(iso: iso) else { throw SleepTimes.FileError.notReadable }
        // A sync may have brought another night since the sheet was opened.
        if let correction, try history.recordedNight(for: day).map(correction.isInside) != true { throw StoreError.busy }
        var times = history.sleepTimes
        times[day] = correction
        guard times != history.sleepTimes else { return }
        try keep(times)
    }

    /// Adds the corrected sleep times of a backup to the nights that have none here (`SleepTimes.add`).
    func restoreSleepTimes(_ data: Data) -> SavedEntries.Outcome {
        guard let backup = SleepTimes.inBackup(data) else { return .notReadable }
        guard !syncing, sleepTimesProblem != .notReadable else { return .notSaved }
        var times = history.sleepTimes
        let added = times.add(backup)
        if added.new > 0 {
            do { try keep(times) } catch { return .notSaved }
        }
        return .added(AddedEntries(new: added.new, same: added.same, kept: added.kept))
    }

    /// On the disk first. The bytes of a damaged file stay beside the new one.
    private func keep(_ times: SleepTimes) throws {
        var damaged: Data?
        if case .damaged(let bytes) = sleepTimesProblem { damaged = bytes }
        if let sleepTimesFile { try times.write(to: sleepTimesFile, keeping: damaged) }
        sleepTimesProblem = nil
        setSleepTimes(times)
        dataChanged()
    }

    /// Where the five reads that work during a sync read: `history` when no sync runs, as every other
    /// call does; during a sync, `reader`, held at the moment the sync started. During a sync without a
    /// held reader they refuse (`busy`), as before. SQLite ends a read itself after an I/O or memory
    /// error; then the reader is no longer held, and the rest of the sync refuses too, rather than read
    /// the file one statement at a time while the sync writes it.
    private func readHistory() throws -> RingHistory {
        guard syncing else { return history }
        guard readerHeld, let reader else { throw StoreError.busy }
        guard reader.database.connection.inTransaction else {
            readerHeld = false
            throw StoreError.busy
        }
        return reader
    }

    /// Opens (and migrates) the phone's database, puts the file in WAL mode (`RingDatabase.enableWAL`) and
    /// opens the read-only `reader`. When WAL cannot be turned on, the database works as before, with no
    /// reader. The folder is protected until the phone is first unlocked after a restart, so a background
    /// sync can write while the phone is locked; SQLite makes its -wal and -shm files in that folder, as
    /// it made its journal file before.
    static func open() throws -> PhoneRingStore {
        let file = try RingFolder.file("ring.db")
        if !FileManager.default.fileExists(atPath: file.path) { HealthExportRunner.noteInstall() }
        let history = try RingHistory(path: file.path)
        var reader: RingHistory?
        if (try? history.database.enableWAL()) != nil {
            do {
                reader = try RingHistory.openConcurrentReader(path: file.path)
            } catch let newer as RingSchemaError {
                throw newer   // the app says to update Raavu (`.dataFromNewerVersion`), never opens it anyway
            } catch {
                reader = nil  // any other reader failure: the history works as before, without a reader
            }
        }
        return PhoneRingStore(history: history, reader: reader, sleepTimes: try RingFolder.file(SleepTimes.fileName))
    }

#if DEBUG && targetEnvironment(simulator)
    /// Sample mode only: a synthetic database made for the screenshots (tools/make_screenshot_data.py).
    static func openSample(atPath path: String) throws -> PhoneRingStore {
        PhoneRingStore(history: try RingHistory(path: path))
    }
#endif

    // MARK: syncing

    /// Runs one sync over `link`. The phone's build mode is `.owner`, but the only write it asks for is
    /// the ring's clock (`RingClockPolicy`: a full sync, after the history pull, once a day or when the
    /// UTC offset changed). It never passes a settings profile, so no settings are written, and no live
    /// readings; `settingsWrites: false` makes the engine refuse settings writes even if a profile were
    /// passed later. A marker can only lower the mode (to `.readOnly`, which also stops the clock set).
    /// A steps-only scope (`.steps`) sends the activity request alone (`SyncOptions.stepsOnly`).
    /// `rereadNight` makes a today-only sync read last night again (the V2 sleep and SpO2 requests of the
    /// full pull; `SmartWakeSync.shouldReadNight` decides, which includes `AutoSyncPolicy.rereadsNight`). Nil
    /// when a sync is already running.
    ///
    /// `profile` is passed by "Turn on overnight logging" (Ring tab) and by whole syncs while logging isn't
    /// confirmed on (`RingSyncModel.runSync`): then, and only then, the engine may write the settings that
    /// differ from it and reads each back.
    func sync(link: any RingLink, scope: SyncScope, rereadNight: Bool = false, profile: SettingsProfile? = nil,
              trigger: SyncTrigger,
              progress: @escaping @Sendable (SyncProgress) -> Void) async -> SyncResult? {
        guard !syncing else { return nil }
        syncing = true
        defer { syncing = false }
        // The five reads that work during a sync see the data as it is now, never a sync half written.
        if let reader {
            readerHeld = (try? reader.database.connection.beginReadSnapshot()) != nil
        }
        defer {
            if readerHeld { reader?.database.connection.endReadSnapshot() }
            readerHeld = false
            // With no read held now, a checkpoint copies this sync's commits back into the file and empties
            // the -wal file. SQLite's own checkpoints run only after commits, all made while the read was
            // held, so without this the -wal file would only grow. A failure leaves the frames for next time.
            if let reader, !reader.database.connection.inTransaction { try? history.database.checkpointWAL() }
        }
        defer { dataChanged() }
        let pin = UserDefaultsPinStore().load()
        let clockBefore = PhoneRingStore.clockMemory(for: pin)
        // A sync in the minute of a change of ring: what the ring before left in that minute.
        let batteryStart = PhoneRingStore.batterySince
        let changeMinute = batteryStart?.adding(minutes: -1)
        let batteryBefore = changeMinute == PhoneRingStore.wallNow().minute
            ? changeMinute.flatMap { try? history.batteryReadings(at: $0) } : nil
        defer {
            if let batteryStart, let batteryBefore, PhoneRingStore.batterySince == batteryStart,
               let start = try? history.batteryStart(batteryStart, before: batteryBefore) {
                UserDefaults.standard.set(start.iso, forKey: PhoneRingStore.batterySinceKey)
            }
        }
        let engine = SyncEngine(link: link, history: history, buildMode: PhoneRingStore.buildMode,
                                settingsWrites: profile != nil,
                                markerMode: { PhoneRingStore.markerMode() },
                                wallNow: { PhoneRingStore.wallNow() },
                                ringClock: PhoneRingStore.ringClockZone(clockBefore),
                                onProgress: progress,
                                onClockWrite: { PhoneRingStore.recordClockWrite($0, before: clockBefore, pin: pin) },
                                onZoneLost: { PhoneRingStore.forgetRingZone() })
        running.set(engine)
        defer { running.set(nil) }
        let options: SyncOptions
        if case .steps(let yesterday) = scope {
            options = SyncOptions.stepsOnly(yesterday: yesterday, trigger: trigger)
        } else {
            options = SyncOptions(scope: scope, liveOpen: false, readSettings: true, settingsProfile: profile,
                                  setClock: PhoneRingStore.clockDue(now: Date()), rereadNight: rereadNight,
                                  trigger: trigger)
        }
        return await engine.run(options)
    }

    /// The mode this build is approved for: owner (the owner's yes, 2026-11-18, for the ring's clock).
    /// Settings are written only to match `loggingProfile`: on "Turn on overnight logging" (the owner's
    /// yes, 2026-11-20) and, since the owner asked for logging on by default (2026-11-21), on every whole
    /// sync while the last read didn't find it on. Steps-only syncs pass no profile and build the engine
    /// with `settingsWrites: false`.
    static let buildMode: GuardMode = .owner

    /// What overnight logging asks the ring for by default: heart rate every 30 minutes, SpO2, stress,
    /// HRV and temperature on. The same as the Mac's profile (read_connected.py PREFS, HR_INTERVAL_MIN = 30).
    static let loggingProfile: SettingsProfile = loggingProfile(for: .standard)

    /// Builds a PacketGuard-validated `SettingsProfile` from the user's Ring tab sensor preferences.
    static func loggingProfile(for prefs: RingLoggingPreferences) -> SettingsProfile {
        try! SettingsProfile([
            .heartRate(enabled: true, intervalMinutes: prefs.hrIntervalMinutes),
            .spo2(enabled: prefs.spo2Enabled),
            .stress(enabled: prefs.stressEnabled),
            .hrv(enabled: true),
            .temperature(enabled: true),
        ])
    }

    /// UserDefaults key of the owner's marker. Missing means the build mode. The effective mode is
    /// min(build mode, marker), so a marker can only lower what this build may send.
    static let markerKey = "ringsync.marker-mode"

    static func markerMode() -> GuardMode {
        guard let raw = UserDefaults.standard.object(forKey: markerKey) as? Int else { return buildMode }
        return GuardMode(rawValue: raw) ?? .probe
    }

    /// UserDefaults keys of the last clock set: its local day and the phone's UTC offset then.
    static let batterySinceKey = "ringsync.battery-since"
    static let clockDayKey = "ringsync.clock-set-day"
    static let clockOffsetKey = "ringsync.clock-set-offset"

    /// True from choosing another ring until its clock has been set.
    static let clockOtherRingKey = "ringsync.clock-other-ring"

    /// Another ring was chosen: its clock is not known to be set, so the next full sync sets it. The two keys
    /// above stay: until the clock-set log has an entry, they are all that says which UTC offset the readings
    /// stored so far were taken in (`ClockSetLog.recording`).
    static func forgetClockSet() {
        UserDefaults.standard.set(true, forKey: clockOtherRingKey)
    }

    static func clockPolicy() -> RingClockPolicy {
        let d = UserDefaults.standard
        return RingClockPolicy(lastSetDay: d.string(forKey: clockDayKey),
                               lastSetOffset: d.object(forKey: clockOffsetKey) as? Int,
                               anotherRing: d.bool(forKey: clockOtherRingKey))
    }

    /// The zone the ring's clock keeps: the phone's UTC offset at the last clock set written to this ring
    /// (issue 191), with the phone's clock and offset read together. Not known before the first clock set, after
    /// a reinstall, after a switch to another ring or after a clock set with no clear answer: the sync then takes the
    /// ring's clock as the phone's, and sets it.
    static func ringClockZone(_ memory: RingClockMemory) -> RingClockZone {
        RingClockZone(ringOffsetSeconds: memory.ringOffsetSeconds, phoneNow: { PhoneRingStore.phoneNow() })
    }

    /// The clock-set log, day, offset and whether the zone is open, as kept in UserDefaults.
    static func clockMemory(for pin: RingPin?) -> RingClockMemory {
        let d = UserDefaults.standard
        return RingClockMemory(log: d.stringArray(forKey: ClockSetLog.key) ?? [],
                               day: d.string(forKey: clockDayKey), offsetSeconds: d.object(forKey: clockOffsetKey) as? Int,
                               zoneOpen: RingZoneBinding.isOpen(for: pin, defaults: d),
                               anotherRing: d.bool(forKey: clockOtherRingKey))
    }

    static func saveClockMemory(_ memory: RingClockMemory, pin: RingPin?) {
        let d = UserDefaults.standard
        d.set(memory.log, forKey: ClockSetLog.key)
        if let day = memory.day { d.set(day, forKey: clockDayKey) } else { d.removeObject(forKey: clockDayKey) }
        if let offset = memory.offsetSeconds { d.set(offset, forKey: clockOffsetKey) }
        else { d.removeObject(forKey: clockOffsetKey) }
        // A late rejection restores the pre-sync flag along with the old log.
        if memory.anotherRing { d.set(true, forKey: clockOtherRingKey) }
        else { d.removeObject(forKey: clockOtherRingKey) }
        RingZoneBinding.save(open: memory.zoneOpen, for: pin, defaults: d)
    }

    /// The phone's local wall clock and UTC offset, read from one moment and one zone.
    static func phoneNow() -> PhoneTime {
        let now = Date()
        let zone = TimeZone.current
        let wall = WallSecond(instant: now, timeZone: zone)
            ?? WallSecond(secondsSince1970: Int64(now.timeIntervalSince1970))!
        return PhoneTime(wall: wall, offsetSeconds: zone.secondsFromGMT(for: now))
    }

    /// Keeps a clock set the sync wrote, as it happens (`SyncEngine`'s `onClockWrite`: when written, and again as the
    /// ring's answer comes in), so it holds even if the app is stopped mid-sync. `before` is what was kept when
    /// the sync began: each call starts from it again, so a rejection, also a late one, leaves everything as it was.
    static func recordClockWrite(_ write: ClockWrite, before: RingClockMemory, pin: RingPin?) {
        if write.outcome == .sending {
            forgetRingZone()
            return
        }
        saveClockMemory(before.applying(wall: write.wall, offset: write.offsetSeconds, kept: write.kept), pin: pin)
    }

    /// Another ring: the last clock set says nothing about its clock. The day, the offset and the log, which place
    /// past readings, stay.
    static func forgetRingZone() { RingZoneBinding.save(open: true, for: nil) }

    /// When another ring was chosen (or this one forgotten), as the phone's wall clock said it. The battery card starts there:
    /// the readings before are another ring's. Nil on a phone that has had one ring, and in sample mode.
    static var batterySince: WallMinute? {
        guard RingSyncModel.demoFile == nil else { return nil }
        return UserDefaults.standard.string(forKey: batterySinceKey).flatMap(WallMinute.init(iso:))
    }

    /// The card starts with the minute after this one (`RingHistory.batteryStart`).
    static func restartBattery() {
        let minute = wallNow().minute
        UserDefaults.standard.set((minute.adding(minutes: 1) ?? minute).iso, forKey: batterySinceKey)
    }

    /// Whether a full sync now should set the ring's clock.
    static func clockDue(now: Date) -> Bool {
        let zone = TimeZone.current
        // Also when the zone is open: the set makes it known.
        if RingZoneBinding.isOpen(for: UserDefaultsPinStore().load()) { return true }
        return clockPolicy().shouldSet(full: true, today: RingClockPolicy.dayText(now, timeZone: zone),
                                       offset: zone.secondsFromGMT(for: now))
    }

    /// The phone's local wall clock, the clock the ring keeps.
    static func wallNow() -> WallSecond { phoneNow().wall }

    // MARK: reading

    /// The ring's newest battery reading, for the line after a sync that stopped early (`BatteryStats.isLow`).
    func newestBattery() throws -> RingBatteryReading? {
        let store = try readHistory()
        return try store.newestBattery(now: PhoneRingStore.wallNow().minute, ringSince: PhoneRingStore.batterySince)
    }

    /// What the phone holds of last night right now: the same look the snapshot takes, without working
    /// out any scores, so a sync can take it just before it decides whether to read the night again
    /// (`AutoSyncPolicy.rereadsNight`). `.unknown` only when today's date could not be worked out.
    func night(now: Date) throws -> NightOnPhone {
        let store = try readHistory()
        guard let today = WallMinute(instant: now, timeZone: .current)?.ringDay else { return .unknown }
        return try storedNight(for: today, in: store)
    }

    /// The night stored for `today` and when it ended: the longest that ended on that day, or `.missing` when none is
    /// stored. As the ring recorded it, whatever the person corrected: it decides what the next sync asks the ring for.
    private func storedNight(for today: RingDay, in store: RingHistory) throws -> NightOnPhone {
        let end = try store.recordedNight(for: today).flatMap { PhoneRingStore.date($0.end) }
        return end.map { NightOnPhone.ended($0) } ?? .missing
    }

    /// The phone's own summary for the Today screen: the last 7 days' scores worked out here by
    /// RingScores (through one bulk-preloaded `RingHistory.reports(through:count:)`), in the same shape
    /// as the Mac's today.json.
    func snapshot(now: Date, lastSync: Date?, battery: Int?) throws -> Snapshot {
        let store = try readHistory()
        let hasData = try store.hasReadings()
        guard let today = WallMinute(instant: now, timeZone: .current)?.ringDay else {
            return Snapshot(summary: nil, hasToday: false, night: .unknown, hasData: hasData)
        }
        // Looked up first, so every return below says whether a night that ended today is stored.
        let night = try storedNight(for: today, in: store)
        let batch = try store.reports(through: today, count: 7)
        var days: [TodaySummary.Day] = []
        var todayReport: DayReport?
        for report in batch {
            let row = PhoneRingStore.day(report)
            let isToday = report.scores.date == today
            let hasRowData = row.sleep != nil || row.readiness != nil || row.activity != nil
                || (row.steps ?? 0) > 0 || row.sleepWindow != nil
            if hasRowData || isToday { days.append(row) }
            if isToday { todayReport = report }
        }
        let synced = lastSync.flatMap { WallMinute(instant: $0, timeZone: .current)?.iso }
        // The summary, today's plain note included, is built by RingDiaryCore (tested there).
        let (summary, hasToday) = TodaySummary.phone(day: today.iso, midnight: today.midnight.iso, lastSync: synced,
                                                     battery: battery, days: days, noteText: todayReport?.noteText)
        guard let summary else {
            return Snapshot(summary: nil, hasToday: false, night: night, hasData: hasData)
        }
        return Snapshot(summary: summary, hasToday: hasToday, night: night, hasData: hasData,
                        todayReadinessNights: todayReport?.scores.readiness.nights,
                        drift: hasToday ? (try? store.bodyDrift(for: today)) : nil)
    }

    /// One day in today.json's shape, the way build_dashboard.today_payload writes it.
    private static func day(_ report: DayReport) -> TodaySummary.Day {
        let scores = report.scores
        let night = scores.metrics.sleep
        let asleep = (night?.stages ?? []).filter { ["light", "deep", "rem"].contains($0.stage) }
            .reduce(0) { $0 + $1.minutes }
        return TodaySummary.Day(
            date: scores.date.iso, sleep: scores.sleep.score, readiness: scores.readiness.score,
            activity: scores.activity.score, calibrating: scores.readiness.calibrating, steps: scores.metrics.steps,
            asleepMinutes: asleep > 0 ? asleep : nil,
            sleepWindow: night.map { [$0.start.iso, $0.end.iso] },
            insights: TodaySummary.Insights(sleep: report.insights.sleep, readiness: report.insights.readiness,
                                            activity: report.insights.activity))
    }

    /// A wall-clock minute as a time on this phone's calendar.
    static func date(_ minute: WallMinute) -> Date? {
        let day = minute.ringDay
        return Calendar.current.date(from: DateComponents(year: day.year, month: day.month, day: day.day,
                                                          hour: minute.hour, minute: minute.minute))
    }

    // MARK: history from the Mac

    /// Imports a private copy of one of the Mac's daily backups. The copy is opened read-only and never
    /// changed; only rows the phone does not have are added. Then, as after a sync, the -wal file is copied
    /// into the database file and emptied, so the import is not kept twice until the next sync and the
    /// file's size (`databaseBytes`) is right again. No read is held outside a sync; a checkpoint that
    /// fails leaves the frames for the next one.
    func importBackup(atPath path: String, now: Date) throws -> HistoryImportReport {
        guard !syncing else { throw StoreError.busy }
        let minute = WallMinute(instant: now, timeZone: .current) ?? PhoneRingStore.wallNow().minute
        defer {
            if reader?.database.connection.inTransaction != true { try? history.database.checkpointWAL() }
            dataChanged()
        }
        return try history.importMacBackup(atPath: path, now: minute)
    }

    /// Imports a private copy of one of the phone's own backups under the same add-only, `withNoDeletes`
    /// rules as `importBackup`, recording it as `phone-backup`. A locked copy (#128) is opened with
    /// whichever of `keys` locked it; a plain copy from before locking (`.db.gz` or `.db`) is read as it is.
    func importPhoneBackup(atPath path: String, keys: [Data], sealer: BackupSealer,
                           now: Date) throws -> HistoryImportReport {
        guard !syncing else { throw StoreError.busy }
        let minute = WallMinute(instant: now, timeZone: .current) ?? PhoneRingStore.wallNow().minute
        defer {
            if reader?.database.connection.inTransaction != true { try? history.database.checkpointWAL() }
            dataChanged()
        }
        return try history.importPhoneBackup(atPath: path, keys: keys, sealer: sealer, now: minute)
    }

    // MARK: the phone's own backups

    /// A checked copy of the whole database for the phone backup of `day`, in a new folder of the app's
    /// own temporary folder (`tmp/phone-backup-<random>/ring-phone-YYYY-MM-DD.db`). Made with SQLite's own
    /// backup on this actor's writing connection (`RingHistory.writeBackup`), start to finish without waiting,
    /// so no write happens during it. It only reads: no row changes, and nothing here is cached anew.
    /// `PhoneBackupFiles.save` removes the folder afterwards; on a failure here it is removed at once.
    /// `entries` are the app's own files that go with it (`BackupEntries`).
    func writeBackup(day: RingDay, entries: [String: Data]) throws -> PhoneBackupCopy {
        guard !syncing else { throw StoreError.busy }
        let fm = FileManager.default
        let work = fm.temporaryDirectory
            .appendingPathComponent(PhoneBackupFiles.snapshotFolderPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false)
        do {
            return try history.writeBackup(toPath: work.appendingPathComponent(PhoneBackupName(day: day).fileName).path,
                                           files: entries)
        } catch {
            try? fm.removeItem(at: work)
            throw error
        }
    }

    /// The setup check's look at the database (#129, `SetupCheck`): whether PRAGMA integrity_check says
    /// ok. Nil while a sync runs, or when the check itself could not run; it reads no rows.
    func integrityOK() -> Bool? {
        guard !syncing else { return nil }
        do {
            return try history.database.integrityOK()
        } catch {
            return nil
        }
    }

    /// The size of the phone's database file now (0 when unknown), for the alert before a folder is chosen.
    func databaseBytes() -> Int64 {
        guard let path = history.database.connection.filePath,
              let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    // MARK: Apple Health

    /// What the Apple Health export reads (`HealthExportRunner`): the steps slots in `window` and, for each
    /// day in it, the night the app shows (`RingHistory.healthRows`). Read-only. Refused (`busy`) while a
    /// sync runs, like every call but the four reads of `readHistory`; the export then waits for the next
    /// trigger (the sync's end).
    func healthSource(window: ClosedRange<RingDay>) throws -> HealthSourceRows {
        guard !syncing else { throw StoreError.busy }
        let rows = try history.healthRows(window: window)
        return HealthSourceRows(window: window, steps: rows.steps, nights: rows.nights)
    }

    // MARK: the report for the doctor

    /// What the report for the doctor reads (`DoctorReport.build`): the day metrics of each day in `window`,
    /// oldest first, as the dashboard reads them. Read-only. Refused (`busy`) while a sync runs, like
    /// `healthSource`; the report page asks again after the sync.
    func reportMetrics(window: ReportWindow) throws -> [DayMetrics] {
        guard !syncing else { throw StoreError.busy }
        return try window.days.map { try history.metrics(for: $0) }
    }

    /// During a full pull, once today's block is stored (`SyncProgress.todayStored`): the four reads that
    /// work during a sync (`readHistory`) move on from the data as it was when the sync started to the
    /// data as it is now, so the screens show today and last night before the older days come in. Every
    /// reply is committed whole as it ends, so the new read never sees half a reply. False, and nothing
    /// changed, when no sync runs or no reader was held (the reads then refuse, as before).
    @discardableResult
    func showStoredSoFar() -> Bool {
        guard syncing, readerHeld, let reader else { return false }
        reader.database.connection.endReadSnapshot()
        readerHeld = (try? reader.database.connection.beginReadSnapshot()) != nil
        dataChanged()
        return readerHeld
    }

    // MARK: the dashboard

    /// The sleep need kept in the app's settings (Ring tab > Settings > Your sleep need), or nil for Automatic.
    nonisolated static func ownSleepNeed(_ defaults: UserDefaults = .standard) -> Int? {
        SleepBalance.ownNeed(defaults.integer(forKey: SleepBalanceWording.ownNeedKey))
    }

    /// The database may have changed: forget what the dashboard worked out.
    private func dataChanged() {
        generation += 1
        dashboardCache = nil
        pageCache = [:]
        weekCache = nil
    }

    /// The dashboard's day list (the last 30 days with data, today always), the trends and the
    /// battery card, worked out here, off the main thread. The days are kept until the next sync or
    /// import (days read during a sync are not kept); the battery card is worked out at every call,
    /// because it depends on the time.
    func dashboardIndex(now: Date) throws -> DashboardIndex {
        let store = try readHistory()
        let minute = WallMinute(instant: now, timeZone: .current) ?? PhoneRingStore.wallNow().minute
        let today = minute.ringDay
        let days: [DashboardDay], wholeSteps: Set<RingDay>
        if let cached = dashboardCache, cached.today == today, cached.generation == generation {
            (days, wholeSteps) = (cached.days, cached.wholeSteps)
        } else {
            days = try store.dashboardDays(through: today)
            wholeSteps = try store.wholeStepDays(from: days.first?.date ?? today, through: today)
            if !syncing { dashboardCache = (today, generation, days, wholeSteps) }
        }
        let battery = BatteryPage(try store.batteryOverview(through: today, now: minute, ringSince: Self.batterySince))
        return DashboardIndex(today: today.iso, days: days.map(\.date.iso), trends: days.map(TrendDay.init),
                              wholeStepDays: Set(wholeSteps.map(\.iso)), battery: battery)
    }

    /// The summary of the last full Monday-to-Sunday week before today ("today" as `dashboardIndex` takes
    /// it), worked out here from the 35 days up to that week's Sunday and that Sunday's sleep balance.
    /// Read-only. Kept until the next sync or import. Nil when none of the 35 days has data.
    func weekReview(now: Date) throws -> WeekReview? {
        guard !syncing else { throw StoreError.busy }
        let minute = WallMinute(instant: now, timeZone: .current) ?? PhoneRingStore.wallNow().minute
        guard let endISO = WeekReview.weekEnd(today: minute.ringDay.iso), let end = RingDay(iso: endISO) else {
            return nil
        }
        if let cached = weekCache, cached.end == end, cached.generation == generation { return cached.review }
        let days = try history.dashboardDays(through: end, count: WeekReview.windowDays)
        var review: WeekReview?
        if days.contains(where: { $0.hasData }) {
            let balance = try history.sleepBalance(for: end)
            review = WeekReview.compute(weekEnd: endISO, days: days.map { WeekDay($0) },
                                        regularity: balance.regularity, regularityNights: balance.nights)
        }
        weekCache = (end, generation, review)
        return review
    }

    /// The first day with a reading, for "All your days in one file". Refused (`busy`) while a sync runs.
    func firstDay() throws -> RingDay? {
        guard !syncing else { throw StoreError.busy }
        return try history.firstDay()
    }

    /// The `count` calendar days up to `end` for "All your days in one file", oldest first, days without a reading too.
    /// Read-only; nothing is kept. Refused (`busy`) while a sync runs. The file is made a month at a time.
    func allDaysRows(through end: RingDay, count: Int) throws -> [AllDaysRow] {
        guard !syncing else { throw StoreError.busy }
        return try history.dashboardDays(through: end, count: count, keepEmpty: true).map(AllDaysRow.init)
    }

    /// The days from `first` to `last` for Personal experiments that began before the trend days, those with data.
    /// Read-only; nothing is kept. Refused (`busy`) while a sync runs. The card asks for a month at a time, and for `steps`
    /// only when an experiment is on them.
    func experimentDays(from first: RingDay, through last: RingDay, steps: Bool) throws -> [ExperimentDay] {
        guard !syncing else { throw StoreError.busy }
        let whole = steps ? try history.wholeStepDays(from: first, through: last) : []
        return try history.dashboardDays(through: last, count: last.days(since: first) + 1).map {
            ExperimentDay(TrendDay($0), wholeSteps: whole.contains($0.date))
        }
    }

    /// The nights "Before you go to bed" looks back on: up to `NightPreview.historyDays`, oldest first, without those
    /// under 3 or over 16 hours, as everywhere in Raavu. Read when its page opens, not kept. Refused (`busy`) while a sync runs.
    func previewNights(now: Date) throws -> [PreviewNight] {
        guard !syncing else { throw StoreError.busy }
        let today = (WallMinute(instant: now, timeZone: .current) ?? PhoneRingStore.wallNow().minute).ringDay
        return try history.dashboardDays(through: today, count: NightPreview.historyDays).compactMap { d in
            guard let night = d.night, ReportNight.validMinutes.contains(night.lengthMinutes),
                  let score = d.scores.readiness.score else { return nil }
            return PreviewNight(iso: d.date.iso, bedDay: night.start.ringDay.iso, bedMinute: night.start.minuteOfDay,
                                readiness: score, basis: d.scores.readinessBasis)
        }
    }

    /// Everything the cards show for one day (scores, last night, vitals, activity and the series
    /// through the day). Kept until the next sync or import. A page already worked out is served even
    /// while a sync runs: it is a plain value that touches no history, and the sync's end empties the
    /// cache (`dataChanged`).
    func dayPage(_ iso: String) throws -> DayPage? {
        let own = ownNeed.withLock { $0 }
        if own != pageCacheNeed {
            pageCache = [:]
            pageCacheNeed = own
        }
        if let page = pageCache[iso] { return page }
        let store = try readHistory()
        guard let day = RingDay(iso: iso) else { return nil }
        var cachedEntry: DashboardDay?
        if let cached = dashboardCache, cached.generation == generation {
            cachedEntry = cached.days.first { $0.date == day }
        }
        let entry = try cachedEntry ?? store.dashboardDay(for: day)
        var page = DayPage(entry, intraday: try store.intraday(for: day))
        page.balance = try? store.sleepBalance(for: day, ownNeed: own)
        page.corrections = store.correctionStamp(for: day)
        page.isCorrected = store.sleepTimes[day] != nil
        if page.isCorrected, let ring = try store.recordedNight(for: day), let night = page.night,
           ring.start.iso != night.startISO || ring.end.iso != night.endISO {
            page.recordedNight = NightTimes(startISO: ring.start.iso, endISO: ring.end.iso)
        }
        if day == PhoneRingStore.wallNow().minute.ringDay, page.hourly != nil {
            // Today's step pace is worked out on the card, through the last whole hour before the
            // steps were read (`ActivityCard.stepPace`); the store gives it the 14 days before.
            var history: [HourlyStepDay] = []
            for back in 1...14 {
                guard let prior = day.adding(days: -back),
                      let priorHourly = try? store.intraday(for: prior).stepsHourly else { continue }
                history.append(HourlyStepDay(iso: prior.iso, hourly: priorHourly))
            }
            page.stepHistory = history
        }
        if !syncing { pageCache[iso] = page }
        return page
    }
}

/// The engine of the sync that is running, if any. Thread-safe.
final class RunningEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: SyncEngine?

    func set(_ engine: SyncEngine?) {
        lock.lock()
        defer { lock.unlock() }
        self.engine = engine
    }

    /// Asks the running sync to stop: it keeps what it stored and disconnects.
    func cancel() {
        lock.lock()
        let engine = self.engine
        lock.unlock()
        engine?.cancel()
    }
}
