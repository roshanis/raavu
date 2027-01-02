import Foundation
import RingDiaryCore
import RingHealth
import RingKit
import RingScores
import RingStore
import RingSync
import RingTime

/// Shared Swift formatter for the Ring tab status & battery header (`RingScreen.swift`).
/// Call inside `TodayPageBuilder.formatLock` so `ClockText.style` is consistent.
public enum RingBatteryBuilder {
    public static func build(
        battery: BatteryOverview,
        lastSync: StoredLastSync?,
        now: Date,
        timeZone: TimeZone,
        locale: Locale = .current,
        fromDatabase: Bool = true
    ) -> RingBatteryPayload {
        let syncAt = lastSync.map { Date(timeIntervalSince1970: $0.atUnixSeconds) }
        let syncBatteryAt = lastSync?.batteryAtUnixSeconds.map { Date(timeIntervalSince1970: $0) }
        let shown = BatteryReadingDisplay.choose(
            syncAt: syncAt,
            syncBattery: lastSync?.battery,
            syncBatteryAt: syncBatteryAt,
            loggedPercent: battery.latest?.percent,
            loggedISO: battery.latest?.time.iso,
            timeZone: timeZone
        )
        let noReadings = (shown == nil && battery.latest == nil)
        let left = BatteryWording.timeLeft(
            hoursLeft: battery.projection.hoursLeft,
            daysLeft: battery.projection.daysLeft
        )
        let levelLabel: String
        let levelValue: String
        let levelUnit: String
        let symbol: String?
        if let shown {
            let suffix = shown.at.flatMap { whenLine($0, now: now, timeZone: timeZone, locale: locale) }.map { " " + $0 } ?? ""
            levelLabel = "Level" + suffix
            levelValue = "\(shown.percent)"
            levelUnit = "%"
            symbol = batterySymbol(shown.percent)
        } else {
            levelLabel = "Level"
            levelValue = capitalizedFirst(battery.label)
            levelUnit = ""
            symbol = nil
        }
        let drainValue = DashboardWording.number(battery.projection.ratePercentPerHour, decimals: 1)
        let drainUnit = battery.projection.ratePercentPerHour == nil ? "" : "%/h"
        let projectionLine: String? = noReadings ? nil : BatteryWording.projection(
            rate: battery.projection.ratePercentPerHour,
            hoursLeft: battery.projection.hoursLeft,
            daysLeft: battery.projection.daysLeft,
            warn: battery.projection.warn
        )
        let lastSyncedText = AndroidWording.lastSyncedHeaderText(
            lastSync?.atUnixSeconds,
            now: now,
            timeZone: timeZone,
            locale: locale
        )
        return RingBatteryPayload(
            hasReadings: !noReadings,
            emptyMessage: "No battery readings yet. The ring's level is read at every sync.",
            levelLabel: levelLabel,
            levelValue: levelValue,
            levelUnit: levelUnit,
            batterySymbol: symbol,
            drainLabel: "Drain",
            drainValue: drainValue,
            drainUnit: drainUnit,
            timeLeftLabel: "Time left",
            timeLeftValue: left.value,
            timeLeftUnit: left.unit,
            projectionLine: projectionLine,
            warn: !noReadings && battery.projection.warn,
            chargeSoonLabel: "Charge soon",
            lastSyncedText: lastSyncedText,
            fromDatabase: fromDatabase
        )
    }

    public static func buildEmpty(
        lastSync: StoredLastSync?,
        now: Date,
        timeZone: TimeZone,
        locale: Locale = .current
    ) -> RingBatteryPayload {
        let empty = BatteryOverview(
            latest: nil,
            label: "—",
            lastPercent: nil,
            projection: BatteryProjection(ratePercentPerHour: nil, hoursLeft: nil, daysLeft: nil, warn: false)
        )
        return build(battery: empty, lastSync: lastSync, now: now, timeZone: timeZone, locale: locale, fromDatabase: false)
    }

    /// Reads Ring's battery overview and formats `"Synced …"` in the requested 12h/24h & locale
    /// directly, so opening Ring or reacting to a clock/zone change works even when Today's first
    /// read failed (`initialPageLoaded == false`) or no Trends page exists yet (Leftovers #5 & #9).
    public static func fetch(
        storageDir: String,
        dbPath: String,
        timeZoneID: String,
        nowUnixSeconds: Int64,
        use24HourClock: Bool,
        localeID: String = "",
        liveController: AndroidSyncController? = nil
    ) -> EngineEnvelope<RingBatteryPayload> {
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

        let now = nowUnixSeconds > 0 ? Date(timeIntervalSince1970: TimeInterval(nowUnixSeconds)) : Date()
        let locale = AndroidWording.resolveLocale(localeID)
        let useLive = (liveController != nil && liveController!.dbPath == trimmedDB)

        let lastSync: StoredLastSync?
        let batterySince: WallMinute?
        let stateNewer: Bool
        if useLive, let liveController {
            let ctx = liveController.trendsSyncContext()
            lastSync = ctx.lastSync
            batterySince = ctx.batterySince
            stateNewer = (ctx.stateErrorCode == "newer_format")
        } else {
            do {
                let store = try AndroidStateStore(storageDir: trimmedStorage)
                lastSync = store.state.lastSync
                batterySince = store.state.batterySinceISO.flatMap(WallMinute.init(iso:))
                stateNewer = false
            } catch AndroidStateStoreError.newerVersion {
                lastSync = nil
                batterySince = nil
                stateNewer = true
            } catch {
                lastSync = nil
                batterySince = nil
                stateNewer = false
            }
        }

        if stateNewer {
            return .success(TodayPageBuilder.formatLock.withLock {
                let previousStyle = ClockText.style
                ClockText.style = use24HourClock ? .hours24 : .hours12
                defer { ClockText.style = previousStyle }
                return buildEmpty(lastSync: lastSync, now: now, timeZone: timeZone, locale: locale)
            })
        }

        do {
            let overview: BatteryOverview
            if useLive, let liveController {
                overview = try liveController.readBatteryOverviewSync(
                    now: now,
                    timeZone: timeZone,
                    batterySince: batterySince
                )
            } else {
                overview = try EngineBridge.dbLock.withLock {
                    try AndroidDataGateBarrier.withAccess {
                        let history = try RingHistory(path: trimmedDB)
                        let minute = WallMinute(instant: now, timeZone: timeZone)
                            ?? AndroidRingStore.phoneNow(at: now, timeZone: timeZone).wall.minute
                        return try history.batteryOverview(through: minute.ringDay, now: minute, ringSince: batterySince)
                    }
                }
            }
            return .success(TodayPageBuilder.formatLock.withLock {
                let previousStyle = ClockText.style
                ClockText.style = use24HourClock ? .hours24 : .hours12
                defer { ClockText.style = previousStyle }
                return build(battery: overview, lastSync: lastSync, now: now, timeZone: timeZone, locale: locale, fromDatabase: true)
            })
        } catch {
            return .success(TodayPageBuilder.formatLock.withLock {
                let previousStyle = ClockText.style
                ClockText.style = use24HourClock ? .hours24 : .hours12
                defer { ClockText.style = previousStyle }
                return buildEmpty(lastSync: lastSync, now: now, timeZone: timeZone, locale: locale)
            })
        }
    }

