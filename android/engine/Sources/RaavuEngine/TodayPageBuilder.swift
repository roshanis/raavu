import Foundation
import RingDiaryCore
import RingKit
import RingScores
import RingStore
import RingTime

/// Builds the complete `TodayPageSnapshot` JSON payload for one day on Android in a single Swift
/// call, so Kotlin lays out values and formats nothing that `RingDiaryCore` already formats.
///
/// Pieces mirrored from `ios/RingDiary` instead of moving them while 0.7.3 changes the iPhone app:
/// - `DailyScores.readinessBasis` / `sleepBasis`, `ScoreBlock`, `NightBlock`, `VitalBlock`,
///   `ChartPoint` gap segmentation (> 90 min), `TrendDay`, `BatteryPage`, `DayPage.tonightBedtime`:
///   mirrors `ios/RingDiary/RingDiary/DashboardData.swift`.
/// - `PhoneRingStore.dashboardIndex(now:)` + `dayPage(_:)` + `SleepTimes.read(file)` (lines 70-79, 156):
///   mirrors `ios/RingDiary/RingDiary/PhoneRingStore.swift`.
/// - `TodayView.dayCards`, `TodayView.shownMoment`, `TodayView.noneContent`, `MomentCards`,
///   `ScoreHero`, `ScoreDetailCard`, `LastNightCard`, `VitalsCard`, `ActivityCard`, `ThroughTheDayCard`:
///   mirrors `ios/RingDiary/RingDiary/TodayView.swift`, `MomentCards.swift`, `DashboardCards.swift`.
/// - `niceDomain` / `threeTicks`: mirrors `ios/RingDiary/RingDiary/DesignSystem.swift`.
public enum TodayPageBuilder {
    /// Serializes `ClockText.style` updates while formatting strings for one snapshot.
    /// Strictly a leaf lock: never acquire `AndroidSyncController.lock` while holding `formatLock`.
    internal static let formatLock = NSLock()
    private static let generationLock = NSLock()
    private static let revisionLock = NSLock()
    private static var generationCounter: Int64 = 0

    /// Allowed 0.7.5 Today card slots (omits left-out check-in, experiments, daily timeline, and tags).
    private static let allowedSlots: Set<TodayMoment.Slot> = [
        .hero, .nudges, .drift,
        .readiness, .sleep, .activityScore,
        .night, .vitals, .activity, .day,
        .stepsNow, .yourDay, .lightsOut, .battery,
    ]

    /// Gap length that breaks chart lines (> 90 minutes, mirrors `DashboardDates.gapSeconds`).
    private static let gapSeconds: TimeInterval = 90 * 60

    private static func nextGeneration() -> Int64 {
        generationLock.withLock {
            generationCounter += 1
            return generationCounter
        }
    }

    /// Context passed by the sync controller or read directly from `AndroidStateStore`.
    public struct SyncContext: Sendable {
        public let hasRing: Bool
        public let isSyncing: Bool
        public let syncStageLabel: String?
        public let syncProblemCode: String?
        public let syncProblemText: String?
        public let lastSync: StoredLastSync?
        public let syncLog: PhoneSyncLog
        public let loggingIsOn: Bool?
        public let clockSent: Bool
        public let wakeMinute: Int
        public let openCards: String
        public let batterySince: WallMinute?
        public let stateErrorCode: String?
        public let stateErrorMessage: String?
        public let dataGeneration: Int

        public init(
            hasRing: Bool = false,
            isSyncing: Bool = false,
            syncStageLabel: String? = nil,
            syncProblemCode: String? = nil,
            syncProblemText: String? = nil,
            lastSync: StoredLastSync? = nil,
            syncLog: PhoneSyncLog = PhoneSyncLog(),
            loggingIsOn: Bool? = nil,
            clockSent: Bool = false,
            wakeMinute: Int = AutoSyncPolicy.defaultWakeMinute,
            openCards: String = "",
            batterySince: WallMinute? = nil,
            stateErrorCode: String? = nil,
            stateErrorMessage: String? = nil,
            dataGeneration: Int = 0
        ) {
            self.hasRing = hasRing
            self.isSyncing = isSyncing
            self.syncStageLabel = syncStageLabel
            self.syncProblemCode = syncProblemCode
            self.syncProblemText = syncProblemText
            self.lastSync = lastSync
            self.syncLog = syncLog
            self.loggingIsOn = loggingIsOn
            self.clockSent = clockSent
            self.wakeMinute = AutoSyncPolicy.forWake(wakeMinute).wakeMinute
            self.openCards = openCards
            self.batterySince = batterySince
            self.stateErrorCode = stateErrorCode
            self.stateErrorMessage = stateErrorMessage
            self.dataGeneration = dataGeneration
        }
    }

    // MARK: - Public entry points

