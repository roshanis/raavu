#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import RingDiaryCore
import RingGuard
import RingHealth
import RingKit
import RingScores
import RingStore
import RingSync
import RingTime

/// Raw dashboard data read atomically from a `RingHistory` (or concurrent WAL snapshot reader
/// during sync) to build a full `TodayPageSnapshot`.
/// Mirrors `PhoneRingStore.dashboardIndex(now:)` and `PhoneRingStore.dayPage(_:)`
/// (`ios/RingDiary/RingDiary/PhoneRingStore.swift`).
public struct TodayHistoryData: Sendable {
    public let hasReadings: Bool
    public let today: RingDay
    public let selectedDay: RingDay
    public let dashboardDays: [DashboardDay]
    public let selectedEntry: DashboardDay
    public let intraday: DayIntraday
    public let sleepBalance: RingScores.SleepBalance?
    public let stepHistory: [HourlyStepDay]
    public let battery: BatteryOverview
    public let hasRecordedNight: Bool
    public let isCorrected: Bool
    public let recordedNightStartISO: String?
    public let recordedNightEndISO: String?
    public let correctionStamp: String?
    public let noteText: String?
    /// Early in-flight `stepsReadAt` paired atomically on the store actor with this WAL snapshot.
    public let inFlightStepsReadAt: Date?
}

/// Raw Trends and Last-week inputs read atomically from a `RingHistory` (or concurrent WAL
/// snapshot reader during sync), mirroring `PhoneRingStore.dashboardIndex(now:)` and
/// `PhoneRingStore.weekReview(now:)` (`ios/RingDiary/RingDiary/PhoneRingStore.swift`).
public struct TrendsHistoryData: Sendable {
    public let hasReadings: Bool
    public let today: RingDay
    public let dashboardDays: [DashboardDay]
    public let wholeStepDays: Set<RingDay>
    public let battery: BatteryOverview
    public let weekReview: WeekReview?
    /// Early in-flight `stepsReadAt` paired atomically on the store actor with this WAL snapshot.
    public let inFlightStepsReadAt: Date?
}