    private static func whenLine(_ iso: String, now: Date, timeZone: TimeZone, locale: Locale) -> String? {
        guard let clock = WallClock.shown(iso) else { return nil }
        let day = String(iso.prefix(10))
        let todayISO = String(WallClock.isoMinute(now, timeZone: timeZone).prefix(10))
        if day == todayISO { return "at " + clock }
        return "at \(DashboardWording.shortDate(day, locale: locale)) \(clock)"
    }

    private static func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private static func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}

/// Builds a complete, pre-formatted `TrendsPageSnapshot` off the main thread, mirroring
/// `TrendsScreen.swift`, `WeekReviewCard.swift`, `DashboardCards.swift`, `DashboardData.swift`,
/// `DesignSystem.swift`, and `PhoneRingStore.swift`.
public enum TrendsPageBuilder {
    private static let generationLock = NSLock()
    private static var generationCounter: Int64 = 0

    private static func nextGeneration() -> Int64 {
        generationLock.withLock {
            generationCounter += 1
            return generationCounter
        }
    }

    private static let chartFooterLines: [String] = [
        "These are estimates from a consumer ring. Tap the info button next to a chart to see how it is worked out.",
        Wording.notMedical,
    ]

    private static let emptyFooterLines: [String] = [
        Wording.notMedical,
    ]

    public struct SyncContext: Sendable {
        public let hasRing: Bool
        public let isSyncing: Bool
        public let syncStageLabel: String?
        public let syncProblemCode: String?
        public let syncProblemText: String?
        public let lastSync: StoredLastSync?
        public let syncLog: PhoneSyncLog
        public let batterySince: WallMinute?
        public let settledWeekEnd: String?
        public let seenWeekEnd: String?
        public let stateErrorCode: String?
        public let dataGeneration: Int

        public init(
            hasRing: Bool = false,
            isSyncing: Bool = false,
            syncStageLabel: String? = nil,
            syncProblemCode: String? = nil,
            syncProblemText: String? = nil,
            lastSync: StoredLastSync? = nil,
            syncLog: PhoneSyncLog = PhoneSyncLog(),
            batterySince: WallMinute? = nil,
            settledWeekEnd: String? = nil,
            seenWeekEnd: String? = nil,
            stateErrorCode: String? = nil,
            dataGeneration: Int = 0
        ) {
            self.hasRing = hasRing
            self.isSyncing = isSyncing
            self.syncStageLabel = syncStageLabel
            self.syncProblemCode = syncProblemCode
            self.syncProblemText = syncProblemText
            self.lastSync = lastSync
            self.syncLog = syncLog
            self.batterySince = batterySince
            self.settledWeekEnd = settledWeekEnd
            self.seenWeekEnd = seenWeekEnd
            self.stateErrorCode = stateErrorCode
            self.dataGeneration = dataGeneration
        }
    }