    /// Builds a `TodayPageSnapshot` from `storageDir` and `dbPath`.
    /// When `liveController` matches `dbPath`, reads through its concurrent WAL `AndroidRingStore`
    /// so Today keeps working cleanly while a sync is in progress.
    public static func build(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        timeZoneID: String,
        nowUnixSeconds: Int64,
        momentNowUnixSeconds: Int64,
        heldNeedMinutes: Int? = nil,
        holdEmptyNeed: Bool = false,
        use24HourClock: Bool,
        useImperialUnits: Bool,
        alwaysOpen: Bool,
        sameOrderAllDay: Bool = false,
        localeID: String = "",
        isSampleData: Bool = false,
        installedBuild: String = "",
        liveController: AndroidSyncController? = nil,
        afterHistoryRead: ((Int) -> Void)? = nil
    ) -> EngineEnvelope<TodayPageSnapshot> {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty, !trimmedDB.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage or database path is empty.")
        }
        guard let timeZone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return .failure(code: "invalid_timezone", message: "A valid IANA or GMT offset time zone identifier is required.")
        }

        let trimmedDay = dayISO.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedDay: RingDay?
        if trimmedDay.isEmpty {
            requestedDay = nil
        } else {
            guard let parsed = RingDay(iso: trimmedDay) else {
                return .failure(code: "invalid_day", message: "Day must use YYYY-MM-DD format.")
            }
            requestedDay = parsed
        }

        let now = nowUnixSeconds > 0 ? Date(timeIntervalSince1970: TimeInterval(nowUnixSeconds)) : Date()
        let momentNow = momentNowUnixSeconds > 0
            ? Date(timeIntervalSince1970: TimeInterval(momentNowUnixSeconds))
            : now
        let settingsFileState = AndroidSettingsStore.read(storageDir: trimmedStorage)
        let appSettings = settingsFileState.effectiveSettings
        let units: UnitSystem = appSettings.effectiveUnits(phoneUseImperial: useImperialUnits)
        let look: AmbientLook.Look = appSettings.resolvedLook
        let effectiveAlwaysOpen = alwaysOpen || !appSettings.foldCards
        let effectiveSameOrder = sameOrderAllDay || appSettings.sameOrderAllDay
        let effectiveOwnSleepNeed = appSettings.ownSleepNeedMinutes
        let locale = AndroidWording.resolveLocale(localeID)

        // Sample sync context and history together, retrying if the live controller's dataGeneration
        // advances mid-read so newly stored rows are never paired with an older read time.
        var syncContext: SyncContext
        var historyData: TodayHistoryData?
        let useLive = (liveController != nil && liveController!.dbPath == trimmedDB)

        func readContext() -> SyncContext {
            if useLive, let liveController {
                return liveController.todaySyncContext()
            }
            return readSyncContextFromDisk(storageDir: trimmedStorage)
        }

        syncContext = readContext()

        // Privacy mode (Promise P2): omit all scores, readings, moments, tints, and explainers.
        if DisplayPreferences.privacyCover(enabled: appSettings.privacyMode) != nil {
            let cover = settingsFileState.privacyCoverPayload()
            let privacyBattery = RingBatteryBuilder.fetch(
                storageDir: trimmedStorage,
                dbPath: trimmedDB,
                timeZoneID: timeZoneID,
                nowUnixSeconds: nowUnixSeconds,
                use24HourClock: use24HourClock,
                localeID: localeID,
                liveController: liveController
            ).data
            return .success(buildEmptySnapshot(
                emptyState: "privacy_mode",
                emptyTitle: "Today",
                emptyMessage: cover.detail,
                emptyDetail: nil,
                emptySpinning: false,
                emptyActionLabel: nil,
                emptySecondaryActionLabel: nil,
                privacyCover: cover,
                compactDashboard: appSettings.compactDashboard,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: nil,
                ringBattery: privacyBattery,
                includeExplainers: false,
                includeFooter: false
            ))
        }

        // If the state store itself was written by a newer version, surface that immediately.
        if syncContext.stateErrorCode == "newer_format" {
            let msg = AndroidWording.syncProblemText(for: .dataFromNewerVersion)
                ?? "Your ring history was saved by a newer version of Raavu. Update Raavu to open it. Nothing was changed."
            return .success(buildEmptySnapshot(
                emptyState: "newer_version",
                emptyTitle: "Today",
                emptyMessage: msg,
                emptyDetail: nil,
                emptySpinning: false,
                emptyActionLabel: nil,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: msg
            ))
        }

        // Read database history paired with the `SyncContext` (and `PageData`) captured BEFORE the
        // read started. If `dataGeneration` advances mid-read, retry from a fresh pre-read context
        // (up to 3 attempts), and never overwrite `syncContext` after a read without re-reading the
        // rows: a newer sync's `stepsReadAt` must never judge an older page read (`PageData.stepsAsOf`).
        do {
            for attempt in 0..<3 {
                let attemptContext = (attempt == 0) ? syncContext : readContext()
                if useLive, let liveController {
                    let read = try liveController.readTodayHistorySync(
                        requestedDay: requestedDay,
                        now: now,
                        timeZone: timeZone,
                        batterySince: attemptContext.batterySince,
                        ownSleepNeed: effectiveOwnSleepNeed
                    )
                    afterHistoryRead?(attempt)
                    let genAfter = liveController.currentDataGeneration()
                    syncContext = attemptContext
                    historyData = read
                    if genAfter == attemptContext.dataGeneration {
                        break
                    }
                } else {
                    syncContext = attemptContext
                    historyData = try readStandaloneHistory(
                        dbPath: trimmedDB,
                        requestedDay: requestedDay,
                        now: now,
                        timeZone: timeZone,
                        batterySince: attemptContext.batterySince,
                        ownSleepNeed: effectiveOwnSleepNeed
                    )
                    break
                }
            }
        } catch is RingSchemaError {
            let msg = AndroidWording.syncProblemText(for: .dataFromNewerVersion)
                ?? "Your ring history was saved by a newer version of Raavu. Update Raavu to open it. Nothing was changed."
            return .success(buildEmptySnapshot(
                emptyState: "newer_version",
                emptyTitle: "Today",
                emptyMessage: msg,
                emptyDetail: nil,
                emptySpinning: false,
                emptyActionLabel: nil,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: msg
            ))
        } catch AndroidRingStore.StoreError.newerVersion {
            let msg = AndroidWording.syncProblemText(for: .dataFromNewerVersion)
                ?? "Your ring history was saved by a newer version of Raavu. Update Raavu to open it. Nothing was changed."
            return .success(buildEmptySnapshot(
                emptyState: "newer_version",
                emptyTitle: "Today",
                emptyMessage: msg,
                emptyDetail: nil,
                emptySpinning: false,
                emptyActionLabel: nil,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: msg
            ))
        } catch AndroidRingStore.StoreError.busy {
            return .success(buildEmptySnapshot(
                emptyState: "first_sync_running",
                emptyTitle: "Today",
                emptyMessage: "Your ring is syncing… this day appears when it ends.",
                emptyDetail: syncContext.syncStageLabel,
                emptySpinning: true,
                emptyActionLabel: nil,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: syncContext.syncProblemText
            ))
        } catch {
            let msg = AndroidWording.syncProblemText(for: .cannotOpenData)
                ?? "Couldn't read your ring data just now. Pull down to try again."
            return .success(buildEmptySnapshot(
                emptyState: "cannot_open_data",
                emptyTitle: "Today",
                emptyMessage: "Couldn't read your ring data just now. Pull down to try again.",
                emptyDetail: nil,
                emptySpinning: false,
                emptyActionLabel: nil,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: msg
            ))
        }

        guard let historyData else {
            return .failure(code: "read_failed", message: "Could not read ring history.")
        }

        // If the database holds no readings at all yet, return the exact FirstSetup empty state.
        if !historyData.hasReadings {
            let firstSync = FirstSetup.FirstSync(
                running: syncContext.isSyncing,
                stepsOnly: false,
                readInWhole: syncContext.syncLog.lastFullSync != nil,
                loggingIsOn: syncContext.loggingIsOn,
                timeSent: syncContext.clockSent
            )
            let emptyMessage = FirstSetup.firstDay(hasRing: syncContext.hasRing, sync: firstSync)
            let stateKey: String
            let actionLabel: String?
            let secondaryActionLabel: String?
            if !syncContext.hasRing {
                stateKey = "no_ring"
                actionLabel = FirstSetup.haveRing
                secondaryActionLabel = ExampleMorning.open
            } else if syncContext.isSyncing {
                stateKey = "first_sync_running"
                actionLabel = nil
                secondaryActionLabel = nil
            } else {
                stateKey = "no_data_yet"
                actionLabel = nil
                secondaryActionLabel = nil
            }
            let emptyRingBattery = formatLock.withLock {
                let previousStyle = ClockText.style
                ClockText.style = use24HourClock ? .hours24 : .hours12
                defer { ClockText.style = previousStyle }
                return RingBatteryBuilder.build(
                    battery: historyData.battery,
                    lastSync: syncContext.lastSync,
                    now: now,
                    timeZone: timeZone,
                    locale: locale
                )
            }
            return .success(buildEmptySnapshot(
                emptyState: stateKey,
                emptyTitle: "Today",
                emptyMessage: emptyMessage,
                emptyDetail: syncContext.isSyncing ? syncContext.syncStageLabel : nil,
                emptySpinning: syncContext.isSyncing,
                emptyActionLabel: actionLabel,
                emptySecondaryActionLabel: secondaryActionLabel,
                compactDashboard: appSettings.compactDashboard,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: syncContext.syncProblemText,
                ringBattery: emptyRingBattery
            ))
        }

        // Record & look up score revisions beside ring.db (strictly outside formatLock, skipping
        // sample data and in-flight syncs, mirroring DashboardModel.swift:153-187).
        let activeRevision: ScoreRevision? = resolveScoreRevision(
            dbPath: trimmedDB,
            data: historyData,
            now: now,
            timeZone: timeZone,
            isSampleData: isSampleData,
            isSyncing: syncContext.isSyncing,
            installedBuild: installedBuild
        )

        let pageData = PageData(
            version: syncContext.dataGeneration,
            stepsReadAt: historyData.inFlightStepsReadAt ?? syncContext.syncLog.stepsReadAt
        )

        return .success(formatLock.withLock {
            let previousStyle = ClockText.style
            ClockText.style = use24HourClock ? .hours24 : .hours12
            defer { ClockText.style = previousStyle }
            return assemblePage(
                data: historyData,
                pageData: pageData,
                sync: syncContext,
                settings: appSettings,
                now: now,
                momentNow: momentNow,
                heldNeedMinutes: heldNeedMinutes,
                holdEmptyNeed: holdEmptyNeed,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                units: units,
                look: look,
                locale: locale,
                alwaysOpen: effectiveAlwaysOpen,
                sameOrderAllDay: effectiveSameOrder,
                scoreRevision: activeRevision
            )
        })
    }

    public static func toggleCardFold(storageDir: String, cardKey: String) -> EngineEnvelope<CardFoldPayload> {
        guard !storageDir.utf8.contains(0), !cardKey.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path or card key contains an embedded NUL byte.")
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = cardKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty, !trimmedKey.isEmpty else {
            return .failure(code: "invalid_input", message: "Storage directory and card key must not be empty.")
        }
        do {
            // Update active controller's store if configured for the same directory so in-memory
            // state stays in lockstep with disk.
            if let live = AndroidSyncRuntime.activeControllerFor(storageDir: trimmedStorage) {
                let updated = try live.stateStore.toggleCardFold(trimmedKey)
                let openSet = CardFolding.open(in: updated)
                let ordered = CardFolding.cards.map(\.key).filter { openSet.contains($0) }
                return .success(CardFoldPayload(cardKey: trimmedKey, isOpen: openSet.contains(trimmedKey), openCards: ordered))
            }
            let store = try AndroidStateStore(storageDir: trimmedStorage)
            let updated = try store.toggleCardFold(trimmedKey)
            let openSet = CardFolding.open(in: updated)
            let ordered = CardFolding.cards.map(\.key).filter { openSet.contains($0) }
            return .success(CardFoldPayload(cardKey: trimmedKey, isOpen: openSet.contains(trimmedKey), openCards: ordered))
        } catch let err as AndroidStateStoreError {
            let code: String
            switch err {
            case .newerVersion: code = "newer_format"
            case .invalidPath: code = "invalid_path"
            case .corrupt, .ioFailed, .missingPhoneBindingTag, .bindingTagMismatch: code = "state_store_error"
            }
            return .failure(code: code, message: err.description)
        } catch {
            return .failure(code: "state_store_error", message: String(describing: error))
        }
    }

    // MARK: - Standalone DB & State Helpers

    private static func readSyncContextFromDisk(storageDir: String) -> SyncContext {
        do {
            let store = try AndroidStateStore(storageDir: storageDir)
            let s = store.state
            return SyncContext(
                hasRing: s.pinnedRing != nil,
                isSyncing: false,
                syncStageLabel: nil,
                syncProblemCode: nil,
                syncProblemText: nil,
                lastSync: s.lastSync,
                syncLog: s.syncLog,
                loggingIsOn: s.loggingIsOn,
                clockSent: !s.clockSetLog.isEmpty || s.clockSetDay != nil,
                wakeMinute: s.wakeMinute,
                openCards: s.openCards,
                batterySince: s.batterySinceISO.flatMap(WallMinute.init(iso:))
            )
        } catch let err as AndroidStateStoreError {
            let code: String
            switch err {
            case .newerVersion: code = "newer_format"
            default: code = "state_store_error"
            }
            return SyncContext(stateErrorCode: code, stateErrorMessage: err.description)
        } catch {
            return SyncContext(stateErrorCode: "state_store_error", stateErrorMessage: String(describing: error))
        }
    }

    private static func readStandaloneHistory(
        dbPath: String,
        requestedDay: RingDay?,
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?,
        ownSleepNeed: Int?
    ) throws -> TodayHistoryData {
        EngineBridge.dbLock.lock()
        defer { EngineBridge.dbLock.unlock() }

        return try AndroidDataGateBarrier.withAccess {
            let history = try RingHistory(path: dbPath)
            // Mirror PhoneRingStore.open(): load corrected sleep times (lines 70-79, 156) and try WAL.
            history.sleepTimes = AndroidRingStore.loadSleepTimes(besideDatabase: dbPath)
            _ = try? history.database.enableWAL()
            return try AndroidRingStore.extractTodayData(
                from: history,
                requestedDay: requestedDay,
                now: now,
                timeZone: timeZone,
                batterySince: batterySince,
                ownSleepNeed: ownSleepNeed
            )
        }
    }

    // MARK: - Score revisions (`score-revisions.json` beside `ring.db`)

    private static func resolveScoreRevision(
        dbPath: String,
        data: TodayHistoryData,
        now: Date,
        timeZone: TimeZone,
        isSampleData: Bool,
        isSyncing: Bool,
        installedBuild: String
    ) -> ScoreRevision? {
        guard !isSampleData else { return nil }
        let url = URL(fileURLWithPath: dbPath)
            .deletingLastPathComponent()
            .appendingPathComponent(ScoreRevisionFile.name, isDirectory: false)
        let selectedISO = data.selectedDay.iso
        return revisionLock.withLock {
            guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
                return nil
            }
            let was = ScoreRevisionFile.read(url)
            guard var log = was.shownLog else { return nil }
            guard !isSyncing, data.selectedEntry.hasData else {
                return log.revision(for: selectedISO)
            }
            let entry = data.selectedEntry
            let stageMap = Dictionary(entry.stageTotals.map { ($0.stage, $0.minutes) }, uniquingKeysWith: { _, last in last })
            let asleepTotal = (stageMap["light"] ?? 0) + (stageMap["deep"] ?? 0) + (stageMap["rem"] ?? 0)
            let trimmedBuild = installedBuild.trimmingCharacters(in: .whitespacesAndNewlines)
            let snap = ScoreRevisionSnapshot(
                day: selectedISO,
                sleepScore: entry.scores.sleep.score,
                readinessScore: entry.scores.readiness.score,
                asleepMinutes: asleepTotal > 0 ? asleepTotal : nil,
                remMinutes: stageMap["rem"],
                deepMinutes: stageMap["deep"],
                inBedMinutes: entry.night?.lengthMinutes,
                recordedAt: String(WallClock.isoMinute(now, timeZone: timeZone).suffix(5)),
                build: trimmedBuild.isEmpty ? nil : trimmedBuild,
                correction: data.correctionStamp
            )
            let res = log.record(snap)
            if res.changed {
                _ = try? AndroidDataGateBarrier.withAccess {
                    try ScoreRevisionFile.save(log, to: url, was: was)
                }
            }
            return log.revision(for: selectedISO)
        }
    }

    // MARK: - Empty Snapshot

    private static func buildEmptySnapshot(
        emptyState: String,
        emptyTitle: String,
        emptyMessage: String,
        emptyDetail: String?,
        emptySpinning: Bool,
        emptyActionLabel: String?,
        emptySecondaryActionLabel: String? = nil,
        privacyCover: PrivacyCoverPayload? = nil,
        compactDashboard: Bool = false,
        now: Date,
        timeZone: TimeZone,
        use24HourClock: Bool,
        locale: Locale = .current,
        lastSync: StoredLastSync? = nil,
        syncProblemText: String?,
        ringBattery: RingBatteryPayload? = nil,
        includeExplainers: Bool = true,
        includeFooter: Bool = true
    ) -> TodayPageSnapshot {
        let todayISO = WallClock.today(timeZone: timeZone, now: now)
        return formatLock.withLock {
            let previousStyle = ClockText.style
            ClockText.style = use24HourClock ? .hours24 : .hours12
            defer { ClockText.style = previousStyle }
            let effectiveBattery = ringBattery ?? RingBatteryBuilder.buildEmpty(
                lastSync: lastSync,
                now: now,
                timeZone: timeZone,
                locale: locale
            )
            return TodayPageSnapshot(
                snapshotGeneration: nextGeneration(),
                emptyState: emptyState,
                emptyTitle: emptyTitle,
                emptyMessage: emptyMessage,
                emptyDetail: emptyDetail,
                emptySpinning: emptySpinning,
                emptyActionLabel: emptyActionLabel,
                emptySecondaryActionLabel: emptySecondaryActionLabel,
                privacyCover: privacyCover,
                compactDashboard: compactDashboard,
                sqliteVersion: RingSchema.sqliteVersion,
                calibrating: false,
                readinessNights: 0,
                use24HourClock: use24HourClock,
                momentSleepNeedMinutes: nil,
                todayIso: todayISO,
                selectedIso: todayISO,
                selectedLongDay: DashboardWording.longDay(todayISO, locale: locale),
                isToday: true,
                hasData: false,
                availableDays: [],
                headerTitle: emptyTitle,
                barTitle: emptyTitle,
                headerSubtitle: nil,
                canJumpToToday: false,
                moment: nil,
                nightPageDefault: false,
                momentSymbol: nil,
                momentGlow: nil,
                showUpdating: emptySpinning,
                syncProblemText: syncProblemText,
                heroFolds: false,
                morningFoldTitle: TodayMoment.morningTitle,
                morningFoldLine: nil,
                backToNightLabel: TodayMoment.backToNight,
                slots: [],
                hero: nil,
                stepsNow: nil,
                yourDay: nil,
                tonight: nil,
                tonightBattery: nil,
                nightPage: nil,
                nudges: [],
                drift: nil,
                scoreRevision: nil,
                scoreCards: [:],
                lastNight: nil,
                vitals: nil,
                activity: nil,
                throughTheDay: nil,
                ringBattery: effectiveBattery,
                explainers: includeExplainers ? AndroidExplainers.allPayloads() : [:],
                footerLines: includeFooter ? Self.footerLines : []
            )
        }
    }

    private static let footerLines: [String] = [
        "Scores are simple documented estimates, not any ring maker's own. Sleep stages come from the ring.",
        Wording.notMedical,
    ]

    // MARK: - Full Page Assembly (mirrors DashboardData.swift + TodayView.swift + MomentCards.swift + DashboardCards.swift)

    private static func assemblePage(
        data: TodayHistoryData,
        pageData: PageData,
        sync: SyncContext,
        settings: AndroidAppSettings,
        now: Date,
        momentNow: Date,
        heldNeedMinutes: Int?,
        holdEmptyNeed: Bool,
        timeZone: TimeZone,
        use24HourClock: Bool,
        units: UnitSystem,
        look: AmbientLook.Look,
        locale: Locale,
        alwaysOpen: Bool,
        sameOrderAllDay: Bool,
        scoreRevision: ScoreRevision?
    ) -> TodayPageSnapshot {
        let todayISO = data.today.iso
        let selectedISO = data.selectedDay.iso
        let isToday = (selectedISO == todayISO)
        let entry = data.selectedEntry
        let scores = entry.scores
        let effectiveWakeMinute = settings.wakeMinute

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let nowComps = cal.dateComponents([.hour, .minute], from: now)
        let nowMinute = (nowComps.hour ?? 0) * 60 + (nowComps.minute ?? 0)
        let nowHourDouble = Double(nowMinute) / 60.0

        let momentComps = cal.dateComponents([.hour, .minute], from: momentNow)
        let momentMinute = (momentComps.hour ?? 0) * 60 + (momentComps.minute ?? 0)

        // Hold either a specific need (N minutes) or an explicitly held "none" (holdEmptyNeed == true,
        // mirroring `momentNeedDay == page.iso ? momentNeed : page.balance?.needMinutes` in TodayView.swift).
        let effectiveMomentNeed: Int?
        if let held = heldNeedMinutes {
            effectiveMomentNeed = held
        } else if holdEmptyNeed {
            effectiveMomentNeed = nil
        } else {
            effectiveMomentNeed = data.sleepBalance?.needMinutes
        }
        let moment: TodayMoment.Moment? = isToday
            ? TodayMoment.moment(
                minuteOfDay: momentMinute,
                wakeMinute: effectiveWakeMinute,
                needMinutes: effectiveMomentNeed,
                sameOrderAllDay: sameOrderAllDay
            )
            : nil

        let barTitle = DashboardWording.dayTitle(selectedISO, today: todayISO, locale: locale)
        let headerTitle = TodayMoment.title(moment) ?? barTitle
        let momentSymbol = TodayMoment.symbol(moment)

        // Synced clock & subtitle (mirrors TodayView.phoneContent + syncedClock).
        let syncedClock: String? = sync.lastSync.map { last in
            let date = Date(timeIntervalSince1970: last.atUnixSeconds)
            let full = RingWording.lastSynced(date, battery: nil, now: now, calendar: cal, locale: locale)
            let prefix = "Last synced "
            return full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : full
        }
        let headerSubtitle: String? = {
            if sync.isSyncing && isToday, let stage = sync.syncStageLabel, !stage.isEmpty {
                let long = DashboardWording.longDay(selectedISO, locale: locale)
                return barTitle == long ? stage : "\(long) · \(stage)"
            }
            return DashboardWording.daySubtitle(
                selectedISO,
                today: todayISO,
                synced: syncedClock,
                updating: sync.isSyncing,
                locale: locale
            )
        }()

        // Available days list strictly from `dashboardDays(through: today)` (never appends invalid/future dates).
        let dayISOs = data.dashboardDays.map(\.date.iso)
        let availableDays: [TodayDayChoicePayload] = dayISOs.map { iso in
            TodayDayChoicePayload(
                iso: iso,
                title: DashboardWording.dayTitle(iso, today: todayISO, locale: locale),
                longDay: DashboardWording.longDay(iso, locale: locale)
            )
        }
        let canJumpToToday = !isToday && dayISOs.contains(todayISO)

        // Steps read-at timestamp from THIS page's `PageData` (mirrors TodayView.swift using `dash.pageData.stepsAsOf`).
        let stepsReadDate: Date? = pageData.stepsReadAt
        let stepsReadWallISO: String? = pageData.stepsAsOf(in: timeZone)
        let stepsAsOfDate: Date? = {
            guard let readDate = stepsReadDate, let iso = stepsReadWallISO else { return nil }
            let readDay = String(iso.prefix(10))
            return DashboardWording.stepsAsOfShown(readDay: readDay, day: selectedISO, today: todayISO) ? readDate : nil
        }()
        let activityInProgress = DashboardWording.activityInProgress(
            day: selectedISO,
            today: todayISO,
            stepsReadAt: stepsReadWallISO
        )
        let activityLabel = DashboardWording.scoreBand(scores.activity.score, inProgress: activityInProgress)

        // Build TrendDay summaries from `dashboardDays` for UsualComparison, OvernightChange, ScoreComparison.
        let trendSummaries = data.dashboardDays.map { TrendDaySummary($0) }
        let usualWindowLoaded = UsualComparison.windowIsLoaded(
            day: selectedISO,
            today: todayISO,
            loadedDays: DashboardDay.defaultDays
        )

        // Score blocks (mirrors DashboardData.swift ScoreBlock).
        let readinessBlock = makeScoreBlock(
            score: scores.readiness.score,
            parts: scores.readiness.parts,
            insight: entry.insights.readiness,
            notes: entry.rangeText,
            methodTitle: DashboardWording.readinessMethodTitle,
            method: DashboardWording.readinessMethod,
            flagged: scores.readiness.ranges.map { Scores.flaggedParts($0) } ?? [],
            confidence: ScoreConfidence.readiness(
                score: scores.readiness.score,
                parts: scores.readiness.parts,
                calibrating: scores.readiness.calibrating
            ),
            basis: readinessBasis(scores)
        )
        let sleepBlock = makeScoreBlock(
            score: scores.sleep.score,
            parts: scores.sleep.parts,
            insight: entry.insights.sleep,
            basis: sleepBasis(scores)
        )
        let activityBlock = makeScoreBlock(
            score: scores.activity.score,
            parts: scores.activity.parts,
            insight: DashboardWording.activityInsight(entry.insights.activity)
        )

        // Vitals (mirrors DashboardData.swift VitalBlock + DashboardCards.swift hideStress).
        let allVitalsList = buildVitals(entry: entry, isToday: isToday, units: units, hideStress: false)
        let vitalsList = settings.hideStress ? allVitalsList.filter { $0.kind != VitalKind.stress.rawValue } : allVitalsList
        let stripVitals = VitalKind.strip.compactMap { kind in
            allVitalsList.first { $0.kind == kind.rawValue }
        }

        // Dynamic daily target (mirrors ActivityCard.dailyTarget & YourDayCard).
        let dailyTarget = DynamicDailyTarget.forDayIfReady(
            readiness: readinessBlock.score,
            flagged: entry.bodySignals || !readinessBlock.flagged.isEmpty,
            earlyWarning: entry.drift != nil
        )

        // Tonight's bedtime (mirrors DayPage.tonightBedtime in DashboardData.swift).
        let tonightBedtimeLine = computeTonightBedtime(
            entry: entry,
            balance: data.sleepBalance,
            wakeMinute: isToday ? effectiveWakeMinute : nil
        )

        // Ring battery line for evening & night (mirrors TodayView.tonightBattery).
        let batteryMinutesSince: Int? = {
            guard let readingTime = data.battery.lastReadingTime,
                  let nowWall = WallMinute(instant: now, timeZone: timeZone) else { return nil }
            return nowWall.minutes(since: readingTime)
        }()
        let batteryPercent = data.battery.lastPercent ?? sync.lastSync?.battery
        let batteryLine = TodayMoment.batteryLine(
            percent: batteryPercent,
            hoursLeft: data.battery.projection.hoursLeft,
            minutesSinceReading: batteryMinutesSince,
            minutesToWake: TodayMoment.minutesUntil(effectiveWakeMinute, from: nowMinute)
        )

        // Hero payload.
        let heroPayload = buildHero(
            heading: TodayMoment.heroFolds(moment) ? TodayMoment.morningTitle : barTitle,
            dayISO: selectedISO,
            todayISO: todayISO,
            isToday: isToday,
            readiness: readinessBlock,
            sleep: sleepBlock,
            activity: activityBlock,
            activityLabel: activityLabel,
            steps: scores.metrics.steps,
            stepsAsOf: stepsAsOfDate,
            timeZone: timeZone,
            trends: trendSummaries,
            usualWindowLoaded: usualWindowLoaded,
            stripVitals: stripVitals,
            noteText: data.noteText,
            calibratingNights: scores.readiness.calibrating ? scores.readiness.nights : nil,
            minuteOfDay: isToday ? nowMinute : nil,
            look: look
        )

        // Score detail cards (no "Why this score?" button on detail cards — matches iPhone ScoreDetailCard).
        let readinessLabel = DashboardWording.scoreLabel(readinessBlock.score)
        let sleepLabel = DashboardWording.scoreLabel(sleepBlock.score)

        let scoreCards: [String: TodayScoreDetailPayload] = [
            "Readiness": buildScoreDetail(
                title: "Readiness",
                block: readinessBlock,
                colorKey: "readiness",
                label: readinessLabel,
                inProgress: false
            ),
            "Sleep": buildScoreDetail(
                title: "Sleep",
                block: sleepBlock,
                colorKey: "sleep",
                label: sleepLabel,
                inProgress: false
            ),
            "Activity": buildScoreDetail(
                title: "Activity",
                block: activityBlock,
                colorKey: "activity",
                label: activityLabel.text,
                inProgress: activityLabel.muted
            ),
        ]

        // Moment cards: StepsNow (Day), YourDay (Evening), Tonight (Evening), BatteryRow (Evening), NightPage (Night).
        let stepsNowPayload: TodayStepsNowPayload? = isToday
            ? buildStepsNow(
                dayISO: selectedISO,
                steps: scores.metrics.steps,
                activeHours: scores.metrics.activeHours,
                hourly: data.intraday.stepsHourly,
                stepHistory: data.stepHistory,
                stepsAsOf: stepsAsOfDate,
                nowMinute: nowMinute,
                timeZone: timeZone
            )
            : nil

        let yourDayPayload: TodayYourDayPayload? = isToday
            ? buildYourDay(
                dayISO: selectedISO,
                steps: scores.metrics.steps,
                activeHours: scores.metrics.activeHours,
                hourly: data.intraday.stepsHourly,
                stepHistory: data.stepHistory,
                activityScore: scores.activity.score,
                activityInProgress: activityLabel.muted,
                stepsAsOf: stepsAsOfDate,
                timeZone: timeZone
            )
            : nil

        let tonightPayload: TodayTonightPayload? = tonightBedtimeLine.map { line in
            let window = TodayMoment.bedWindow(bedMinute: line.minute, wakeMinute: effectiveWakeMinute)
            let caption = AndroidWording.tonightBedtimeCaption(from: line.caption)
            return TodayTonightPayload(
                title: TodayMoment.tonightTitle,
                bedWindow: window,
                caption: caption,
                spoken: "\(TodayMoment.tonightTitle), \(window). \(caption)"
            )
        }

        let tonightBatteryPayload: TodayBatteryRowPayload? = batteryLine.map {
            TodayBatteryRowPayload(title: TodayMoment.batteryTitle, line: $0)
        }

        let nightPagePayload: TodayNightPagePayload? = (moment == .night)
            ? TodayNightPagePayload(
                title: TodayMoment.nightTitle,
                line: TodayMoment.nightLine,
                wakeTitle: TodayMoment.wakeTitle,
                wakeLine: TodayMoment.wakeLine(wakeMinute: effectiveWakeMinute),
                batteryTitle: TodayMoment.batteryTitle,
                batteryLine: batteryLine,
                showNumbersLabel: TodayMoment.showNumbers
            )
            : nil

        // Nudges (mirrors TodayView.dayCards case .nudges).
        let nudges: [TodayNudgePayload] = {
            guard isToday else { return [] }
            let daysSinceSync: Int? = sync.lastSync.map {
                Int(now.timeIntervalSince(Date(timeIntervalSince1970: $0.atUnixSeconds)) / 86_400)
            }
            let isCharging = SmartNudgePolicy.chargingConfirmed(
                latestCharging: data.battery.lastCharging,
                minutesSinceReading: batteryMinutesSince
            )
            return SmartNudgePolicy.evaluate(
                nowMinute: nowMinute,
                wakeMinute: effectiveWakeMinute,
                batteryPercent: batteryPercent,
                isCharging: isCharging,
                hoursLeft: data.battery.projection.hoursLeft,
                daysSinceLastSync: daysSinceSync
            ).map { TodayNudgePayload(id: $0.id, symbol: $0.symbol, message: $0.message) }
        }()

        // Body drift card (mirrors BodyDriftCard.swift).
        let driftPayload: TodayDriftPayload? = entry.drift.map { d in
            let signalLines = d.signals.map(\.words)
            let doc = d.doctorLine.isEmpty ? nil : d.doctorLine
            let note = "Compared with your own usual from the 4 weeks before. Not a medical device."
            let spoken = (["Your last few nights", d.headline] + (doc.map { [$0] } ?? []) + signalLines + [note])
                .joined(separator: ". ")
            return TodayDriftPayload(
                title: "Your last few nights",
                headline: d.headline,
                whatChangedTitle: "What changed",
                signals: signalLines,
                doctorLine: doc,
                comparisonNote: note,
                spoken: spoken
            )
        }

        // Last night card.
        let lastNightPayload = buildLastNight(
            entry: entry,
            intraday: data.intraday,
            balance: data.sleepBalance,
            tonightBedtime: tonightBedtimeLine,
            hasRecordedNight: data.hasRecordedNight,
            isCorrected: data.isCorrected,
            recordedStartISO: data.recordedNightStartISO,
            recordedEndISO: data.recordedNightEndISO
        )

        // Vitals card (calibrating banner judged strictly by missing 14-day means, matching DashboardCards.swift:1261).
        let allMissing = vitalsList.allSatisfy { $0.valueText == nil }
        var baselineMeans: [Double?] = [
            entry.baseline.restingHR?.mean,
            entry.baseline.hrvNight?.mean,
            entry.baseline.tempNight?.mean,
            entry.baseline.spo2Night?.mean,
        ]
        if !settings.hideStress {
            baselineMeans.append(entry.baseline.stressDay?.mean)
        }
        let allCalibrating = !allMissing && baselineMeans.allSatisfy { $0 == nil }
        let vitalsPayload = TodayVitalsPayload(
            title: "Readings",
            allMissing: allMissing,
            allCalibrating: allCalibrating,
            calibratingBanner: allCalibrating
                ? "Calibrating: your 14-day average appears once a value was recorded on 3 of the 14 days before."
                : nil,
            emptyMessage: "No readings for this day.",
            rows: vitalsList,
            caption: DashboardWording.Caption.vitals
        )

        // Activity card.
        let activityPayload = buildActivityCard(
            dayISO: selectedISO,
            entry: entry,
            intraday: data.intraday,
            stepHistory: data.stepHistory,
            isToday: isToday,
            stepsAsOf: stepsAsOfDate,
            nowHour: nowHourDouble,
            timeZone: timeZone,
            units: units,
            hideCalories: settings.hideCalories,
            target: dailyTarget
        )

        // Through the day card.
        let throughTheDayPayload = buildThroughTheDay(
            day: data.selectedDay,
            intraday: data.intraday,
            units: units,
            hideStress: settings.hideStress
        )

        // Ordered slots & fold states (mirrors TodayMoment.order + CardFolding).
        let openSet = CardFolding.open(in: sync.openCards)
        let orderedSlots: [TodaySlotPayload] = TodayMoment.order(moment)
            .filter { allowedSlots.contains($0) }
            .compactMap { slot -> TodaySlotPayload? in
                // Skip optional slots that have no content so Kotlin doesn't render blank gaps.
                switch slot {
                case .nudges where nudges.isEmpty: return nil
                case .drift where driftPayload == nil: return nil
                case .stepsNow where stepsNowPayload == nil: return nil
                case .yourDay where yourDayPayload == nil: return nil
                case .lightsOut where tonightPayload == nil: return nil
                case .battery where tonightBatteryPayload == nil: return nil
                default: break
                }
                let key = slot.rawValue
                let foldable = CardFolding.cards.contains { $0.key == key }
                let summary: String?
                switch slot {
                case .readiness:
                    summary = CardFolding.scoreSummary(score: readinessBlock.score, label: readinessLabel)
                case .sleep:
                    summary = CardFolding.scoreSummary(score: sleepBlock.score, label: sleepLabel)
                case .activityScore:
                    summary = CardFolding.scoreSummary(
                        score: activityBlock.score,
                        label: activityLabel.text,
                        inProgress: activityLabel.muted
                    )
                case .activity:
                    summary = CardFolding.stepsSummary(scores.metrics.steps)
                default:
                    summary = nil
                }
                let slotAlwaysOpen = alwaysOpen || (slot == .night && TodayMoment.nightOpens(moment))
                let effectiveFoldable = foldable && !slotAlwaysOpen
                let isOpen = !effectiveFoldable || openSet.contains(key)
                let title = foldable ? CardFolding.title(key) : key
                return TodaySlotPayload(
                    key: key,
                    title: title,
                    foldable: effectiveFoldable,
                    isOpen: isOpen,
                    foldedSummary: summary,
                    foldedSpoken: effectiveFoldable ? CardFolding.spoken(key: key, summary: summary) : nil,
                    showLessLabel: CardFolding.showLess,
                    openHint: CardFolding.openHint
                )
            }

        let momentGlow: String? = (look == .plain || moment == nil || moment == .night) ? nil : moment?.rawValue
        let ringBattery = RingBatteryBuilder.build(
            battery: data.battery,
            lastSync: sync.lastSync,
            now: now,
            timeZone: timeZone,
            locale: locale
        )

        let revisionPayload: TodayScoreRevisionPayload? = scoreRevision.map { rev in
            TodayScoreRevisionPayload(
                day: rev.day,
                headline: rev.headline,
                reasonLine: rev.reasonLine,
                sheetTitle: "Why this score changed",
                measurementHeader: "Measurement",
                previousHeader: "Previous",
                updatedHeader: "Updated",
                rows: rev.rows.map {
                    TodayScoreRevisionRowPayload(label: $0.label, previousValue: $0.previousValue, updatedValue: $0.updatedValue)
                },
                caption: AndroidWording.scoreRevisionCaption(
                    previousRecordedAt: rev.previous.recordedAt,
                    updatedAt: rev.updatedAt
                ),
                accessibilityHint: "Shows what changed between syncs."
            )
        }

        return TodayPageSnapshot(
            snapshotGeneration: nextGeneration(),
            emptyState: nil,
            emptyTitle: nil,
            emptyMessage: nil,
            emptyDetail: nil,
            emptySpinning: false,
            emptyActionLabel: nil,
            emptySecondaryActionLabel: nil,
            privacyCover: nil,
            compactDashboard: settings.compactDashboard,
            sqliteVersion: RingSchema.sqliteVersion,
            calibrating: scores.readiness.calibrating,
            readinessNights: scores.readiness.nights,
            use24HourClock: use24HourClock,
            momentSleepNeedMinutes: effectiveMomentNeed,
            todayIso: todayISO,
            selectedIso: selectedISO,
            selectedLongDay: DashboardWording.longDay(selectedISO, locale: locale),
            isToday: isToday,
            hasData: entry.hasData,
            availableDays: availableDays,
            headerTitle: headerTitle,
            barTitle: barTitle,
            headerSubtitle: headerSubtitle,
            canJumpToToday: canJumpToToday,
            moment: moment?.rawValue,
            nightPageDefault: moment == .night,
            momentSymbol: momentSymbol,
            momentGlow: momentGlow,
            showUpdating: sync.isSyncing && isToday,
            syncProblemText: sync.syncProblemText,
            heroFolds: TodayMoment.heroFolds(moment),
            morningFoldTitle: TodayMoment.morningTitle,
            morningFoldLine: TodayMoment.morningLine(readiness: readinessBlock.score, sleep: sleepBlock.score),
            backToNightLabel: TodayMoment.backToNight,
            slots: orderedSlots,
            hero: heroPayload,
            stepsNow: stepsNowPayload,
            yourDay: yourDayPayload,
            tonight: tonightPayload,
            tonightBattery: tonightBatteryPayload,
            nightPage: nightPagePayload,
            nudges: nudges,
            drift: driftPayload,
            scoreRevision: revisionPayload,
            scoreCards: scoreCards,
            lastNight: lastNightPayload,
            vitals: vitalsPayload,
            activity: activityPayload,
            throughTheDay: throughTheDayPayload,
            ringBattery: ringBattery,
            explainers: AndroidExplainers.allPayloads(),
            footerLines: footerLines
        )
    }

    // MARK: - Internal ScoreBlock / TrendDay helpers (mirrored from DashboardData.swift)

    private struct InternalScoreBlock {
        let score: Int?
        let parts: [ScorePart]
        let insight: String
        let notes: [String: String]
        let methodTitle: String?
        let method: [String]
        let flagged: [String]
        let confidence: ScoreConfidence?
        let basis: ScoreBasis?
    }

    private struct TrendDaySummary {
        let iso: String
        let readiness: Int?
        let sleep: Int?
        let activity: Int?
        let asleepMinutes: Int?
        let restingHR: Double?
        let hrv: Double?
        let temp: Double?
        let restingBand: ClosedRange<Double>?
        let hrvBand: ClosedRange<Double>?
        let tempBand: ClosedRange<Double>?
        let sleepBasis: ScoreBasis
        let readinessBasis: ScoreBasis

        init(_ d: DashboardDay) {
            iso = d.date.iso
            readiness = d.scores.readiness.score
            sleep = d.scores.sleep.score
            activity = d.scores.activity.score
            let asleep = d.stageTotals.filter { ["light", "deep", "rem"].contains($0.stage) }.reduce(0) { $0 + $1.minutes }
            asleepMinutes = asleep > 0 ? asleep : nil
            restingHR = d.scores.metrics.restingHR
            hrv = d.scores.metrics.hrvNight
            temp = d.scores.metrics.tempNight
            restingBand = Self.band(d.baseline.restingHR)
            hrvBand = Self.band(d.baseline.hrvNight)
            tempBand = Self.band(d.baseline.tempNight)
            sleepBasis = TodayPageBuilder.sleepBasis(d.scores)
            readinessBasis = TodayPageBuilder.readinessBasis(d.scores)
        }

        private static func band(_ b: BaselineStat?) -> ClosedRange<Double>? {
            guard let mean = b?.mean, let rawSD = b?.sd else { return nil }
            let sd = max(rawSD, 0.0001)
            return (mean - sd)...(mean + sd)
        }
    }

    private static func readinessBasis(_ s: DailyScores) -> ScoreBasis {
        let methods = ["hrv": s.readiness.ranges?.hrv.method, "resting_hr": s.readiness.ranges?.restingHR.method]
        return ScoreBasis(
            parts: Set(s.readiness.parts.map {
                (methods[$0.name] ?? nil) == ContributorMethod.normalRange ? ScoreBasis.rangePart($0.name) : $0.name
            }),
            own: Set(s.ownYardsticks.map(\.rawValue)),
            scoreWithOnly: byYardstickName(s.readinessWithOnly),
            couldBe: byYardstickName(s.readinessCouldBe)
        )
    }

    private static func sleepBasis(_ s: DailyScores) -> ScoreBasis {
        ScoreBasis(
            parts: Set(s.sleep.parts.map(\.name)),
            own: Set(s.ownYardsticks.intersection([.sleepHours]).map(\.rawValue)),
            scoreWithOnly: byYardstickName(s.sleepWithOnly),
            couldBe: byYardstickName(s.sleepCouldBe)
        )
    }

    private static func byYardstickName<Value>(_ scores: [Set<OwnYardstick>: Value]) -> [Set<String>: Value] {
        Dictionary(uniqueKeysWithValues: scores.map { (Set($0.key.map(\.rawValue)), $0.value) })
    }

    private static func makeScoreBlock(
        score: Int?,
        parts: [ScorePart],
        insight: String,
        notes: [String: String] = [:],
        methodTitle: String? = nil,
        method: [String] = [],
        flagged: [String] = [],
        confidence: ScoreConfidence? = nil,
        basis: ScoreBasis? = nil
    ) -> InternalScoreBlock {
        InternalScoreBlock(
            score: score,
            parts: parts,
            insight: Wording.forScreen(insight),
            notes: notes,
            methodTitle: methodTitle,
            method: method,
            flagged: flagged,
            confidence: confidence,
            basis: basis
        )
    }

    // MARK: - Hero Builder

    private static func buildHero(
        heading: String,
        dayISO: String,
        todayISO: String,
        isToday: Bool,
        readiness: InternalScoreBlock,
        sleep: InternalScoreBlock,
        activity: InternalScoreBlock,
        activityLabel: DashboardWording.ScoreLabel,
        steps: Int?,
        stepsAsOf: Date?,
        timeZone: TimeZone,
        trends: [TrendDaySummary],
        usualWindowLoaded: Bool,
        stripVitals: [TodayVitalPayload],
        noteText: String?,
        calibratingNights: Int?,
        minuteOfDay: Int?,
        look: AmbientLook.Look
    ) -> TodayHeroPayload {
        func heroBand(_ score: Int?) -> String {
            score == nil ? "No score" : Wording.band(score).rawValue
        }
        func bandKind(_ score: Int?, inProgress: Bool) -> String {
            if inProgress { return "none" }
            switch Wording.band(score) {
            case .good: return "good"
            case .fair: return "fair"
            case .low: return "low"
            case .none: return "none"
            }
        }
        func pointsSeries(_ title: String) -> [TrendScorePoint] {
            trends.map { d in
                switch title {
                case "Readiness": return TrendScorePoint(iso: d.iso, score: d.readiness, basis: d.readinessBasis)
                case "Sleep": return TrendScorePoint(iso: d.iso, score: d.sleep, basis: d.sleepBasis)
                default: return TrendScorePoint(iso: d.iso, score: d.activity)
                }
            }
        }

        let readinessPts = pointsSeries("Readiness")
        let sleepPts = pointsSeries("Sleep")
        let activityPts = pointsSeries("Activity")

        let rUsual = usualWindowLoaded
            ? UsualComparison.compute(day: dayISO, score: readiness.score, basis: readiness.basis, points: readinessPts)
            : nil
        let rUnlike = (readiness.score != nil && usualWindowLoaded)
            ? UsualComparison.unlike(day: dayISO, basis: readiness.basis, points: readinessPts)
            : nil
        let rLeadLine: String? = {
            if let u = rUsual { return u.line }
            if let u = rUnlike { return u.line }
            if readiness.score != nil, !trends.isEmpty, usualWindowLoaded,
               let learning = UsualComparison.learningLine(day: dayISO, points: readinessPts) {
                return learning
            }
            return nil
        }()

        let sUsual = usualWindowLoaded
            ? UsualComparison.compute(day: dayISO, score: sleep.score, basis: sleep.basis, points: sleepPts)
            : nil
        let aUsual = (!activityLabel.muted && usualWindowLoaded)
            ? UsualComparison.compute(day: dayISO, score: activity.score, basis: nil, points: activityPts)
            : nil

        let isBest = usualWindowLoaded
            && AmbientLook.isPersonalBest(day: dayISO, score: readiness.score, basis: readiness.basis, points: readinessPts)
        let mood = AmbientLook.mood(look: look, standing: rUsual?.standing, minuteOfDay: minuteOfDay)

        let overnightLine: String? = {
            guard usualWindowLoaded, let day = trends.first(where: { $0.iso == dayISO }) else { return nil }
            return OvernightChange.sentence(
                day: dayISO,
                asleepMinutes: day.asleepMinutes,
                nights: trends.map { OvernightChange.Night(iso: $0.iso, asleepMinutes: $0.asleepMinutes) },
                restingHR: .init(value: day.restingHR, usual: day.restingBand),
                hrv: .init(value: day.hrv, usual: day.hrvBand),
                temperature: .init(value: day.temp, usual: day.tempBand)
            )
        }()
        let dayLine: String? = {
            if let minuteOfDay, minuteOfDay >= AmbientLook.eveningMinute,
               let recap = AmbientLook.eveningRecap(steps: steps, readiness: readiness.score, usual: rUsual) {
                return recap
            }
            return overnightLine
        }()

        let rBand = heroBand(readiness.score)
        let sBand = heroBand(sleep.score)
        let aBand = activityLabel.muted ? activityLabel.text : heroBand(activity.score)
        let aStepsText = TodayHeroWording.stepsSoFar(inProgress: activityLabel.muted, steps: steps)

        let readinessSpoken: String = {
            var part = "Readiness \(readiness.score.map(String.init) ?? "no score"), \(rBand.lowercased())"
            if let lead = rLeadLine, !lead.isEmpty { part += ". \(lead)" }
            if isBest { part += ". \(AmbientLook.bestLine)" }
            return part
        }()
        let sleepSpoken: String = {
            var part = "Sleep \(sleep.score.map(String.init) ?? "no score"), \(sBand.lowercased())"
            if let short = sUsual?.shortLine { part += ", \(short)" }
            return part
        }()
        let activitySpoken: String = {
            if let stepsStr = aStepsText {
                return TodayHeroWording.spokenStepsSoFar(title: "Activity", steps: stepsStr)
            }
            var part = "Activity \(activity.score.map(String.init) ?? "no score"), \(aBand.lowercased())"
            if let short = aUsual?.shortLine { part += ", \(short)" }
            return part
        }()

        let heroScores: [TodayHeroScorePayload] = [
            TodayHeroScorePayload(
                title: "Readiness",
                score: readiness.score,
                displayValue: readiness.score.map(String.init) ?? "–",
                colorKey: "readiness",
                band: rBand,
                bandKind: bandKind(readiness.score, inProgress: false),
                inProgress: false,
                stepsSoFarText: nil,
                stepsSoFarCaption: nil,
                leadLine: rLeadLine,
                shortUsualLine: rUsual?.shortLine,
                explainerId: AndroidExplainers.Kind.readiness.rawValue,
                explainerCurrent: readiness.score.map { "\(heading): \($0) out of 100 · \(rBand)" },
                comparisonLines: ScoreComparison.compute(day: dayISO, points: readinessPts)?.lines ?? [],
                spokenLabel: readinessSpoken
            ),
            TodayHeroScorePayload(
                title: "Sleep",
                score: sleep.score,
                displayValue: sleep.score.map(String.init) ?? "–",
                colorKey: "sleep",
                band: sBand,
                bandKind: bandKind(sleep.score, inProgress: false),
                inProgress: false,
                stepsSoFarText: nil,
                stepsSoFarCaption: nil,
                leadLine: nil,
                shortUsualLine: sUsual?.shortLine,
                explainerId: AndroidExplainers.Kind.sleep.rawValue,
                explainerCurrent: sleep.score.map { "\(heading): \($0) out of 100 · \(sBand)" },
                comparisonLines: ScoreComparison.compute(day: dayISO, points: sleepPts)?.lines ?? [],
                spokenLabel: sleepSpoken
            ),
            TodayHeroScorePayload(
                title: "Activity",
                score: activity.score,
                displayValue: aStepsText ?? activity.score.map(String.init) ?? "–",
                colorKey: "activity",
                band: aBand,
                bandKind: bandKind(activity.score, inProgress: activityLabel.muted),
                inProgress: activityLabel.muted,
                stepsSoFarText: aStepsText,
                stepsSoFarCaption: aStepsText != nil ? TodayHeroWording.stepsSoFarCaption : nil,
                leadLine: nil,
                shortUsualLine: aUsual?.shortLine,
                explainerId: AndroidExplainers.Kind.activity.rawValue,
                explainerCurrent: activity.score.map {
                    DashboardWording.yours("\(heading): \($0) out of 100 · \(aBand)", asOf: stepsAsOf, timeZone: timeZone)
                },
                comparisonLines: ScoreComparison.compute(day: dayISO, points: activityPts)?.lines ?? [],
                spokenLabel: activitySpoken
            ),
        ]

        // Combined spoken summary preserved on `TodayHeroPayload.spokenLabel` (mirrors ScoreHero.spokenLabel).
        let spokenParts = [heading, readinessSpoken, sleepSpoken, activitySpoken]

        let formattedNote = noteText.map { Wording.forScreen($0) }
        let noteSplit = formattedNote.map { DashboardWording.firstSentence($0) }
        let leadPoints = buildScorePoints(
            title: "Readiness",
            colorKey: "readiness",
            block: readiness,
            inProgress: false,
            usual: rUsual,
            unlike: rUnlike
        )

        return TodayHeroPayload(
            heading: heading,
            scores: heroScores,
            ambientMood: mood?.rawValue,
            isPersonalBest: isBest,
            personalBestLine: isBest ? AmbientLook.bestLine : nil,
            dayLine: dayLine,
            leadPoints: leadPoints,
            vitalsStrip: stripVitals,
            noteFirstSentence: noteSplit?.first,
            noteFullText: formattedNote,
            noteAuthor: formattedNote != nil ? "From this phone" : nil,
            calibratingShort: calibratingNights.map { DashboardWording.calibratingShort(nights: $0) },
            calibratingFull: calibratingNights.map { DashboardWording.calibrating(nights: $0) },
            spokenLabel: spokenParts.joined(separator: ". ")
        )
    }

    private static func buildScorePoints(
        title: String,
        colorKey: String,
        block: InternalScoreBlock,
        inProgress: Bool,
        usual: UsualComparison?,
        unlike: UsualComparison.Unlike?
    ) -> TodayScorePointsPayload? {
        guard !inProgress,
              let pts = ScorePoints.compute(
                score: block.score,
                parts: block.parts.map { (name: $0.name, value: $0.value) }
              ) else {
            return nil
        }
        return TodayScorePointsPayload(
            title: title,
            colorKey: colorKey,
            score: pts.score,
            totalLine: pts.totalLine,
            summary: pts.summary,
            usualDetail: usual?.detailForSheet,
            notComparedDetail: unlike?.detail,
            insight: block.insight,
            footer: AndroidExplainers.footer,
            rows: pts.rows.map { r in
                TodayScorePointRowPayload(
                    name: r.name,
                    label: r.label,
                    value: r.value,
                    available: r.available,
                    earned: r.earned,
                    line: r.line,
                    spoken: r.spoken
                )
            }
        )
    }

    private static func buildScoreDetail(
        title: String,
        block: InternalScoreBlock,
        colorKey: String,
        label: String,
        inProgress: Bool
    ) -> TodayScoreDetailPayload {
        let shownNames = DashboardWording.shownContributors(
            block.parts.map { (name: $0.name, value: $0.value) },
            flagged: block.flagged
        )
        let shownParts = shownNames.compactMap { name in block.parts.first { $0.name == name } }
        let restParts = block.parts.filter { !shownNames.contains($0.name) }

        func mapPart(_ p: ScorePart) -> TodayContributorPayload {
            let partLabel = DashboardWording.partLabel(p.name)
            let note = block.notes[p.name]
            let tone: String
            switch DashboardWording.partTone(p.value) {
            case .good: tone = "good"
            case .fair: tone = "fair"
            case .low: tone = "low"
            }
            let spoken = note.map { "\(partLabel), \(p.value) out of 100. \($0)" } ?? "\(partLabel), \(p.value) out of 100"
            return TodayContributorPayload(
                name: p.name,
                label: partLabel,
                value: p.value,
                tone: tone,
                note: note,
                spoken: spoken
            )
        }

        return TodayScoreDetailPayload(
            title: title,
            score: block.score,
            colorKey: colorKey,
            label: label,
            inProgress: inProgress,
            confidenceLine: inProgress ? nil : block.confidence?.line,
            insight: block.insight,
            shownContributors: shownParts.map(mapPart),
            restContributors: restParts.map(mapPart),
            methodTitle: block.methodTitle,
            methodParagraphs: block.method
        )
    }

    // MARK: - Steps Now & Your Day Moment Cards (mirrors MomentCards.swift)

    private static func buildStepsNow(
        dayISO: String,
        steps: Int?,
        activeHours: Int?,
        hourly: [Int]?,
        stepHistory: [HourlyStepDay],
        stepsAsOf: Date?,
        nowMinute: Int,
        timeZone: TimeZone
    ) -> TodayStepsNowPayload {
        let readMinute: Int? = stepsAsOf.flatMap { read -> Int? in
            guard let wall = WallMinute(instant: read, timeZone: timeZone), wall.ringDay.iso == dayISO else { return nil }
            return wall.hour * 60 + wall.minute
        }
        let readAtWall: WallMinute? = stepsAsOf.flatMap { read in
            guard let wall = WallMinute(instant: read, timeZone: timeZone), wall.ringDay.iso == dayISO else { return nil }
            return wall
        }
        let throughHour: Int? = readAtWall.map { $0.hour - 1 }
        let pace: StepPaceSummary? = {
            guard let hourly, let throughHour else { return nil }
            return StepPaceComparison.compute(
                todayISO: dayISO,
                todayHourly: hourly,
                throughHour: throughHour,
                history: stepHistory
            )
        }()
        let usualHourly: [Int]? = TodayMoment.usualHourly(todayISO: dayISO, history: stepHistory)
        let ribbon: TodayDayRibbonPayload? = {
            guard let hourly, let usualHourly, let throughHour,
                  let r = TodayMoment.ribbon(todayHourly: hourly, usualHourly: usualHourly, throughHour: throughHour)
            else { return nil }
            let todayPts = TodayMoment.ribbonPoints(r.today, throughHour: r.throughHour)
                .map { TodayChartXYPayload(x: $0.x, y: Double($0.steps)) }
            let usualPts = TodayMoment.ribbonPoints(r.usual, throughHour: TodayMoment.ribbonHours.upperBound)
                .map { TodayChartXYPayload(x: $0.x, y: Double($0.steps)) }
            let first = TodayMoment.ribbonHours.lowerBound
            let last = TodayMoment.ribbonHours.upperBound + 1
            let axisHours = [first, 10, 14, 18, last]
            let axisLabels = axisHours.map { h in
                TodayAxisTickPayload(position: Double(h), label: ClockText.hour(h))
            }
            return TodayDayRibbonPayload(
                todayPoints: todayPts,
                usualPoints: usualPts,
                throughHour: r.throughHour,
                scale: r.scale,
                todayPeakHour: r.todayPeak,
                todayPeakLabel: TodayMoment.ribbonPeakLabel(r),
                usualPeakAheadHour: r.usualPeakAhead,
                usualAheadLabel: TodayMoment.ribbonAheadLabel(r),
                axisLabels: axisLabels,
                spokenSummary: TodayMoment.ribbonSummary(r)
            )
        }()

        let hasRead = readMinute != nil
        let paceLine = pace.flatMap { TodayMoment.paceLine(usualByNow: $0.usualByNow, throughHour: $0.throughHour) }
        let trackLine = pace.map { TodayMoment.trackLine(projected: $0.projectedTotal) }
        let emptyPaceLine: String?
        if !hasRead {
            emptyPaceLine = TodayMoment.noStepsYet
        } else if pace == nil && ribbon == nil {
            emptyPaceLine = TodayMoment.noPaceYet
        } else {
            emptyPaceLine = nil
        }

        return TodayStepsNowPayload(
            title: TodayMoment.stepsNowTitle,
            stepsValue: TodayMoment.stepsValue(steps: steps, read: hasRead),
            hasReadToday: hasRead,
            paceLine: paceLine,
            trackLine: trackLine,
            emptyPaceLine: emptyPaceLine,
            readLine: readMinute.map { TodayMoment.readLine(readMinute: $0, now: nowMinute) },
            activeHoursText: hasRead ? activeHours.map(String.init) : nil,
            activeHoursLabel: (hasRead && activeHours != nil) ? TodayMoment.hoursLabel(activeHours) : nil,
            ribbon: ribbon
        )
    }

    private static func buildYourDay(
        dayISO: String,
        steps: Int?,
        activeHours: Int?,
        hourly: [Int]?,
        stepHistory: [HourlyStepDay],
        activityScore: Int?,
        activityInProgress: Bool,
        stepsAsOf: Date?,
        timeZone: TimeZone
    ) -> TodayYourDayPayload {
        let readAtWall: WallMinute? = stepsAsOf.flatMap { read in
            guard let wall = WallMinute(instant: read, timeZone: timeZone), wall.ringDay.iso == dayISO else { return nil }
            return wall
        }
        let hasRead = readAtWall != nil
        let pace: StepPaceSummary? = {
            guard hasRead, let hourly, let wall = readAtWall else { return nil }
            return StepPaceComparison.compute(
                todayISO: dayISO,
                todayHourly: hourly,
                throughHour: wall.hour - 1,
                history: stepHistory
            )
        }()
        let paceLine = pace.flatMap { TodayMoment.paceLine(usualByNow: $0.usualByNow, throughHour: $0.throughHour) }

        let activityVal: String?
        let activityLbl: String?
        if activityInProgress {
            activityVal = "…"
            activityLbl = "Activity, in progress"
        } else if let s = activityScore {
            activityVal = String(s)
            activityLbl = "Activity"
        } else {
            activityVal = nil
            activityLbl = nil
        }

        // Mirrors MomentCards.swift:256-281: even before today's first step read, always keep the
        // MomentPair ("hours with movement" with "–" when unknown, plus Activity) under the dash
        // and explanation sentence.
        return TodayYourDayPayload(
            title: TodayMoment.yourDayTitle,
            hasReadToday: hasRead,
            stepsValue: TodayMoment.stepsValue(steps: steps, read: hasRead),
            stepsUnit: hasRead ? (steps == 1 ? "step" : "steps") : nil,
            emptyLine: hasRead ? nil : TodayMoment.noStepsYet,
            paceLine: hasRead ? paceLine : nil,
            activeHoursText: activeHours.map(String.init) ?? "–",
            activeHoursLabel: TodayMoment.hoursLabel(activeHours),
            activityValue: activityVal,
            activityLabel: activityLbl,
            activityInProgress: activityInProgress
        )
    }

    // MARK: - Last Night Card (mirrors DashboardData.swift + DashboardCards.swift LastNightCard)

    private static func buildLastNight(
        entry: DashboardDay,
        intraday: DayIntraday,
        balance: RingScores.SleepBalance?,
        tonightBedtime: TonightBedtime.Line?,
        hasRecordedNight: Bool,
        isCorrected: Bool,
        recordedStartISO: String?,
        recordedEndISO: String?
    ) -> TodayLastNightPayload {
        let nightRecord = entry.night
        let hrSamples = intraday.overnightHR(night: nightRecord)
        let lowestSample = DayIntraday.lowest(hrSamples)

        // Shared night domain across hypnogram & overnight HR (in WallMinute space).
        var domainMinutesList: [WallMinute] = hrSamples.map(\.time)
        if let n = nightRecord {
            domainMinutesList.append(n.start)
            domainMinutesList.append(n.end)
        }
        let domainStart = domainMinutesList.min()
        let domainEnd = domainMinutesList.max()
        let totalDomainMinutes: Double = {
            guard let lo = domainStart, let hi = domainEnd, hi > lo else { return 60.0 }
            return Double(hi.minutes(since: lo))
        }()

        // Build ALL 2-hour gridlines using shared `NightAxis.lines` in wall-clock space;
        // Compose positions every gridline at its exact fraction and thins labels by measured width
        // using the `NightAxis.labelRoom` formula.
        func buildNightXTicks(lo: WallMinute, hi: WallMinute) -> [TodayAxisTickPayload] {
            guard hi > lo else { return [] }
            var utcCal = Calendar(identifier: .gregorian)
            utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
            let loDate = Date(timeIntervalSince1970: Double(lo.minutesSince1970) * 60.0)
            let hiDate = Date(timeIntervalSince1970: Double(hi.minutesSince1970) * 60.0)
            return NightAxis.lines(every: 2, domain: loDate...hiDate, calendar: utcCal).map { d in
                let pos = d.timeIntervalSince(loDate) / 60.0
                let hour = utcCal.component(.hour, from: d)
                return TodayAxisTickPayload(position: pos, label: ClockText.hour(hour))
            }
        }

        let nightXTicks: [TodayAxisTickPayload] = {
            guard let lo = domainStart, let hi = domainEnd, hi > lo else { return [] }
            return buildNightXTicks(lo: lo, hi: hi)
        }()

        // Stage totals, hypnogram spans, connectors, unreadable states.
        var totals: [String: Int] = [:]
        var asleep = 0
        var inBedLine: String? = nil
        var stagesUnreadableLine: String? = nil
        var partialUnreadableLine: String? = nil
        var hypnogram: TodayHypnogramPayload? = nil
        var stageTotalsList: [TodayStageTotalPayload] = []

        if let n = nightRecord,
           let win = DashboardWording.sleepWindow(start: n.start.iso, end: n.end.iso) {
            let inBedMins = n.end.minutes(since: n.start)
            inBedLine = inBedMins > 0
                ? "\(win) · \(DashboardWording.shortDuration(inBedMins)) in bed"
                : win
        }

        if let n = nightRecord, !n.stages.isEmpty {
            for s in n.stages where s.minutes > 0 {
                totals[s.stage, default: 0] += s.minutes
            }
            asleep = (totals["light"] ?? 0) + (totals["deep"] ?? 0) + (totals["rem"] ?? 0)
            let stagesState = SleepStagesState.of(totals: totals)
            if case .unreadable = stagesState {
                stagesUnreadableLine = stagesState.line
            } else {
                partialUnreadableLine = stagesState.line
                let lo = domainStart ?? n.start
                let rawStages = n.stages.map(\.stage)
                let startsSec = n.stages.map { Double($0.start.minutes(since: lo)) * 60.0 }
                let endsSec = n.stages.map { s -> Double in
                    let endM = s.start.adding(minutes: s.minutes) ?? s.start
                    return Double(endM.minutes(since: lo)) * 60.0
                }
                func stageRow(_ st: String) -> Double {
                    switch st {
                    case "deep": return 0.0
                    case "rem": return 2.0
                    case "awake": return 3.0
                    default: return 1.0
                    }
                }
                let drawnIndices = SleepStagesState.drawnSpans(rawStages)
                let spans: [TodaySleepSpanPayload] = drawnIndices.map { idx in
                    let endSec = SleepStagesState.drawnEnd(idx, stages: rawStages, starts: startsSec, ends: endsSec)
                    return TodaySleepSpanPayload(
                        stage: rawStages[idx],
                        row: stageRow(rawStages[idx]),
                        startMinute: startsSec[idx] / 60.0,
                        drawnEndMinute: endSec / 60.0
                    )
                }
                let connectors: [TodaySleepConnectorPayload] = SleepStagesState.connectors(rawStages).map { idx in
                    TodaySleepConnectorPayload(
                        minute: startsSec[idx] / 60.0,
                        fromRow: stageRow(rawStages[idx - 1]),
                        toRow: stageRow(rawStages[idx])
                    )
                }
                let stageVoiceParts = DashboardWording.stages.map { st in
                    "\(DashboardWording.stageLabel(st)) \(Wording.duration(minutes: max(0, totals[st] ?? 0)) ?? "–")"
                }
                let spokenStages = "Asleep \(Wording.duration(minutes: asleep) ?? "–"). " + stageVoiceParts.joined(separator: ", ")
                hypnogram = TodayHypnogramPayload(
                    domainMinutes: totalDomainMinutes,
                    spans: spans,
                    connectors: connectors,
                    xTicks: nightXTicks,
                    caption: DashboardWording.Caption.hypnogram,
                    spokenSummary: spokenStages,
                    explainerId: AndroidExplainers.Kind.sleepStages.rawValue
                )
                stageTotalsList = DashboardWording.stages.map { st in
                    let mins = totals[st] ?? 0
                    let line = DashboardWording.stageLine(st, minutes: mins, asleep: asleep)
                    return TodayStageTotalPayload(
                        stage: st,
                        label: DashboardWording.stageLabel(st),
                        durationText: DashboardWording.shortDuration(mins),
                        targetText: line.text,
                        onTarget: line.onTarget
                    )
                }
            }
        }

        let correctedLine: String? = {
            guard isCorrected,
                  let recStart = recordedStartISO.flatMap(WallClock.shown),
                  let recEnd = recordedEndISO.flatMap(WallClock.shown) else { return nil }
            return SleepTimesWording.corrected(from: recStart, to: recEnd)
        }()

        // Sleep balance & Last 14 nights picture.
        let sleepBalancePayload: TodaySleepBalancePayload? = balance.map { b in
            let picture: TodaySleepNightsPicturePayload? = {
                guard b.pictureNights.compactMap({ $0 }).count >= SleepBalanceWording.pictureMinNights else { return nil }
                let barsHours = b.pictureNights.map { $0.map { Double($0) / 60.0 } }
                let needHours = Double(b.needMinutes) / 60.0
                let maxBar = barsHours.compactMap { $0 }.max() ?? 0.0
                let top = max(10.0, ceil(maxBar + 0.5), ceil(needHours + 1.5))
                let ticks: [TodayAxisTickPayload] = [0.0, needHours, top].map { v in
                    let label = v == 0.0 ? "0" : DashboardWording.shortDuration(Int((v * 60.0).rounded()))
                    return TodayAxisTickPayload(position: v, label: label)
                }
                return TodaySleepNightsPicturePayload(
                    title: SleepBalanceWording.pictureTitle,
                    barsHours: barsHours,
                    needHours: needHours,
                    topHours: top,
                    yTicks: ticks,
                    caption: SleepBalanceWording.pictureCaption(need: b.needMinutes),
                    spokenSummary: SleepBalanceWording.pictureSpoken(b.pictureNights, need: b.needMinutes)
                )
            }()
            return TodaySleepBalancePayload(
                debtTitle: SleepBalanceWording.debtTitle,
                debtValue: SleepBalanceWording.debtValue(b.debtMinutes),
                debtCaption: SleepBalanceWording.debtCaption(
                    debt: b.debtMinutes,
                    nights: b.nights,
                    need: b.needMinutes,
                    needIsPersonal: b.needIsPersonal,
                    needIsOwn: b.needIsOwn
                ),
                regularityTitle: SleepBalanceWording.regularityTitle,
                regularityValue: SleepBalanceWording.regularityValue(b.regularity),
                regularityCaption: SleepBalanceWording.regularityCaption(
                    score: b.regularity,
                    spread: b.spreadMinutes,
                    nights: b.nights
                ),
                spokenSummary: SleepBalanceWording.spoken(debt: b.debtMinutes, regularity: b.regularity, nights: b.nights),
                picture: picture,
                shortUsualHint: (b.showsShortUsualHint && b.usualMinutes != nil)
                    ? AndroidWording.shortUsualHint(usual: b.usualMinutes!)
                    : nil
            )
        }

        let bedtimeModule: TodayBedtimeModulePayload? = tonightBedtime.map { line in
            let caption = AndroidWording.tonightBedtimeCaption(from: line.caption)
            return TodayBedtimeModulePayload(
                title: TonightBedtime.title,
                value: line.value,
                caption: caption,
                spoken: "\(TonightBedtime.title). \(line.value). \(caption)"
            )
        }

        // Overnight HR chart & curve sentence.
        let usualRHR = entry.baseline.restingHR?.mean
        let hrValues = hrSamples.map(\.value)
        let hrLo = ((min(hrValues.min() ?? 40.0, usualRHR ?? 300.0) - 3.0) / 5.0).rounded(.down) * 5.0
        let hrTop = ((max(hrValues.max() ?? 80.0, usualRHR ?? 0.0) + 3.0) / 5.0).rounded(.up) * 5.0
        let hrHi = hrLo + max(10.0, ((hrTop - hrLo) / 10.0).rounded(.up) * 10.0)
        let hrYTicks = threeTicks(hrLo...hrHi).map {
            TodayAxisTickPayload(position: $0, label: DashboardWording.number($0, decimals: 0))
        }

        let loMinute = domainStart ?? hrSamples.first?.time
        var hrPoints: [TodaySeriesPointPayload] = []
        var segment = 0
        var prevTime: WallMinute? = nil
        if let loMinute {
            for s in hrSamples {
                if let prev = prevTime, Double(s.time.minutes(since: prev)) * 60.0 > gapSeconds {
                    segment += 1
                }
                prevTime = s.time
                hrPoints.append(TodaySeriesPointPayload(
                    x: Double(s.time.minutes(since: loMinute)),
                    y: s.value,
                    segment: segment,
                    clock: WallClock.shown(s.time.iso) ?? "",
                    valueText: "\(DashboardWording.number(s.value, decimals: 0))\u{00A0}bpm"
                ))
            }
        }
        let lowestPointPayload: TodaySeriesPointPayload? = {
            guard let low = lowestSample, let loMinute else { return nil }
            return TodaySeriesPointPayload(
                x: Double(low.time.minutes(since: loMinute)),
                y: low.value,
                segment: 0,
                clock: WallClock.shown(low.time.iso) ?? "",
                valueText: "\(DashboardWording.number(low.value, decimals: 0))\u{00A0}bpm"
            )
        }()

        // OvernightHRCurve sentence (using synthetic UTC reference calendar on WallMinute seconds).
        let overnightCurveSentence: String? = {
            guard let n = nightRecord, !n.stages.isEmpty else { return nil }
            func toDate(_ m: WallMinute) -> Date { Date(timeIntervalSince1970: Double(m.minutesSince1970) * 60.0) }
            let readings = hrSamples.map { OvernightReading(time: toDate($0.time), iso: $0.time.iso, bpm: $0.value) }
            let record = OvernightRecord(start: toDate(n.start), end: toDate(n.end), startISO: n.start.iso, endISO: n.end.iso)
            let lowReading = lowestSample.map { OvernightReading(time: toDate($0.time), iso: $0.time.iso, bpm: $0.value) }
            return OvernightHRCurve.sentence(readings, record: record, chartLowest: lowReading)
        }()

        let usualKeySpoken = usualRHR.map { "Dashed line: 14-day average \(DashboardWording.number($0, decimals: 0)) bpm" }
        let hrSpoken: String = {
            guard !hrValues.isEmpty else { return "No overnight heart-rate readings." }
            var parts = [DashboardWording.rangeSummary(hrValues, unit: "bpm")]
            if let low = lowestSample {
                parts.append(DashboardWording.lowestHeartRate(low.value, at: low.time.iso))
            }
            if let avg = usualKeySpoken {
                parts.append(avg)
            }
            return parts.joined(separator: ". ")
        }()

        let overnightHR = TodayOvernightHRPayload(
            title: "Overnight heart rate",
            valueText: lowestSample.map { DashboardWording.lowestHeartRate($0.value, at: $0.time.iso) },
            curveSentence: overnightCurveSentence,
            emptyMessage: "No overnight heart-rate readings.",
            domainMinutes: totalDomainMinutes,
            yMin: hrLo,
            yMax: hrHi,
            yTicks: hrYTicks,
            xTicks: nightXTicks,
            points: hrPoints,
            lowestPoint: lowestPointPayload,
            lowestLabel: lowestSample.map { DashboardWording.number($0.value, decimals: 0) },
            usualMean: usualRHR,
            usualKeyText: usualRHR.map { "14-day avg\u{00A0}\(DashboardWording.number($0, decimals: 0))" },
            usualKeySpoken: usualKeySpoken,
            caption: DashboardWording.Caption.overnightHR,
            spokenSummary: hrSpoken,
            explainerId: AndroidExplainers.Kind.restingHeartRate.rawValue
        )

        let hasUsableStages = (nightRecord != nil && !(nightRecord?.stages.isEmpty ?? true))
        let emptyNightMessage = hasRecordedNight
            ? "The ring recorded this night, but its sleep stages are missing."
            : "No sleep recorded for this night. Wear the ring to bed and sync in the morning."
        return TodayLastNightPayload(
            title: "Last night",
            inBedLine: inBedLine,
            hasNight: hasUsableStages,
            stagesUnreadableLine: stagesUnreadableLine,
            partialUnreadableLine: partialUnreadableLine,
            asleepText: asleep > 0 ? Wording.duration(minutes: asleep) : nil,
            hypnogram: hypnogram,
            stages: stageTotalsList,
            correctedLine: correctedLine,
            canCorrectSleepTimes: hasRecordedNight && (hasUsableStages || isCorrected),
            correctSleepTimesLabel: SleepTimesWording.title,
            isCorrected: isCorrected,
            emptyNightMessage: emptyNightMessage,
            sleepBalance: sleepBalancePayload,
            tonightBedtime: bedtimeModule,
            overnightHR: overnightHR
        )
    }

    private static func computeTonightBedtime(
        entry: DashboardDay,
        balance: RingScores.SleepBalance?,
        wakeMinute: Int?
    ) -> TonightBedtime.Line? {
        guard let wakeMinute, let balance else { return nil }
        let advice: TonightBedtime.Advice
        switch entry.bedtimeHint {
        case .none: advice = .none
        case .earlier: advice = .earlier
        case .usualTime: advice = .usualTime
        }
        return TonightBedtime.line(
            wakeMinute: wakeMinute,
            needMinutes: balance.needMinutes,
            debtMinutes: balance.debtMinutes,
            bodySignals: entry.bodySignals,
            advice: advice,
            lastBedISO: entry.night?.start.iso
        )
    }

    // MARK: - Vitals Builder (mirrors DashboardData.swift VitalBlock + DashboardCards.swift VitalRow)

    private static func buildVitals(entry: DashboardDay, isToday: Bool, units: UnitSystem, hideStress: Bool) -> [TodayVitalPayload] {
        let m = entry.scores.metrics
        let b = entry.baseline
        var items: [(VitalKind, Double?, BaselineStat?)] = [
            (.restingHR, m.restingHR, b.restingHR),
            (.hrv, m.hrvNight, b.hrvNight),
            (.temperature, m.tempNight, b.tempNight),
            (.spo2, m.spo2Night, b.spo2Night),
        ]
        if !hideStress {
            items.append((.stress, m.stressDay, b.stressDay))
        }
        return items.map { kind, value, base in
            let comp = VitalComparison.compare(kind, value: value, mean: base?.mean, sd: base?.sd)
            let displayValue: Double? = value.map { v in
                kind == .temperature ? UnitFormatting.temperatureValue(celsius: v, system: units) : v
            }
            let displayUnit = kind == .temperature ? UnitFormatting.temperatureUnit(system: units) : kind.unit
            let compText: String = {
                if kind == .temperature && units == .imperial, let v = value {
                    return UnitFormatting.temperatureComparisonLine(valueC: v, meanC: base?.mean, system: .imperial)
                }
                return comp.text
            }()
            let shortDelta: String? = (kind == .temperature && units == .imperial)
                ? UnitFormatting.temperatureShortDelta(valueC: value, meanC: base?.mean, system: .imperial)
                : VitalComparison.short(kind, value: value, mean: base?.mean)
            let tone: String
            switch comp.tone {
            case .better: tone = "better"
            case .notable: tone = "notable"
            case .steady: tone = "steady"
            case .none: tone = "none"
            }
            let arrow: String?
            if let v = value, let mean = base?.mean, comp.tone == .better || comp.tone == .notable {
                arrow = v > mean ? "up" : "down"
            } else {
                arrow = nil
            }
            let missingText = (isToday && kind == .stress) ? "Not yet today" : "No reading"
            let spoken = VitalComparison.spoken(kind, value: value, mean: base?.mean, sd: base?.sd, units: units)

            return TodayVitalPayload(
                kind: kind.rawValue,
                label: kind.label,
                shortLabel: kind.shortLabel,
                valueText: displayValue.map { DashboardWording.number($0, decimals: kind.decimals) },
                unitText: displayUnit,
                missingText: missingText,
                comparisonText: (value != nil && base?.mean == nil) ? "Calibrating" : compText,
                tone: tone,
                arrowDirection: arrow,
                shortDelta: shortDelta,
                why: kind.why,
                isCalibrating: value != nil && base?.mean == nil,
                spoken: spoken,
                explainerId: AndroidExplainers.Kind(kind).rawValue
            )
        }
    }

    // MARK: - Activity Card Builder (mirrors DashboardCards.swift ActivityCard)

    private static func buildActivityCard(
        dayISO: String,
        entry: DashboardDay,
        intraday: DayIntraday,
        stepHistory: [HourlyStepDay],
        isToday: Bool,
        stepsAsOf: Date?,
        nowHour: Double,
        timeZone: TimeZone,
        units: UnitSystem,
        hideCalories: Bool,
        target: DynamicDailyTarget?
    ) -> TodayActivityPayload {
        let m = entry.scores.metrics
        let asOfLine: String? = stepsAsOf.map {
            DashboardWording.stepsAsOf(RingWording.hourMinute($0, timeZone: timeZone))
        }
        guard let steps = m.steps else {
            return TodayActivityPayload(
                title: "Activity",
                hasSteps: false,
                stepsText: nil,
                targetSuffix: nil,
                barPercent: nil,
                isWellPast: false,
                wellPastLine: nil,
                detailsLine: nil,
                stepPaceLine: nil,
                targetLine: nil,
                asOfLine: asOfLine,
                emptyMessage: "No step data for this day.",
                hourlyChart: nil
            )
        }

        let targetSuffix = target.map { "of \(Wording.steps($0.stepGoal) ?? "\($0.stepGoal)") steps" } ?? "steps"
        let wellPast = target?.isWellPast(steps: steps) == true
        let detailsLine = UnitFormatting.activityDetails(
            distanceM: m.distanceM,
            kcal: intraday.kcal,
            activeHours: m.activeHours,
            system: units,
            hideCalories: hideCalories
        )

        // Step pace (today only, mirrors ActivityCard.stepPace).
        let stepPaceLine: String? = {
            guard isToday, let hourly = intraday.stepsHourly, let read = stepsAsOf,
                  let wall = WallMinute(instant: read, timeZone: timeZone), wall.ringDay.iso == dayISO
            else { return nil }
            return StepPaceComparison.compute(
                todayISO: dayISO,
                todayHourly: hourly,
                throughHour: wall.hour - 1,
                history: stepHistory
            )?.summaryLine
        }()

        // The day's step target, after the minutes of raised heart rate (mirrors ActivityCard.targetLine).
        let readings = intraday.hr.filter { $0.time.ringDay == entry.date }
            .map { RaisedHeartRate.Reading(minuteOfDay: $0.time.minuteOfDay, bpm: $0.value) }
        let raised = RaisedHeartRate.compute(readings, restingHR: entry.baseline.restingHR?.mean ?? m.restingHR ?? 60)
        let targetLine = DailyTargetWording.line(raised: raised, target: target, soFar: isToday)

        // Hourly steps chart.
        let hourlyChart: TodayHourlyStepsPayload? = intraday.stepsHourly.map { hourly in
            let top = Double(hourly.max() ?? 0)
            let hi = max(1000.0, (top / 1000.0).rounded(.up) * 1000.0)
            var unsynced: ClosedRange<Double>? = nil
            var spoken = DashboardWording.busiestHour(hourly)
            if isToday, let read = stepsAsOf,
               let readWall = WallMinute(instant: read, timeZone: timeZone) {
                let readHour = Double(readWall.hour) + Double(readWall.minute) / 60.0
                if let span = DashboardWording.unsyncedSpan(readHour: readHour, nowHour: nowHour) {
                    unsynced = span
                    spoken += ". " + DashboardWording.notSyncedSince(RingWording.hourMinute(read, timeZone: timeZone))
                }
            }
            let yTicks = threeTicks(0...hi).map {
                TodayAxisTickPayload(position: $0, label: Wording.steps(Int($0)) ?? "0")
            }
            let xTicks = [0, 6, 12, 18].map {
                TodayAxisTickPayload(position: Double($0), label: ClockText.hour($0))
            }
            return TodayHourlyStepsPayload(
                title: "Steps per hour",
                busiestTitle: DashboardWording.busiestTitle(hourly),
                hourlySteps: hourly,
                yMax: hi,
                yTicks: yTicks,
                xTicks: xTicks,
                nowHour: isToday ? nowHour : nil,
                unsyncedStartHour: unsynced?.lowerBound,
                unsyncedEndHour: unsynced?.upperBound,
                caption: unsynced == nil ? DashboardWording.Caption.stepsPerHour : DashboardWording.stepsPerHourShaded,
                spokenSummary: spoken,
                explainerId: AndroidExplainers.Kind.stepsCalories.rawValue
            )
        }

        return TodayActivityPayload(
            title: "Activity",
            hasSteps: true,
            stepsText: Wording.steps(steps) ?? "0",
            targetSuffix: targetSuffix,
            barPercent: target?.barPercent(steps: steps),
            isWellPast: wellPast,
            wellPastLine: wellPast ? DailyTargetWording.wellPastLine : nil,
            detailsLine: detailsLine,
            stepPaceLine: stepPaceLine,
            targetLine: targetLine,
            asOfLine: asOfLine,
            emptyMessage: "No step data for this day.",
            hourlyChart: hourlyChart
        )
    }

    // MARK: - Through the Day Builder (mirrors DashboardCards.swift ThroughTheDayCard + SeriesChart)

    private static func buildThroughTheDay(
        day: RingDay,
        intraday: DayIntraday,
        units: UnitSystem,
        hideStress: Bool
    ) -> TodayThroughTheDayPayload {
        let dayStart = day.midnight
        let dayEnd = day.adding(days: 1)?.midnight ?? dayStart
        let xTicks = [0, 6, 12, 18].map {
            TodayAxisTickPayload(position: Double($0), label: ClockText.hour($0))
        }

        func makeSeries(
            title: String,
            colorKey: String,
            rawSamples: [Sample],
            unit: String,
            decimals: Int,
            domain: ClosedRange<Double>,
            caption: String,
            explainerId: String,
            transform: (Double) -> Double = { $0 }
        ) -> TodayIntradaySeriesPayload? {
            let filtered = rawSamples.filter { $0.time >= dayStart && $0.time < dayEnd }
            guard !filtered.isEmpty else { return nil }
            let unitSuffix = unit.isEmpty ? "" : "\u{00A0}" + unit
            var points: [TodaySeriesPointPayload] = []
            var segment = 0
            var prev: WallMinute? = nil
            var vals: [Double] = []
            for s in filtered {
                if let p = prev, Double(s.time.minutes(since: p)) * 60.0 > gapSeconds {
                    segment += 1
                }
                prev = s.time
                let y = transform(s.value)
                vals.append(y)
                let xHours = Double(s.time.minutes(since: dayStart)) / 60.0
                points.append(TodaySeriesPointPayload(
                    x: xHours,
                    y: y,
                    segment: segment,
                    clock: ClockText.minute(s.time.minuteOfDay),
                    valueText: DashboardWording.number(y, decimals: decimals) + unitSuffix
                ))
            }
            let latestVal = points.last?.valueText ?? "–"
            let yTicks = threeTicks(domain).map {
                TodayAxisTickPayload(position: $0, label: DashboardWording.number($0, decimals: decimals))
            }
            return TodayIntradaySeriesPayload(
                title: title,
                colorKey: colorKey,
                unit: unit,
                decimals: decimals,
                latestText: "latest " + latestVal,
                yMin: domain.lowerBound,
                yMax: domain.upperBound,
                yTicks: yTicks,
                xTicks: xTicks,
                points: points,
                caption: caption,
                spokenSummary: DashboardWording.rangeSummary(vals, unit: unit, decimals: decimals),
                explainerId: explainerId
            )
        }

        var series: [TodayIntradaySeriesPayload] = []
        if !hideStress, let stress = makeSeries(
            title: "Stress",
            colorKey: "stress",
            rawSamples: intraday.stress,
            unit: "",
            decimals: 0,
            domain: 0.0...100.0,
            caption: DashboardWording.Caption.stress,
            explainerId: AndroidExplainers.Kind.stress.rawValue
        ) {
            series.append(stress)
        }
        let hrvFiltered = intraday.hrv.filter { $0.time >= dayStart && $0.time < dayEnd }.map(\.value)
        if let hrv = makeSeries(
            title: "HRV",
            colorKey: "hrv",
            rawSamples: intraday.hrv,
            unit: "ms",
            decimals: 0,
            domain: niceDomain(hrvFiltered, minSpan: 20.0, step: 10.0),
            caption: DashboardWording.Caption.hrv,
            explainerId: AndroidExplainers.Kind.hrv.rawValue
        ) {
            series.append(hrv)
        }
        let tempUnit = UnitFormatting.temperatureUnit(system: units)
        let tempValues = intraday.temp
            .filter { $0.time >= dayStart && $0.time < dayEnd }
            .map { UnitFormatting.temperatureValue(celsius: $0.value, system: units) }
        if let temp = makeSeries(
            title: "Skin temperature",
            colorKey: "temperature",
            rawSamples: intraday.temp,
            unit: tempUnit,
            decimals: 1,
            domain: niceDomain(tempValues, minSpan: units == .imperial ? 4.0 : 2.0, step: 1.0),
            caption: DashboardWording.Caption.temperature,
            explainerId: AndroidExplainers.Kind.skinTemperature.rawValue,
            transform: { UnitFormatting.temperatureValue(celsius: $0, system: units) }
        ) {
            series.append(temp)
        }

        return TodayThroughTheDayPayload(
            title: "Through the day",
            emptyMessage: "No daytime readings for this day.",
            series: series
        )
    }

    // MARK: - Chart scale helpers (mirrors DesignSystem.swift niceDomain / threeTicks)

    static func niceDomain(_ values: [Double], minSpan: Double, step: Double) -> ClosedRange<Double> {
        guard step > 0, let mn = values.min(), let mx = values.max() else { return 0.0...max(minSpan, 1.0) }
        var lo = (mn / step).rounded(.down) * step
        var hi = (mx / step).rounded(.up) * step
        if hi <= lo { hi = lo + step }
        var growTop = true
        while hi - lo < minSpan - 1e-9 {
            if growTop { hi += step } else { lo -= step }
            growTop.toggle()
        }
        if Int(((hi - lo) / step).rounded()) % 2 == 1 {
            if hi - mx <= mn - lo { hi += step } else { lo -= step }
        }
        if lo < 0 && mn >= 0 {
            hi -= lo
            lo = 0
        }
        return lo...hi
    }

    static func threeTicks(_ d: ClosedRange<Double>) -> [Double] {
        [d.lowerBound, (d.lowerBound + d.upperBound) / 2.0, d.upperBound]
    }
}

extension PageData {
    /// `stepsAsOf` in an explicit `TimeZone`: delegates directly to `PageData.stepsAsOf` when
    /// `timeZone == .current`, and formats in `timeZone` otherwise because Android's Swift
    /// runtime leaves `TimeZone.current` unset and passes the phone's IANA zone explicitly.
    func stepsAsOf(in timeZone: TimeZone) -> String? {
        if timeZone == .current {
            return stepsAsOf
        }
        return stepsReadAt.map { WallClock.isoMinute($0, timeZone: timeZone) }
    }
}