/// Android database actor mirroring `PhoneRingStore` (`ios/RingDiary/RingDiary/PhoneRingStore.swift`),
/// using `AndroidStateStore` instead of `UserDefaults.standard` and explicit `TimeZone` instead of
/// Android's unset `TimeZone.current`.
///
/// Pieces mirrored from `ios/RingDiary/RingDiary/PhoneRingStore.swift` (not moved while iPhone is changing):
/// - Loading corrected sleep times from `SleepTimes.fileName` (lines 70-79 and 156) onto both writer and reader.
/// - WAL mode + concurrent read-only snapshot reader held during sync so UI reads never see half-written replies.
/// - `showStoredSoFar()` advancing the read snapshot when `SyncProgress.showsTodayEarly` fires.
/// - `dashboardIndex` and `dayPage` reads (`readTodayData`) served from the WAL snapshot reader during sync.
/// - `SyncEngine` invocation with `GuardMode.owner`, D1 raw-before-decode, R2 history-before-clock,
///   `RingClockZone`, `onClockWrite`, `onZoneLost`, and `batterySince` update.
public actor AndroidRingStore {
    public enum StoreError: Error, Sendable {
        case busy
        case newerVersion
        case cannotOpen
    }

    private let dbPath: String
    private let sleepTimesURL: URL
    private var history: RingHistory?
    private var reader: RingHistory?
    private var closedForDeletion = false
    private var readerHeld = false
    private var syncing = false
    private var inFlightStepsReadAt: Date?
    private var cacheGeneration = 0
    private var dashboardCache: (today: RingDay, generation: Int, sleepTimes: SleepTimes, days: [DashboardDay])?
    private var weekCache: (end: RingDay, generation: Int, sleepTimes: SleepTimes, ownNeed: Int?, review: WeekReview?)?
    private var currentSleepTimes: SleepTimes
    private var sleepTimesProblem: SleepTimes.FileError?
    private var currentOwnSleepNeed: Int?

    public nonisolated let running = AndroidRunningEngine()
    /// Whether `ring.db` already held readings when opened (so a process killed mid-sync still
    /// reports `hasData = true` on the very next launch without waiting for a finished sync).
    public nonisolated let initialHasReadings: Bool

    /// Loads corrected sleep times from `sleep-times.json` beside `dbPath`, mirroring
    /// `PhoneRingStore.swift` lines 70-79 and 156. Missing, unreadable, or damaged files fall
    /// back safely to the ring's own recorded times without throwing.
    public static func loadSleepTimes(besideDatabase dbPath: String) -> SleepTimes {
        let url = URL(fileURLWithPath: dbPath)
            .deletingLastPathComponent()
            .appendingPathComponent(SleepTimes.fileName, isDirectory: false)
        return (try? SleepTimes.read(url)) ?? SleepTimes()
    }

    public init(dbPath: String) throws {
        let sleepTimesURL = URL(fileURLWithPath: dbPath)
            .deletingLastPathComponent()
            .appendingPathComponent(SleepTimes.fileName, isDirectory: false)
        let opened: (RingHistory, RingHistory?, SleepTimes, SleepTimes.FileError?, Bool) =
            try AndroidDataGateBarrier.withAccess {
                let history = try RingHistory(path: dbPath)
                var times = SleepTimes()
                var loadedProblem: SleepTimes.FileError? = nil
                do {
                    times = try SleepTimes.read(sleepTimesURL)
                } catch {
                    loadedProblem = error as? SleepTimes.FileError ?? .notReadable
                }
                history.sleepTimes = times
                let alreadyHasReadings = (try? history.hasReadings()) ?? false
                var reader: RingHistory?
                if (try? history.database.enableWAL()) != nil {
                    do {
                        reader = try RingHistory.openConcurrentReader(path: dbPath)
                        reader?.sleepTimes = times
                    } catch let newer as RingSchemaError {
                        throw newer
                    } catch {
                        reader = nil
                    }
                }
                return (history, reader, times, loadedProblem, alreadyHasReadings)
            }
        self.dbPath = dbPath
        self.sleepTimesURL = sleepTimesURL
        self.history = opened.0
        self.reader = opened.1
        self.currentSleepTimes = opened.2
        self.sleepTimesProblem = opened.3
        self.initialHasReadings = opened.4
    }

    private func dataChanged() {
        cacheGeneration += 1
        dashboardCache = nil
        weekCache = nil
    }

    public func setOwnSleepNeed(_ minutes: Int?) {
        let clamped = SleepBalance.ownNeed(minutes)
        guard clamped != currentOwnSleepNeed else { return }
        currentOwnSleepNeed = clamped
        dataChanged()
    }

    /// Mirrors `PhoneRingStore.sleepTimeChoices(_:)` (lines 98-102).
    public func sleepTimeChoices(_ iso: String) throws -> SleepTimeChoices? {
        try DataGate.shared.check()
        guard !syncing, !closedForDeletion, let history else { throw StoreError.busy }
        reloadSleepTimesIfIdle()
        guard let day = RingDay(iso: iso), var choices = try history.sleepTimeChoices(for: day) else { return nil }
        choices.earlierLost = (sleepTimesProblem != nil)
        return choices
    }

    /// Mirrors `PhoneRingStore.correctSleep(_:to:)` (lines 106-120).
    public func correctSleep(_ iso: String, to correction: SleepCorrection?) throws {
        try DataGate.shared.check()
        guard !syncing, !closedForDeletion, let history else { throw StoreError.busy }
        reloadSleepTimesIfIdle()
        guard sleepTimesProblem != .notReadable, let day = RingDay(iso: iso) else {
            throw SleepTimes.FileError.notReadable
        }
        if let correction, try history.recordedNight(for: day).map(correction.isInside) != true {
            throw StoreError.busy
        }
        var times = history.sleepTimes
        times[day] = correction
        guard times != history.sleepTimes else { return }
        var damaged: Data?
        if case .damaged(let bytes) = sleepTimesProblem { damaged = bytes }
        try AndroidDataGateBarrier.withAccess {
            try times.write(to: sleepTimesURL, keeping: damaged)
        }
        sleepTimesProblem = nil
        currentSleepTimes = times
        history.sleepTimes = times
        reader?.sleepTimes = times
        dataChanged()
    }

    /// Reloads `sleep-times.json` ONLY when idle (never while a sync is running, because `SyncEngine`
    /// reads `history` on its own actor — mirrors `PhoneRingStore` refusing corrections during sync).
    private func reloadSleepTimesIfIdle() {
        guard !syncing, !closedForDeletion, let history else { return }
        do {
            let times = try SleepTimes.read(sleepTimesURL)
            if times != currentSleepTimes || sleepTimesProblem != nil {
                sleepTimesProblem = nil
                currentSleepTimes = times
                history.sleepTimes = times
                reader?.sleepTimes = times
                dataChanged()
            }
        } catch {
            let problem = error as? SleepTimes.FileError ?? .notReadable
            if sleepTimesProblem != problem || currentSleepTimes != SleepTimes() {
                sleepTimesProblem = problem
                currentSleepTimes = SleepTimes()
                history.sleepTimes = currentSleepTimes
                reader?.sleepTimes = currentSleepTimes
                dataChanged()
            }
        }
    }

    public static let buildMode: GuardMode = .owner

    public static func loggingProfile(for prefs: RingLoggingPreferences) -> SettingsProfile {
        try! SettingsProfile([
            .heartRate(enabled: true, intervalMinutes: prefs.hrIntervalMinutes),
            .spo2(enabled: prefs.spo2Enabled),
            .stress(enabled: prefs.stressEnabled),
            .hrv(enabled: true),
            .temperature(enabled: true),
        ])
    }

    public static func phoneNow(at instant: Date = Date(), timeZone: TimeZone) -> PhoneTime {
        let wall = WallSecond(instant: instant, timeZone: timeZone)
            ?? WallSecond(secondsSince1970: Int64(instant.timeIntervalSince1970))!
        return PhoneTime(wall: wall, offsetSeconds: timeZone.secondsFromGMT(for: instant))
    }

    private func readHistory() throws -> RingHistory {
        try DataGate.shared.check()
        guard !closedForDeletion else { throw StoreError.cannotOpen }
        guard syncing else {
            guard let history else { throw StoreError.cannotOpen }
            return history
        }
        guard readerHeld, let reader else { throw StoreError.busy }
        guard reader.database.connection.inTransaction else {
            readerHeld = false
            throw StoreError.busy
        }
        return reader
    }

    /// Approximate size of `ring.db` + `-wal` on disk, for the backup folder confirmation alert.
    /// Reads file metadata directly via `stat()` without waiting on the actor.
    public static func databaseBytes(atPath dbPath: String) -> Int64 {
        var total: Int64 = 0
        for path in [dbPath, dbPath + "-wal"] {
            var st = stat()
            if stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
                total += Int64(st.st_size)
            }
        }
        return total
    }

    public func databaseBytes() -> Int64 {
        Self.databaseBytes(atPath: dbPath)
    }

    /// Writes a checked, integrity-verified SQLite online backup (gzipped when `path` ends with `.gz`)
    /// without mutating this database. Refused while syncing or while `DataGate` is shut.
    public func writeBackup(toPath path: String) throws -> PhoneBackupCopy {
        try DataGate.shared.check()
        guard !syncing else { throw StoreError.busy }
        guard !closedForDeletion, let history else { throw StoreError.cannotOpen }
        if let reader, !reader.database.connection.inTransaction {
            try? history.database.checkpointWAL()
        }
        return try history.database.writeBackup(toPath: path)
    }

    /// Imports history from an already-unlocked backup copy under `withNoDeletes` (D2, D7).
    /// Refused while syncing or while `DataGate` is shut.
    public func importPhoneBackup(
        atPath path: String,
        now: Date,
        timeZone: TimeZone
    ) throws -> (report: HistoryImportReport, hasReadings: Bool) {
        try DataGate.shared.check()
        guard !syncing else { throw StoreError.busy }
        guard !closedForDeletion, let history else { throw StoreError.cannotOpen }
        let minute = WallMinute(instant: now, timeZone: timeZone)
            ?? Self.phoneNow(at: now, timeZone: timeZone).wall.minute
        let report = try history.database.importHistory(
            fromBackupAt: path,
            now: minute,
            kind: HistoryImport.phoneBackupKind
        )
        dataChanged()
        let hasData = (try? history.hasReadings()) ?? false
        return (report, hasData)
    }

    /// Closes both SQLite connections immediately so `DeleteAllFlow` can delete `ring.db` and its
    /// WAL/SHM files cleanly (Promise D8).
    public func closeForDeletion() {
        closedForDeletion = true
        if readerHeld {
            reader?.database.connection.endReadSnapshot()
            readerHeld = false
        }
        reader = nil
        history = nil
        inFlightStepsReadAt = nil
        dataChanged()
    }

    public func hasReadings() -> Bool {
        (try? readHistory().hasReadings()) ?? false
    }

    public func night(now: Date, timeZone: TimeZone) throws -> NightOnPhone {
        let store = try readHistory()
        guard let today = WallMinute(instant: now, timeZone: timeZone)?.ringDay else { return .unknown }
        guard let recorded = try store.recordedNight(for: today) else { return .missing }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let day = recorded.end.ringDay
        let date = cal.date(from: DateComponents(
            year: day.year, month: day.month, day: day.day,
            hour: recorded.end.hour, minute: recorded.end.minute
        ))
        return date.map { NightOnPhone.ended($0) } ?? .missing
    }

    @discardableResult
    public func showStoredSoFar(stepsReadAt: Date? = nil) -> Bool {
        guard syncing, readerHeld, let reader else { return false }
        reader.database.connection.endReadSnapshot()
        readerHeld = (try? reader.database.connection.beginReadSnapshot()) != nil
        if readerHeld {
            // Update the early steps read time ONLY after the WAL snapshot has actually advanced,
            // on the same actor that serves reads, so a rolled-back read can never expose a newer
            // timestamp paired with older rows (Leftover #2).
            if let stepsReadAt {
                inFlightStepsReadAt = stepsReadAt
            }
            dataChanged()
        }
        return readerHeld
    }

    public func clearInFlightStepsReadAt() {
        inFlightStepsReadAt = nil
    }

    public func readBatteryOverview(
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?
    ) throws -> BatteryOverview {
        let store = try readHistory()
        let minute = WallMinute(instant: now, timeZone: timeZone)
            ?? Self.phoneNow(at: now, timeZone: timeZone).wall.minute
        return try store.batteryOverview(through: minute.ringDay, now: minute, ringSince: batterySince)
    }

    /// Reads all history inputs needed to render one day on Today, using the concurrent WAL
    /// snapshot reader whenever a sync is in flight so the UI stays responsive without seeing
    /// half-committed replies (mirrors `PhoneRingStore.dashboardIndex` + `PhoneRingStore.dayPage`).
    /// Reuses cached 30-day `dashboardDays` while idle across unchanged `today` and `cacheGeneration`.
    public func readTodayData(
        requestedDay: RingDay?,
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?,
        ownSleepNeed: Int?
    ) throws -> TodayHistoryData {
        reloadSleepTimesIfIdle()
        let store = try readHistory()
        let minute = WallMinute(instant: now, timeZone: timeZone)
            ?? Self.phoneNow(at: now, timeZone: timeZone).wall.minute
        let today = minute.ringDay
        let cachedDays: [DashboardDay]?
        if let cached = dashboardCache,
           cached.today == today,
           cached.generation == cacheGeneration,
           cached.sleepTimes == currentSleepTimes {
            cachedDays = cached.days
        } else {
            cachedDays = nil
        }
        let result = try Self.extractTodayData(
            from: store,
            requestedDay: requestedDay,
            now: now,
            timeZone: timeZone,
            batterySince: batterySince,
            ownSleepNeed: ownSleepNeed,
            preloadedDashboardDays: cachedDays,
            inFlightStepsReadAt: inFlightStepsReadAt
        )
        if cachedDays == nil {
            dashboardCache = (today, cacheGeneration, currentSleepTimes, result.dashboardDays)
        }
        return result
    }

    /// Pure extraction helper shared between `AndroidRingStore` (live WAL actor) and standalone
    /// database reads (tests and debug sample databases).
    public static func extractTodayData(
        from store: RingHistory,
        requestedDay: RingDay?,
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?,
        ownSleepNeed: Int?,
        preloadedDashboardDays: [DashboardDay]? = nil,
        inFlightStepsReadAt: Date? = nil
    ) throws -> TodayHistoryData {
        let minute = WallMinute(instant: now, timeZone: timeZone)
            ?? Self.phoneNow(at: now, timeZone: timeZone).wall.minute
        let today = minute.ringDay
        let hasReadings = try store.hasReadings()
        let days = try preloadedDashboardDays ?? store.dashboardDays(through: today)
        let availableISOs = days.map(\.date.iso)
        // Follow iPhone's `DayNavigation.selection`: a future or missing day falls back to the newest day (today).
        let chosenISO = DayNavigation.selection(requestedDay?.iso, in: availableISOs) ?? today.iso
        let chosenDay = RingDay(iso: chosenISO) ?? today
        let entry: DashboardDay
        if let existing = days.first(where: { $0.date == chosenDay }) {
            entry = existing
        } else {
            entry = try store.dashboardDay(for: chosenDay)
        }
        let intraday = try store.intraday(for: chosenDay)
        let balance = try? store.sleepBalance(for: chosenDay, ownNeed: ownSleepNeed)
        let recordedNight = try? store.recordedNight(for: chosenDay)
        let hasRecordedNight = (recordedNight != nil)
        let isCorrected = store.sleepTimes[chosenDay] != nil
        var recordedStartISO: String? = nil
        var recordedEndISO: String? = nil
        if isCorrected, let ring = recordedNight, let night = entry.night,
           ring.start.iso != night.start.iso || ring.end.iso != night.end.iso {
            recordedStartISO = ring.start.iso
            recordedEndISO = ring.end.iso
        }
        let correctionStamp = store.correctionStamp(for: chosenDay)
        var stepHistory: [HourlyStepDay] = []
        if chosenDay == today, intraday.stepsHourly != nil {
            for back in 1...14 {
                guard let prior = chosenDay.adding(days: -back),
                      let priorHourly = try? store.intraday(for: prior).stepsHourly else { continue }
                stepHistory.append(HourlyStepDay(iso: prior.iso, hourly: priorHourly))
            }
        }
        let battery = try store.batteryOverview(through: today, now: minute, ringSince: batterySince)
        // Plain phone morning note for today (mirrors `PhoneRingStore.snapshot`).
        var noteText: String? = nil
        if chosenDay == today, entry.hasData {
            let report = try? store.report(for: chosenDay)
            if let text = report?.noteText, !text.isEmpty {
                noteText = text
            }
        }
        return TodayHistoryData(
            hasReadings: hasReadings,
            today: today,
            selectedDay: chosenDay,
            dashboardDays: days,
            selectedEntry: entry,
            intraday: intraday,
            sleepBalance: balance,
            stepHistory: stepHistory,
            battery: battery,
            hasRecordedNight: hasRecordedNight,
            isCorrected: isCorrected,
            recordedNightStartISO: recordedStartISO,
            recordedNightEndISO: recordedEndISO,
            correctionStamp: correctionStamp,
            noteText: noteText,
            inFlightStepsReadAt: inFlightStepsReadAt
        )
    }

    /// Reads the 30-day Trends index, battery overview, and Last-week review (`WeekReview`) off
    /// the main thread using the concurrent WAL snapshot reader whenever a sync runs, mirroring
    /// `PhoneRingStore.dashboardIndex(now:)` and `PhoneRingStore.weekReview(now:)`.
    public func readTrendsData(
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?,
        ownSleepNeed: Int? = nil
    ) throws -> TrendsHistoryData {
        reloadSleepTimesIfIdle()
        let store = try readHistory()
        let minute = WallMinute(instant: now, timeZone: timeZone)
            ?? Self.phoneNow(at: now, timeZone: timeZone).wall.minute
        let today = minute.ringDay
        let resolvedOwnNeed = ownSleepNeed ?? currentOwnSleepNeed
        let cachedDays: [DashboardDay]? = {
            if let cached = dashboardCache,
               cached.today == today,
               cached.generation == cacheGeneration,
               cached.sleepTimes == currentSleepTimes {
                return cached.days
            }
            return nil
        }()
        let weekEndDay: RingDay? = WeekReview.weekEnd(today: today.iso).flatMap(RingDay.init(iso:))
        let hasCachedWeek: Bool
        let cachedWeek: WeekReview?
        if let end = weekEndDay,
           let cached = weekCache,
           cached.end == end,
           cached.generation == cacheGeneration,
           cached.sleepTimes == currentSleepTimes,
           cached.ownNeed == resolvedOwnNeed {
            hasCachedWeek = true
            cachedWeek = cached.review
        } else {
            hasCachedWeek = false
            cachedWeek = nil
        }
        let result = try Self.extractTrendsData(
            from: store,
            now: now,
            timeZone: timeZone,
            batterySince: batterySince,
            ownSleepNeed: resolvedOwnNeed,
            preloadedDashboardDays: cachedDays,
            cachedWeekReview: hasCachedWeek ? .some(cachedWeek) : .none,
            inFlightStepsReadAt: inFlightStepsReadAt
        )
        if !syncing {
            if cachedDays == nil {
                dashboardCache = (today, cacheGeneration, currentSleepTimes, result.dashboardDays)
            }
            if let end = weekEndDay, !hasCachedWeek {
                weekCache = (end, cacheGeneration, currentSleepTimes, resolvedOwnNeed, result.weekReview)
            }
        }
        return result
    }

    /// Pure extraction helper shared between `AndroidRingStore` (live WAL actor) and standalone
    /// database reads (tests and debug sample databases).
    public static func extractTrendsData(
        from store: RingHistory,
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?,
        ownSleepNeed: Int? = nil,
        preloadedDashboardDays: [DashboardDay]? = nil,
        cachedWeekReview: WeekReview?? = nil,
        inFlightStepsReadAt: Date? = nil
    ) throws -> TrendsHistoryData {
        let minute = WallMinute(instant: now, timeZone: timeZone)
            ?? Self.phoneNow(at: now, timeZone: timeZone).wall.minute
        let today = minute.ringDay
        let hasReadings = try store.hasReadings()
        let days = try preloadedDashboardDays ?? store.dashboardDays(through: today)
        let wholeSteps = try store.wholeStepDays(from: days.first?.date ?? today, through: today)
        let battery = try store.batteryOverview(through: today, now: minute, ringSince: batterySince)

        let weekReview: WeekReview?
        if let cached = cachedWeekReview {
            weekReview = cached
        } else if let endISO = WeekReview.weekEnd(today: today.iso), let end = RingDay(iso: endISO) {
            let weekDays = try store.dashboardDays(through: end, count: WeekReview.windowDays)
            if weekDays.contains(where: { $0.hasData }) {
                let balance = try store.sleepBalance(for: end, ownNeed: ownSleepNeed)
                weekReview = WeekReview.compute(
                    weekEnd: endISO,
                    days: weekDays.map(Self.weekDay(from:)),
                    regularity: balance.regularity,
                    regularityNights: balance.nights
                )
            } else {
                weekReview = nil
            }
        } else {
            weekReview = nil
        }

        return TrendsHistoryData(
            hasReadings: hasReadings,
            today: today,
            dashboardDays: days,
            wholeStepDays: wholeSteps,
            battery: battery,
            weekReview: weekReview,
            inFlightStepsReadAt: inFlightStepsReadAt
        )
    }

    /// Exact mirror of `WeekDay.init(_ d: DashboardDay)` in `ios/RingDiary/RingDiary/DashboardData.swift:338-361`.
    public static func weekDay(from d: DashboardDay) -> WeekDay {
        let m = d.scores.metrics
        let methods = [
            "hrv": d.scores.readiness.ranges?.hrv.method,
            "resting_hr": d.scores.readiness.ranges?.restingHR.method,
        ]
        let readinessParts = Set(d.scores.readiness.parts.map {
            (methods[$0.name] ?? nil) == ContributorMethod.normalRange ? ScoreBasis.rangePart($0.name) : $0.name
        })
        return WeekDay(
            iso: d.date.iso,
            hasData: d.hasData,
            sleep: d.scores.sleep.score,
            sleepOwnHours: d.scores.ownYardsticks.contains(.sleepHours),
            sleepWithFixedHours: d.scores.sleepWithOnly[[]],
            sleepCouldBe: d.scores.sleepCouldBe[[.sleepHours]],
            readiness: d.scores.readiness.score,
            readinessCalibrating: d.scores.readiness.calibrating,
            readinessLearning: d.scores.readiness.ranges.map { $0.hrv.state == .learning || $0.restingHR.state == .learning } ?? true,
            readinessParts: readinessParts,
            activity: d.scores.activity.score,
            steps: m.steps,
            restingHR: m.restingHR,
            hrvNight: m.hrvNight,
            nightMinutes: d.night?.lengthMinutes,
            nightStartMinute: d.night?.start.minuteOfDay,
            nightEndMinute: d.night?.end.minuteOfDay,
            stageMinutes: Dictionary(d.stageTotals.map { ($0.stage, $0.minutes) }, uniquingKeysWith: +)
        )
    }

    /// Runs one sync over `link` with the exact same order, guard mode, scopes, day limits, and
    /// clock/battery rules as `PhoneRingStore.sync` on iPhone.
    public func sync(
        link: any RingLink,
        stateStore: AndroidStateStore,
        bindingTag: String?,
        timeZone: TimeZone,
        scope: SyncScope,
        rereadNight: Bool = false,
        profile: SettingsProfile? = nil,
        trigger: SyncTrigger,
        timeouts: SyncTimeouts = .standard,
        now: @escaping @Sendable () -> Date = { Date() },
        progress: @escaping @Sendable (SyncProgress) -> Void
    ) async -> SyncResult? {
        guard (try? DataGate.shared.check()) != nil else { return nil }
        guard !syncing, !closedForDeletion, let history else { return nil }
        syncing = true
        inFlightStepsReadAt = nil
        defer { syncing = false }

        if let reader {
            readerHeld = (try? reader.database.connection.beginReadSnapshot()) != nil
        }
        defer {
            if readerHeld { reader?.database.connection.endReadSnapshot() }
            readerHeld = false
            if let reader, !reader.database.connection.inTransaction {
                try? history.database.checkpointWAL()
            }
            dataChanged()
        }

        let startedInstant = now()
        let pin = stateStore.effectivePin(currentPhoneBindingTag: bindingTag)
        let clockBefore = stateStore.clockMemory(for: pin, currentPhoneBindingTag: bindingTag)
        let batteryStart = stateStore.batterySince
        let changeMinute = batteryStart?.adding(minutes: -1)
        let startWall = Self.phoneNow(at: startedInstant, timeZone: timeZone).wall
        let batteryBefore = (changeMinute == startWall.minute)
            ? changeMinute.flatMap { try? history.batteryReadings(at: $0) }
            : nil
        defer {
            if let batteryStart, let batteryBefore, stateStore.batterySince == batteryStart,
               let start = try? history.batteryStart(batteryStart, before: batteryBefore) {
                try? stateStore.setBatterySince(start)
            }
        }

        // Point 5: if persisting the clock's `.sending` mark fails, suppress the `.setTime` write
        // right between `onlyIf` and `radio.write` so the ring's clock is never changed without
        // uncertainty saved on disk (no changes needed in shared `SyncEngine`).
        final class ClockMarkFailureBox: @unchecked Sendable {
            private let lock = NSLock()
            private var failed = false
            func markFailed() { lock.withLock { failed = true } }
            func consumeFailed() -> Bool {
                lock.withLock {
                    let was = failed
                    failed = false
                    return was
                }
            }
        }
        let clockMarkFailure = ClockMarkFailureBox()
        if let androidLink = link as? AndroidRingLink {
            androidLink.setPreWriteGuard { request in
                if case .setTime = request.command, clockMarkFailure.consumeFailed() {
                    return "clock_state_save_failed"
                }
                return nil
            }
        }
        defer {
            if let androidLink = link as? AndroidRingLink {
                androidLink.setPreWriteGuard(nil)
            }
        }

        let engine = SyncEngine(
            link: link,
            history: history,
            buildMode: Self.buildMode,
            settingsWrites: profile != nil,
            markerMode: { Self.buildMode },
            wallNow: { Self.phoneNow(at: now(), timeZone: timeZone).wall },
            ringClock: RingClockZone(
                ringOffsetSeconds: clockBefore.ringOffsetSeconds,
                phoneNow: { Self.phoneNow(at: now(), timeZone: timeZone) }
            ),
            timeouts: timeouts,
            onProgress: progress,
            onClockWrite: { write in
                do {
                    try stateStore.recordClockWrite(
                        write,
                        before: clockBefore,
                        pin: pin,
                        currentPhoneBindingTag: bindingTag
                    )
                } catch {
                    if write.outcome == .sending {
                        clockMarkFailure.markFailed()
                    }
                }
            },
            onZoneLost: {
                try? stateStore.forgetRingZone()
            }
        )
        running.set(engine)
        defer { running.set(nil) }

        let options: SyncOptions
        if case .steps(let yesterday) = scope {
            options = SyncOptions.stepsOnly(yesterday: yesterday, trigger: trigger)
        } else {
            options = SyncOptions(
                scope: scope,
                liveOpen: false,
                readSettings: true,
                settingsProfile: profile,
                setClock: stateStore.clockDue(
                    now: startedInstant,
                    timeZone: timeZone,
                    pin: pin,
                    currentPhoneBindingTag: bindingTag
                ),
                rereadNight: rereadNight,
                trigger: trigger
            )
        }
        return await engine.run(options)
    }
}

/// Thread-safe handle to the currently running `SyncEngine` (mirrors `RunningEngine` in `PhoneRingStore.swift`).
public final class AndroidRunningEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: SyncEngine?

    public init() {}

    public func set(_ engine: SyncEngine?) {
        lock.withLock { self.engine = engine }
    }

    public func cancel() {
        let current = lock.withLock { engine }
        current?.cancel()
    }
}