    public static func build(
        storageDir: String,
        dbPath: String,
        rangeDays: Int,
        timeZoneID: String,
        nowUnixSeconds: Int64,
        use24HourClock: Bool,
        useImperialUnits: Bool,
        localeID: String = "",
        isSampleData: Bool = false,
        liveController: AndroidSyncController? = nil,
        afterHistoryRead: ((Int) -> Void)? = nil
    ) -> EngineEnvelope<TrendsPageSnapshot> {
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

        let clampedRange = (rangeDays == 30) ? 30 : 7
        let now = nowUnixSeconds > 0 ? Date(timeIntervalSince1970: TimeInterval(nowUnixSeconds)) : Date()
        let settingsFileState = AndroidSettingsStore.read(storageDir: trimmedStorage)
        let appSettings = settingsFileState.effectiveSettings
        let units: UnitSystem = appSettings.effectiveUnits(phoneUseImperial: useImperialUnits)
        let locale = AndroidWording.resolveLocale(localeID)
        let useLive = (liveController != nil && liveController!.dbPath == trimmedDB)

        func readContext() -> SyncContext {
            if useLive, let liveController {
                return liveController.trendsSyncContext()
            }
            return readSyncContextFromDisk(storageDir: trimmedStorage)
        }

        var syncContext = readContext()

        // Privacy mode (Promise P2): omit all scores, readings, Last week, charts, and explainers.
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
                emptyMessage: cover.detail,
                emptyDetail: nil,
                emptySpinning: false,
                rangeDays: clampedRange,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: nil,
                ringBattery: privacyBattery,
                privacyCover: cover,
                includeExplainers: false,
                includeFooter: false
            ))
        }
        if syncContext.stateErrorCode == "newer_format" {
            let msg = AndroidWording.syncProblemText(for: .dataFromNewerVersion)
                ?? RingWording.dataFromNewerVersion
            return .success(buildEmptySnapshot(
                emptyState: "newer_version",
                emptyMessage: msg,
                emptyDetail: nil,
                emptySpinning: false,
                rangeDays: clampedRange,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: msg,
                ringBattery: nil
            ))
        }

        var historyData: TrendsHistoryData?
        do {
            for attempt in 0..<3 {
                let attemptContext = (attempt == 0) ? syncContext : readContext()
                if useLive, let liveController {
                    let read = try liveController.readTrendsHistorySync(
                        now: now,
                        timeZone: timeZone,
                        batterySince: attemptContext.batterySince,
                        ownSleepNeed: appSettings.ownSleepNeedMinutes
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
                        now: now,
                        timeZone: timeZone,
                        batterySince: attemptContext.batterySince,
                        ownSleepNeed: appSettings.ownSleepNeedMinutes
                    )
                    break
                }
            }
        } catch is RingSchemaError {
            let msg = AndroidWording.syncProblemText(for: .dataFromNewerVersion)
                ?? RingWording.dataFromNewerVersion
            return .success(buildEmptySnapshot(
                emptyState: "newer_version",
                emptyMessage: msg,
                emptyDetail: nil,
                emptySpinning: false,
                rangeDays: clampedRange,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: msg,
                ringBattery: nil
            ))
        } catch AndroidRingStore.StoreError.newerVersion {
            let msg = AndroidWording.syncProblemText(for: .dataFromNewerVersion)
                ?? RingWording.dataFromNewerVersion
            return .success(buildEmptySnapshot(
                emptyState: "newer_version",
                emptyMessage: msg,
                emptyDetail: nil,
                emptySpinning: false,
                rangeDays: clampedRange,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: msg,
                ringBattery: nil
            ))
        } catch AndroidRingStore.StoreError.busy {
            return .success(buildEmptySnapshot(
                emptyState: "first_sync_running",
                emptyMessage: "Your ring is syncing…",
                emptyDetail: syncContext.syncStageLabel,
                emptySpinning: true,
                rangeDays: clampedRange,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: syncContext.syncProblemText,
                ringBattery: nil
            ))
        } catch {
            let msg = AndroidWording.syncProblemText(for: .cannotOpenData)
                ?? "Couldn't read your ring data just now. Pull down to try again."
            return .success(buildEmptySnapshot(
                emptyState: "cannot_open_data",
                emptyMessage: "Couldn't read your ring data just now. Pull down to try again.",
                emptyDetail: nil,
                emptySpinning: false,
                rangeDays: clampedRange,
                now: now,
                timeZone: timeZone,
                use24HourClock: use24HourClock,
                locale: locale,
                lastSync: syncContext.lastSync,
                syncProblemText: msg,
                ringBattery: nil
            ))
        }

        guard let historyData else {
            return .failure(code: "read_failed", message: "Could not read ring trends history.")
        }

        let built: (envelope: EngineEnvelope<TrendsPageSnapshot>, settledToRecord: String?) = TodayPageBuilder.formatLock.withLock {
            let previousStyle = ClockText.style
            ClockText.style = use24HourClock ? .hours24 : .hours12
            defer { ClockText.style = previousStyle }

            let ringBattery = RingBatteryBuilder.build(
                battery: historyData.battery,
                lastSync: syncContext.lastSync,
                now: now,
                timeZone: timeZone,
                locale: locale
            )

            if !historyData.hasReadings {
                if syncContext.isSyncing {
                    return (.success(buildEmptySnapshotLocked(
                        emptyState: "first_sync_running",
                        emptyMessage: "Your ring is syncing…",
                        emptyDetail: syncContext.syncStageLabel,
                        emptySpinning: true,
                        rangeDays: clampedRange,
                        now: now,
                        timeZone: timeZone,
                        syncProblemText: syncContext.syncProblemText,
                        ringBattery: ringBattery
                    )), nil)
                }
                return (.success(buildEmptySnapshotLocked(
                    emptyState: "no_data_yet",
                    emptyMessage: "No trends yet. They fill in as the ring records more days.",
                    emptyDetail: nil,
                    emptySpinning: false,
                    rangeDays: clampedRange,
                    now: now,
                    timeZone: timeZone,
                    syncProblemText: syncContext.syncProblemText,
                    ringBattery: ringBattery
                )), nil)
            }

            let indexData = PageData(
                version: syncContext.dataGeneration,
                stepsReadAt: historyData.inFlightStepsReadAt ?? syncContext.syncLog.stepsReadAt
            )
            let (page, settledToRecord) = assemblePageLocked(
                data: historyData,
                indexData: indexData,
                sync: syncContext,
                rangeDays: clampedRange,
                now: now,
                timeZone: timeZone,
                units: units,
                hideStress: appSettings.hideStress,
                locale: locale,
                ringBattery: ringBattery,
                isSampleData: isSampleData
            )
            return (.success(page), settledToRecord)
        }
        // Persist newly settled weekEnd OUTSIDE formatLock so formatLock remains strictly a leaf lock.
        if useLive, let settledToRecord = built.settledToRecord, let liveController {
            liveController.recordWeekSettled(settledToRecord)
        }
        return built.envelope
    }

    // MARK: - Standalone / Disk Helpers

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
                batterySince: s.batterySinceISO.flatMap(WallMinute.init(iso:)),
                settledWeekEnd: s.settledWeekEnd,
                seenWeekEnd: s.seenWeekEnd
            )
        } catch AndroidStateStoreError.newerVersion {
            return SyncContext(stateErrorCode: "newer_format")
        } catch {
            return SyncContext()
        }
    }

    private static func readStandaloneHistory(
        dbPath: String,
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?,
        ownSleepNeed: Int? = nil
    ) throws -> TrendsHistoryData {
        try EngineBridge.dbLock.withLock {
            try AndroidDataGateBarrier.withAccess {
                let store = try RingHistory(path: dbPath)
                store.sleepTimes = AndroidRingStore.loadSleepTimes(besideDatabase: dbPath)
                return try AndroidRingStore.extractTrendsData(
                    from: store,
                    now: now,
                    timeZone: timeZone,
                    batterySince: batterySince,
                    ownSleepNeed: ownSleepNeed
                )
            }
        }
    }

    private static func buildEmptySnapshot(
        emptyState: String,
        emptyMessage: String,
        emptyDetail: String?,
        emptySpinning: Bool,
        rangeDays: Int,
        now: Date,
        timeZone: TimeZone,
        use24HourClock: Bool,
        locale: Locale,
        lastSync: StoredLastSync?,
        syncProblemText: String?,
        ringBattery: RingBatteryPayload?,
        privacyCover: PrivacyCoverPayload? = nil,
        includeExplainers: Bool = true,
        includeFooter: Bool = true
    ) -> TrendsPageSnapshot {
        TodayPageBuilder.formatLock.withLock {
            let previousStyle = ClockText.style
            ClockText.style = use24HourClock ? .hours24 : .hours12
            defer { ClockText.style = previousStyle }
            let resolvedBattery = ringBattery ?? RingBatteryBuilder.buildEmpty(
                lastSync: lastSync,
                now: now,
                timeZone: timeZone,
                locale: locale
            )
            return buildEmptySnapshotLocked(
                emptyState: emptyState,
                emptyMessage: emptyMessage,
                emptyDetail: emptyDetail,
                emptySpinning: emptySpinning,
                rangeDays: rangeDays,
                now: now,
                timeZone: timeZone,
                syncProblemText: syncProblemText,
                ringBattery: resolvedBattery,
                privacyCover: privacyCover,
                includeExplainers: includeExplainers,
                includeFooter: includeFooter
            )
        }
    }

    private static func buildEmptySnapshotLocked(
        emptyState: String,
        emptyMessage: String,
        emptyDetail: String?,
        emptySpinning: Bool,
        rangeDays: Int,
        now: Date,
        timeZone: TimeZone,
        syncProblemText: String?,
        ringBattery: RingBatteryPayload?,
        privacyCover: PrivacyCoverPayload? = nil,
        includeExplainers: Bool = true,
        includeFooter: Bool = true
    ) -> TrendsPageSnapshot {
        let todayISO = WallClock.today(timeZone: timeZone, now: now)
        return TrendsPageSnapshot(
            snapshotGeneration: nextGeneration(),
            emptyState: emptyState,
            emptyTitle: "Trends",
            emptyMessage: emptyMessage,
            emptyDetail: emptyDetail,
            emptySpinning: emptySpinning,
            privacyCover: privacyCover,
            stressAndStepsTitle: "Stress and steps",
            todayIso: todayISO,
            rangeDays: rangeDays,
            hasData: false,
            headerTitle: "Trends",
            headerSubtitle: emptySpinning ? "Your ring is syncing…" : nil,
            showUpdating: emptySpinning,
            syncProblemText: syncProblemText,
            weekReview: nil,
            dayLabels: [],
            scores: nil,
            recovery: [],
            stress: nil,
            steps: nil,
            weekendSleep: nil,
            dataCoverage: nil,
            ringBattery: ringBattery,
            explainers: includeExplainers ? AndroidExplainers.allPayloads() : [:],
            footerLines: includeFooter ? emptyFooterLines : []
        )
    }

    // MARK: - Internal TrendDay mirror (from DashboardData.swift)

    private struct InternalTrendDay {
        let iso: String
        let label: String
        let sleep: Int?
        let readiness: Int?
        let activity: Int?
        let restingHR: Double?
        let hrv: Double?
        let temp: Double?
        let spo2: Double?
        let stress: Double?
        let steps: Int?
        let nightMinutes: Int?
        let bedtimeMinute: Int?
        let wakeMinute: Int?
        let asleepMinutes: Int?
        let restingBand: ClosedRange<Double>?
        let hrvBand: ClosedRange<Double>?
        let tempBand: ClosedRange<Double>?

        init(_ d: DashboardDay, locale: Locale) {
            let m = d.scores.metrics
            iso = d.date.iso
            label = DashboardWording.shortDate(d.date.iso, locale: locale)
            sleep = d.scores.sleep.score
            readiness = d.scores.readiness.score
            activity = d.scores.activity.score
            restingHR = m.restingHR
            hrv = m.hrvNight
            temp = m.tempNight
            spo2 = m.spo2Night
            stress = m.stressDay
            steps = m.steps
            nightMinutes = d.night?.lengthMinutes
            bedtimeMinute = d.night?.start.minuteOfDay
            wakeMinute = d.night?.end.minuteOfDay
            let stageMap = Dictionary(d.stageTotals.map { ($0.stage, $0.minutes) }, uniquingKeysWith: { _, last in last })
            let asleepTotal = (stageMap["light"] ?? 0) + (stageMap["deep"] ?? 0) + (stageMap["rem"] ?? 0)
            asleepMinutes = asleepTotal > 0 ? asleepTotal : nil
            restingBand = Self.band(d.baseline.restingHR)
            hrvBand = Self.band(d.baseline.hrvNight)
            tempBand = Self.band(d.baseline.tempNight)
        }

        static func band(_ s: BaselineStat?) -> ClosedRange<Double>? {
            guard let s else { return nil }
            let sd = max(s.sd, 0.0001)
            return (s.mean - sd)...(s.mean + sd)
        }
    }

    // MARK: - Full Page Assembly

    private static func assemblePageLocked(
        data: TrendsHistoryData,
        indexData: PageData,
        sync: SyncContext,
        rangeDays: Int,
        now: Date,
        timeZone: TimeZone,
        units: UnitSystem,
        hideStress: Bool,
        locale: Locale,
        ringBattery: RingBatteryPayload,
        isSampleData: Bool
    ) -> (TrendsPageSnapshot, String?) {
        let todayISO = data.today.iso
        let allTrends = data.dashboardDays.map { InternalTrendDay($0, locale: locale) }
        let shown = Array(allTrends.suffix(rangeDays))
        let labels = shown.map(\.label)

        // Header subtitle mirrors `TrendsScreen.swift:37-47`.
        let headerSubtitle: String
        if sync.isSyncing, let stage = sync.syncStageLabel, !stage.isEmpty {
            headerSubtitle = stage
        } else {
            headerSubtitle = rangeDays == 7 ? "The last 7 days with data" : "The last 30 days with data"
        }

        // Last week card (`WeekReviewCard.swift` + `RingSyncModel.weekSettled`).
        var settledWeekToRecord: String? = nil
        let weekPayload: WeekReviewPayload? = data.weekReview.map { review in
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            let settled: Bool
            if isSampleData {
                settled = true
            } else {
                settled = WeekReview.isSettled(
                    weekEnd: review.weekEnd,
                    lastFullSync: sync.syncLog.lastFullSync,
                    yesterdaysStepsReadAt: sync.syncLog.yesterdaysStepsReadAt,
                    settledWeekEnd: sync.settledWeekEnd,
                    calendar: cal
                )
                if settled {
                    settledWeekToRecord = review.weekEnd
                }
            }
            let mainRows = WeekReviewWording.mainRows(review, locale: locale).map {
                WeekReviewRowPayload(id: $0.id, title: $0.title, value: $0.value, caption: $0.caption, spoken: $0.spoken)
            }
            let moreRows = WeekReviewWording.moreRows(review, locale: locale).map {
                WeekReviewRowPayload(id: $0.id, title: $0.title, value: $0.value, caption: $0.caption, spoken: $0.spoken)
            }
            let shouldMarkSeen = !isSampleData && settled && review.enoughDays && (sync.seenWeekEnd != review.weekEnd)
            return WeekReviewPayload(
                title: WeekReviewWording.title,
                rangeLabel: WeekReviewWording.range(review, locale: locale),
                weekStart: review.weekStart,
                weekEnd: review.weekEnd,
                settled: settled,
                enoughDays: review.enoughDays,
                waitingText: WeekReviewWording.waiting,
                notEnoughText: WeekReviewWording.notEnough(daysWithData: review.daysWithData),
                headline: WeekReviewWording.headline(review),
                mainRows: mainRows,
                moreTitle: WeekReviewWording.moreTitle,
                moreRows: moreRows,
                coverage: WeekReviewWording.coverage(review, locale: locale),
                caption: WeekReviewWording.caption,
                shouldMarkSeen: shouldMarkSeen
            )
        }

        // Check whether shown days have any trend numbers (`TrendsScreen.swift:188-193`).
        // Return `"no_trends_in_range"` rather than `"no_data_yet"` when history has readings so
        // the 7/30 range picker stays on the page (matching iOS `TrendsScreen.swift:67-73`).
        let noTrends = shown.allSatisfy {
            $0.sleep == nil && $0.readiness == nil && $0.activity == nil && $0.steps == nil && $0.restingHR == nil
        }
        if noTrends {
            let hasOlderTrends = allTrends.contains {
                $0.sleep != nil || $0.readiness != nil || $0.activity != nil || $0.steps != nil || $0.restingHR != nil
            }
            let emptyMsg: String
            if hasOlderTrends {
                emptyMsg = rangeDays < 30
                    ? "No trend numbers in the last \(rangeDays) days with data. Switch to 30 days to see older readings."
                    : "No trend numbers in the last \(rangeDays) days with data."
            } else {
                emptyMsg = "No trends yet. They fill in as the ring records more days."
            }
            return (TrendsPageSnapshot(
                snapshotGeneration: nextGeneration(),
                emptyState: "no_trends_in_range",
                emptyTitle: "Trends",
                emptyMessage: emptyMsg,
                emptyDetail: nil,
                emptySpinning: false,
                privacyCover: nil,
                stressAndStepsTitle: hideStress ? "Steps" : "Stress and steps",
                todayIso: todayISO,
                rangeDays: rangeDays,
                hasData: false,
                headerTitle: "Trends",
                headerSubtitle: headerSubtitle,
                showUpdating: sync.isSyncing,
                syncProblemText: sync.syncProblemText,
                weekReview: weekPayload,
                dayLabels: labels,
                scores: nil,
                recovery: [],
                stress: nil,
                steps: nil,
                weekendSleep: nil,
                dataCoverage: nil,
                ringBattery: ringBattery,
                explainers: AndroidExplainers.allPayloads(),
                footerLines: emptyFooterLines
            ), settledWeekToRecord)
        }

        // Today in-progress status from THIS Trends read's `PageData` (`TrendsScreen.swift:190`
        // using `dash.indexData.stepsAsOf`), never from a newer sync or a general sync timestamp.
        let todayInProgress = DashboardWording.activityInProgress(
            day: todayISO,
            today: todayISO,
            stepsReadAt: indexData.stepsAsOf(in: timeZone)
        )
        let activityInProgress = shown.last?.iso == todayISO && shown.last?.activity != nil && todayInProgress
        let stepsInProgress = shown.last?.iso == todayISO && todayInProgress

        // Scores card (`ScoresTrendCard` / `ScoreTrendRow`).
        let scoresAllEmpty = shown.allSatisfy { $0.readiness == nil && $0.sleep == nil && $0.activity == nil }
        let scoreRows = [
            buildScoreRow(
                title: "Readiness",
                colorKey: "readiness",
                explainerId: AndroidExplainers.Kind.readiness.rawValue,
                days: shown,
                values: shown.map(\.readiness),
                showsXAxis: false,
                inProgress: false
            ),
            buildScoreRow(
                title: "Sleep",
                colorKey: "sleep",
                explainerId: AndroidExplainers.Kind.sleep.rawValue,
                days: shown,
                values: shown.map(\.sleep),
                showsXAxis: false,
                inProgress: false
            ),
            buildScoreRow(
                title: "Activity",
                colorKey: "activity",
                explainerId: AndroidExplainers.Kind.activity.rawValue,
                days: shown,
                values: shown.map(\.activity),
                showsXAxis: true,
                inProgress: activityInProgress
            ),
        ]
        let scoresPayload = TrendsScoresPayload(
            title: "Scores",
            allEmpty: scoresAllEmpty,
            emptyMessage: "No scores in these days.",
            rows: scoreRows,
            caption: DashboardWording.Caption.scoresTrend
        )

        // Recovery card (4 trend charts, exact scales from `TrendsScreen.swift:196-225`).
        let spo2Min = shown.compactMap(\.spo2).min() ?? 90.0
        let spo2Low = min(90.0, (((spo2Min - 2.0) / 5.0).rounded(.down)) * 5.0)
        let tempUnit = UnitFormatting.temperatureUnit(system: units)
        let recoveryCharts: [TrendsMetricChartPayload] = [
            buildMetricChart(
                title: "Resting heart rate",
                unit: "bpm",
                decimals: 0,
                colorKey: "heart_rate",
                explainerId: AndroidExplainers.Kind.restingHeartRate.rawValue,
                days: shown,
                value: { $0.restingHR },
                band: { $0.restingBand },
                fixedDomain: nil,
                fixedTicks: nil,
                niceMinSpan: 12.0,
                niceStep: 5.0,
                caption: DashboardWording.Caption.restingHRTrend
            ),
            buildMetricChart(
                title: "HRV",
                unit: "ms",
                decimals: 0,
                colorKey: "hrv",
                explainerId: AndroidExplainers.Kind.hrv.rawValue,
                days: shown,
                value: { $0.hrv },
                band: { $0.hrvBand },
                fixedDomain: nil,
                fixedTicks: nil,
                niceMinSpan: 20.0,
                niceStep: 10.0,
                caption: DashboardWording.Caption.hrvTrend
            ),
            buildMetricChart(
                title: "Skin temperature",
                unit: tempUnit,
                decimals: 1,
                colorKey: "temperature",
                explainerId: AndroidExplainers.Kind.skinTemperature.rawValue,
                days: shown,
                value: { $0.temp.map { UnitFormatting.temperatureValue(celsius: $0, system: units) } },
                band: { d in
                    guard let b = d.tempBand else { return nil }
                    return UnitFormatting.temperatureValue(celsius: b.lowerBound, system: units)
                        ... UnitFormatting.temperatureValue(celsius: b.upperBound, system: units)
                },
                fixedDomain: nil,
                fixedTicks: nil,
                niceMinSpan: units == .imperial ? 2.0 : 1.0,
                niceStep: units == .imperial ? 1.0 : 0.5,
                caption: DashboardWording.Caption.tempTrend
            ),
            buildMetricChart(
                title: "Blood oxygen estimate",
                unit: "%",
                decimals: 0,
                colorKey: "spo2",
                explainerId: AndroidExplainers.Kind.bloodOxygen.rawValue,
                days: shown,
                value: { $0.spo2 },
                band: { _ in nil },
                fixedDomain: spo2Low...100.0,
                fixedTicks: [spo2Low, 100.0],
                niceMinSpan: 10.0,
                niceStep: 5.0,
                caption: DashboardWording.Caption.spo2Trend
            ),
        ]

        // Stress and steps card (`TrendsScreen.swift:227-235`, respecting `hideStress`).
        let stressChart: TrendsMetricChartPayload? = hideStress ? nil : buildMetricChart(
            title: "Stress",
            unit: "",
            decimals: 0,
            colorKey: "stress",
            explainerId: AndroidExplainers.Kind.stress.rawValue,
            days: shown,
            value: { $0.stress },
            band: { _ in nil },
            fixedDomain: 0.0...100.0,
            fixedTicks: [0.0, 50.0, 100.0],
            niceMinSpan: 100.0,
            niceStep: 50.0,
            caption: DashboardWording.Caption.stressTrend
        )
        let stepsChart = buildStepsChart(days: shown, inProgress: stepsInProgress)

        // Weekdays vs weekends card (`WeekendSleepCard`, always uses full 30-day `allTrends`).
        let weekendSleep: WeekendSleepPayload? = {
            let timing: [SleepTimingDay] = allTrends.compactMap { d in
                guard let bed = d.bedtimeMinute, let wake = d.wakeMinute, let mins = d.nightMinutes else { return nil }
                return SleepTimingDay(
                    iso: d.iso,
                    bedtimeMinute: bed,
                    wakeMinute: wake,
                    inBedMinutes: mins,
                    asleepMinutes: d.asleepMinutes
                )
            }
            guard let s = WeekendSleepComparison.compute(days: timing) else { return nil }
            return WeekendSleepPayload(
                title: "Weekdays vs weekends",
                summaryLine: s.summaryLine,
                weekdayBedtime: s.weekdayBedtime,
                weekendBedtime: s.weekendBedtime,
                weekdayWake: s.weekdayWake,
                weekendWake: s.weekendWake,
                durationLabel: s.usesAsleepMinutes ? "Time asleep" : "Time in bed",
                weekdayDuration: Wording.duration(minutes: s.weekdayDurationMinutes) ?? "",
                weekendDuration: Wording.duration(minutes: s.weekendDurationMinutes) ?? "",
                caption: "From \(s.weekdayNights) weekday nights and \(s.weekendNights) weekend nights in the last 30 days."
            )
        }()

        // Data coverage card (`DataCoverageCard`, 7-day grid ending on `todayISO`).
        let coverageInputs: [CoverageDayInput] = allTrends.map { d in
            CoverageDayInput(
                iso: d.iso,
                sleepMinutes: d.nightMinutes,
                hasSleepScore: d.sleep != nil,
                restingHR: d.restingHR,
                hrv: d.hrv,
                steps: d.steps,
                temperature: d.temp
            )
        }
        let grid = DataCoverageCalendar.build(
            days: coverageInputs,
            throughISO: todayISO,
            windowDays: 7,
            units: units,
            locale: locale
        )
        let coveragePayload = DataCoveragePayload(
            title: "Data coverage",
            summaryLine: grid.summaryLine,
            dayHeaders: grid.dayHeaders.map { DataCoverageDayHeaderPayload(iso: $0.iso, weekdayShort: $0.weekdayShort) },
            rows: grid.rows.map { row in
                DataCoverageRowPayload(
                    metricLabel: row.metric.label,
                    cells: row.cells.map { cell in
                        let stateStr: String
                        switch cell.state {
                        case .recorded: stateStr = "recorded"
                        case .partial: stateStr = "partial"
                        case .missing: stateStr = "missing"
                        }
                        return DataCoverageCellPayload(
                            id: cell.id,
                            state: stateStr,
                            accessibilityLabel: "\(cell.metric.fullLabel), \(cell.weekdayShort), \(cell.state.label)",
                            explanation: cell.explanation
                        )
                    }
                )
            },
            defaultCaption: "Tap any dot to see what was recorded on that day."
        )

        return (TrendsPageSnapshot(
            snapshotGeneration: nextGeneration(),
            emptyState: nil,
            emptyTitle: nil,
            emptyMessage: nil,
            emptyDetail: nil,
            emptySpinning: false,
            privacyCover: nil,
            stressAndStepsTitle: hideStress ? "Steps" : "Stress and steps",
            todayIso: todayISO,
            rangeDays: rangeDays,
            hasData: true,
            headerTitle: "Trends",
            headerSubtitle: headerSubtitle,
            showUpdating: sync.isSyncing,
            syncProblemText: sync.syncProblemText,
            weekReview: weekPayload,
            dayLabels: labels,
            scores: scoresPayload,
            recovery: recoveryCharts,
            stress: stressChart,
            steps: stepsChart,
            weekendSleep: weekendSleep,
            dataCoverage: coveragePayload,
            ringBattery: ringBattery,
            explainers: AndroidExplainers.allPayloads(),
            footerLines: chartFooterLines
        ), settledWeekToRecord)
    }

    // MARK: - Chart Builders (mirroring DashboardCards.swift & DesignSystem.swift)

    private static func buildScoreRow(
        title: String,
        colorKey: String,
        explainerId: String,
        days: [InternalTrendDay],
        values: [Int?],
        showsXAxis: Bool,
        inProgress: Bool
    ) -> TrendsScoreRowPayload {
        let labels = days.map(\.label)
        let row = ScoreTrend(scores: values, labels: labels, inProgress: inProgress)
        let points = segmentedPoints(labels: labels, values: row.finished.map { $0.map(Double.init) })
        let todayDotIndex: Int? = (row.todayDot != nil && !days.isEmpty) ? (days.count - 1) : nil
        let yTicks = row.ticks.map { TodayAxisTickPayload(position: $0, label: DashboardWording.number($0, decimals: 0)) }
        let scrubTexts = labels.map { row.title(chosen: $0) ?? "" }
        return TrendsScoreRowPayload(
            title: title,
            colorKey: colorKey,
            explainerId: explainerId,
            showsXAxis: showsXAxis,
            inProgress: inProgress,
            points: points,
            todayDotIndex: todayDotIndex,
            todayDotValue: row.todayDot,
            yMin: row.domain.lowerBound,
            yMax: row.domain.upperBound,
            yTicks: yTicks,
            defaultValueText: row.title(chosen: nil),
            scrubValueTexts: scrubTexts,
            emptyMessage: "No scores in these days.",
            spokenLabel: "\(title) over \(days.count) days",
            spokenSummary: row.spoken
        )
    }

    private static func buildMetricChart(
        title: String,
        unit: String,
        decimals: Int,
        colorKey: String,
        explainerId: String,
        days: [InternalTrendDay],
        value: (InternalTrendDay) -> Double?,
        band: (InternalTrendDay) -> ClosedRange<Double>?,
        fixedDomain: ClosedRange<Double>?,
        fixedTicks: [Double]?,
        niceMinSpan: Double,
        niceStep: Double,
        caption: String
    ) -> TrendsMetricChartPayload {
        let labels = days.map(\.label)
        let rawValues = days.map(value)
        let points = segmentedPoints(labels: labels, values: rawValues)
        let rawBands = days.map(band)
        var bands: [TrendBandPointPayload] = []
        var bandSeg = 0
        for (idx, b) in rawBands.enumerated() {
            if let b {
                bands.append(TrendBandPointPayload(
                    dayIndex: idx,
                    label: labels[idx],
                    low: b.lowerBound,
                    high: b.upperBound,
                    segment: bandSeg
                ))
            } else if let last = bands.last, last.segment == bandSeg {
                bandSeg += 1
            }
        }
        let domain: ClosedRange<Double>
        let rawTicks: [Double]
        if let fixedDomain, let fixedTicks {
            domain = fixedDomain
            rawTicks = fixedTicks
        } else {
            domain = niceDomain(
                points.map(\.value),
                band: bands.map { $0.low...$0.high },
                minSpan: niceMinSpan,
                step: niceStep
            )
            rawTicks = threeTicks(domain)
        }
        let unitSuffix = unit.isEmpty ? "" : (unit == "%" ? "%" : "\u{00A0}" + unit)
        let defaultValueText: String? = points.last.map { last in
            let v = DashboardWording.number(last.value, decimals: decimals) + unitSuffix
            return last.dayIndex == days.count - 1 ? "latest " + v : last.label + " · " + v
        }
        let scrubTexts: [String] = days.indices.map { idx in
            let lbl = labels[idx]
            if let v = rawValues[idx] {
                return lbl + " · " + DashboardWording.number(v, decimals: decimals) + unitSuffix
            }
            return lbl + " · no data"
        }
        let yTicks = rawTicks.map {
            TodayAxisTickPayload(position: $0, label: DashboardWording.number($0, decimals: decimals))
        }
        let spoken = DashboardWording.rangeSummary(points.map(\.value), unit: unit, decimals: decimals)
        return TrendsMetricChartPayload(
            title: title,
            colorKey: colorKey,
            explainerId: explainerId,
            points: points,
            bands: bands,
            yMin: domain.lowerBound,
            yMax: domain.upperBound,
            yTicks: yTicks,
            defaultValueText: defaultValueText,
            scrubValueTexts: scrubTexts,
            caption: caption,
            emptyMessage: "No data in these days.",
            spokenLabel: "\(title) over \(days.count) days",
            spokenSummary: spoken
        )
    }

    private static func buildStepsChart(
        days: [InternalTrendDay],
        inProgress: Bool
    ) -> TrendsStepsChartPayload {
        let labels = days.map(\.label)
        let trend = StepsTrendDays(steps: days.map(\.steps), labels: labels, inProgress: inProgress)
        let bars: [TrendsStepBarPayload] = days.enumerated().compactMap { idx, d in
            guard let s = d.steps else { return nil }
            return TrendsStepBarPayload(dayIndex: idx, label: d.label, steps: s, faded: trend.isFaded(idx))
        }
        let goal = Double(DashboardWording.stepGoal)
        let top = max(goal, bars.map { Double($0.steps) }.max() ?? 0.0)
        let hi = ((top / 5000.0).rounded(.up)) * 5000.0
        let rawTicks: [Double] = hi > goal ? [0.0, goal, hi] : [0.0, goal / 2.0, goal]
        let yTicks = rawTicks.map { TodayAxisTickPayload(position: $0, label: compactCount($0)) }
        let scrubTexts = labels.map { trend.title(chosen: $0) ?? "" }
        return TrendsStepsChartPayload(
            title: "Steps",
            explainerId: AndroidExplainers.Kind.stepsCalories.rawValue,
            bars: bars,
            goalSteps: goal,
            yMax: hi,
            yTicks: yTicks,
            defaultValueText: trend.title(chosen: nil),
            scrubValueTexts: scrubTexts,
            caption: DashboardWording.Caption.stepsTrend,
            emptyMessage: "No steps in these days.",
            spokenLabel: "Steps over \(days.count) days",
            spokenSummary: trend.spoken
        )
    }

    private static func segmentedPoints(labels: [String], values: [Double?]) -> [TrendPointPayload] {
        var out: [TrendPointPayload] = []
        var seg = 0
        for (idx, val) in values.enumerated() {
            if let v = val {
                out.append(TrendPointPayload(dayIndex: idx, label: labels[idx], value: v, segment: seg))
            } else if let last = out.last, last.segment == seg {
                seg += 1
            }
        }
        return out
    }

    /// Exact mirror of `niceDomain` in `ios/RingDiary/RingDiary/DesignSystem.swift:812-832`.
    public static func niceDomain(
        _ values: [Double],
        band: [ClosedRange<Double>] = [],
        minSpan: Double,
        step: Double
    ) -> ClosedRange<Double> {
        let all = values + band.flatMap { [$0.lowerBound, $0.upperBound] }
        guard step > 0, let mn = all.min(), let mx = all.max() else { return 0...max(minSpan, 1) }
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

    /// Exact mirror of `threeTicks` in `ios/RingDiary/RingDiary/DesignSystem.swift:835-837`.
    public static func threeTicks(_ d: ClosedRange<Double>) -> [Double] {
        [d.lowerBound, (d.lowerBound + d.upperBound) / 2.0, d.upperBound]
    }

    /// Exact mirror of `compactCount` in `ios/RingDiary/RingDiary/DesignSystem.swift:840-846`.
    public static func compactCount(_ v: Double) -> String {
        if abs(v) >= 1000 {
            let k = v / 1000.0
            return k == k.rounded() ? "\(Int(k))k" : DashboardWording.number(k, decimals: 1) + "k"
        }
        return DashboardWording.number(v, decimals: 0)
    }
}
