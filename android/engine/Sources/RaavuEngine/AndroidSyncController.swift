import Foundation
import RingDiaryCore
import RingGuard
import RingHealth
import RingKit
import RingProtocol
import RingStore
import RingSync
import RingTime

/// Android sync controller mirroring `RingSyncModel` (`ios/RingDiary/RingDiary/RingSyncModel.swift`)
/// without Apple UI frameworks.
///
/// Pieces mirrored from `ios/RingDiary/RingDiary/RingSyncModel.swift`:
/// - `findRing` (`scanForCandidates`, `RingSearch`, `RingWording.severalRingsMatch`)
/// - `choose` (`RingPin.choice`, confirmation gate, `RingTryout.run`, `keep` + `resetDeviceSyncState` + first sync)
/// - `runSync` (single active sync guard so a second tap never starts a second sync, exact iPhone
///   `AutoSyncPolicy`/`SmartWakeSync` scope + `rereadNight` + `SettingsKnown` logging profile rules,
///   progress via `SyncStageKind.progressLabel`, early today display via `showStoredSoFar`, and `finish`)
/// - `problem(for:)` mapping `SyncResult` to `RingDiaryCore.SyncProblem` and `RingWording` text
/// - `loggingWords(_:)` formatting confirmed ring settings
public final class AndroidSyncController: @unchecked Sendable {
    public let stateStore: AndroidStateStore
    public let dbPath: String

    private let storageDir: String
    private let radio: any AndroidRadioTransport
    private let trialPins: TrialPinStore
    private let realLink: AndroidRingLink
    private let lock = NSLock()
    private let timeouts: SyncTimeouts
    private let searchDuration: Duration
    private let nowProvider: @Sendable () -> Date

    private var ringStore: AndroidRingStore?
    private var activeTask: Task<Void, Never>?
    private var opGeneration: Int64 = 0
    private var activeOpCancelled = false
    private var searchTracker = RingSearch()
    private var onStateChanged: (@Sendable (SyncStatusSnapshot) -> Void)?

    private final class TryoutActiveBox: @unchecked Sendable {
        private let lock = NSLock()
        private var active = false
        var isActive: Bool { lock.withLock { active } }
        func setActive(_ value: Bool) { lock.withLock { active = value } }
    }

    private let tryoutActiveBox = TryoutActiveBox()

    #if DEBUG
    /// Debug/test-only hook fired right after `RingTryout.run` returns `.reached` and right before
    /// `keepReachedRing` enters its atomic lock decision, so tests can deterministically verify
    /// that Cancel racing the tryout-to-first-sync handoff saves nothing and starts no sync.
    public var debugBeforeKeepReachedRing: (@Sendable () async -> Void)?
    #endif

    private static let waitForSyncBeforeForgetMessage =
        "Wait for the current sync to finish before forgetting the ring."
    private static let couldNotSaveLoggingSettingsMessage =
        "Could not save logging settings on this phone. Try again."

    // Live UI state (guarded by `lock`).
    private var isFinding = false
    private var connectingTo: RingCandidate?
    private var firstSyncInProgress = false
    private var isSyncing = false
    private var syncFraction: Double?
    private var syncStageLabel: String?
    private var syncProblem: SyncProblem?
    private var customProblemText: String?
    private var activeSyncStartedAt: Date?
    private var candidates: [RingCandidate] = []
    private var searched = false
    private var confirming: RingCandidate?
    private var choiceMessage: String?
    private var message: String?
    /// Last wake-up minute read from `raavu-settings.json` outside `lock`, reused by
    /// `buildSnapshotLocked()` so mid-sync progress ticks never perform disk I/O under `lock`.
    private var cachedSettingsWakeMinute: Int?
    private final class BindingTagBox: @unchecked Sendable {
        #if DEBUG
        private let lock = NSLock()
        private var pretendEnabled = false
        func setPretendEnabled(_ enabled: Bool) { lock.withLock { pretendEnabled = enabled } }
        #endif
        func current(radio: any AndroidRadioTransport) -> String? {
            #if DEBUG
            if lock.withLock({ pretendEnabled }) {
                return AndroidSyncController.pretendBindingTag
            }
            #endif
            return radio.queryState().phoneBindingTag
        }
    }

    /// Process-wide strictly increasing snapshot revision so snapshots stay ordered even across
    /// controller reconfigurations (`AndroidSyncRuntime.configure`).
    private static let revisionLock = NSLock()
    private static var globalRevision: Int64 = 0

    private static func nextRevision() -> Int64 {
        revisionLock.withLock {
            globalRevision += 1
            return globalRevision
        }
    }

    private let bindingTagBox = BindingTagBox()
    private var pairedToThisPhone = false
    private var dbHasReadings = false
    private var dataGeneration = 0
    private var lastTimeZone: TimeZone
    private var lastUse24HourClock: Bool
    private var lastLocale: Locale

    #if DEBUG
    private var pretendRingEnabled = false
    private var pretendFastPace = false
    private var pretendLink: PretendRingLink?
    private var pretendDefaults: UserDefaults = .standard
    #endif

    public init(
        storageDir: String,
        dbPath: String,
        timeZone: TimeZone,
        radio: any AndroidRadioTransport,
        timeouts: SyncTimeouts = .standard,
        searchDuration: Duration = .seconds(8),
        systemHoldDelay: Duration = .seconds(5),
        bondedScanWindow: Duration = .seconds(3),
        use24HourClock: Bool = false,
        locale: Locale = AndroidWording.resolveLocale(""),
        now: @escaping @Sendable () -> Date = { Date() },
        onStateChanged: (@Sendable (SyncStatusSnapshot) -> Void)? = nil
    ) throws {
        self.stateStore = try AndroidStateStore(storageDir: storageDir)
        self.dbPath = dbPath
        self.storageDir = storageDir
        self.radio = radio
        self.timeouts = timeouts
        self.searchDuration = searchDuration
        self.nowProvider = now
        self.lastTimeZone = timeZone
        self.lastUse24HourClock = use24HourClock
        self.lastLocale = locale
        self.onStateChanged = onStateChanged

        let box = self.bindingTagBox
        let statePinStore = self.stateStore.makePinStore { box.current(radio: radio) }
        self.trialPins = TrialPinStore(statePinStore)
        let trialRef = self.trialPins
        let tryoutFlag = self.tryoutActiveBox
        self.realLink = AndroidRingLink(
            radio: radio,
            pinStore: self.trialPins,
            systemHoldDelay: systemHoldDelay,
            bondedScanWindow: bondedScanWindow,
            saveLearnedPin: { seen in
                if tryoutFlag.isActive {
                    guard let tag = box.current(radio: radio), !tag.isEmpty else {
                        throw AndroidStateStoreError.missingPhoneBindingTag
                    }
                    trialRef.save(seen)
                } else {
                    try statePinStore.saveChecked(seen)
                }
            }
        )
        openStoreIfNeeded()
        // Round 3 Point 4 & Note (B): `raavu-settings.json` is the live source of truth for
        // wake-up time (re-read every time sync needs it in `effectiveWakeMinuteLocked()`).
        // Mirror it into `raavu-sync-state.json` at startup without `try?` so any lasting write
        // failure surfaces instead of being silently hidden.
        let startupSettings = AndroidSettingsStore.read(storageDir: storageDir, migrateWakeMinute: false)
        let recoveredSettings: AndroidAppSettings?
        switch startupSettings {
        case .loaded(let s):
            recoveredSettings = s
        case .damaged(_, let s, _, let canRecover) where canRecover:
            recoveredSettings = s
        default:
            recoveredSettings = nil
        }
        if let s = recoveredSettings {
            self.cachedSettingsWakeMinute = s.wakeMinute
            if self.stateStore.state.wakeMinute != s.wakeMinute {
                do {
                    _ = try self.stateStore.update { $0.wakeMinute = s.wakeMinute }
                } catch {
                    if self.syncProblem == nil {
                        self.syncProblem = .interrupted
                        self.customProblemText = Self.wakeSyncStartupProblemText
                    }
                }
            }
            setOwnSleepNeedFromSettings(s.ownSleepNeedMinutes)
        }
        refreshPairing()
    }

    public func setStateObserver(_ observer: (@Sendable (SyncStatusSnapshot) -> Void)?) {
        lock.withLock { onStateChanged = observer }
    }

    // MARK: - Debug-only pretend ring support (excluded from Release builds)

    #if DEBUG
    public func setPretendRingMode(enabled: Bool, fastPace: Bool = false) -> SyncStatusSnapshot {
        let shouldCancel = lock.withLock { () -> Bool in
            let changed = (pretendRingEnabled != enabled) || (pretendFastPace != fastPace)
            pretendRingEnabled = enabled
            pretendFastPace = fastPace
            bindingTagBox.setPretendEnabled(enabled)
            if !enabled {
                pretendLink = nil
            } else if changed || pretendLink == nil {
                let pace = fastPace
                    ? PretendRingLink.Pace(search: .milliseconds(25), connect: .milliseconds(25), request: .milliseconds(5))
                    : .usual
                let tz = lastTimeZone
                let nowFn = nowProvider
                pretendLink = PretendRingLink(
                    pinStore: trialPins,
                    defaults: pretendDefaults,
                    pace: pace,
                    today: {
                        WallMinute(instant: nowFn(), timeZone: tz)?.ringDay ?? PretendRingLink.phoneToday()
                    }
                )
            }
            return changed
        }
        if shouldCancel {
            _ = cancelSync()
        }
        let snap = statusSnapshot()
        notify(snap)
        return snap
    }

    public func resetPretendRing() -> SyncStatusSnapshot {
        lock.withLock {
            pretendDefaults.removeObject(forKey: "pretend-ring.stopped")
            for ring in PretendRingLink.Ring.allCases {
                pretendDefaults.removeObject(forKey: "pretend-ring.settings-changed\(ring.rawValue)")
            }
            pretendLink?.cancelConnectionNow()
        }
        let snap = statusSnapshot()
        notify(snap)
        return snap
    }
    #endif

    // MARK: - Radio callbacks forwarded from Kotlin

    public func handleRadioEvent(_ event: RadioEvent) {
        realLink.handleEvent(event)
        if case .bluetoothStateChanged(let isOn) = event, isOn {
            recheckBluetooth()
            refreshPairing()
            notify(statusSnapshot())
        }
    }

    public func handleRadioPacket(
        connGen: Int64,
        channel: RadioPacketChannel,
        bytes: [UInt8],
        receivedAtUnixMs: Int64 = -1,
        utcOffsetSeconds: Int = 0
    ) {
        realLink.handlePacket(
            connGen: connGen,
            channel: channel,
            bytes: bytes,
            receivedAtUnixMs: receivedAtUnixMs,
            utcOffsetSeconds: utcOffsetSeconds
        )
    }

    // MARK: - Public actions

    /// Starts an 8-second search for nearby rings (and connected/bonded rings).
    /// Ignored while a search, first connection, or sync is already running.
    public func startSearch(timeZone: TimeZone) -> SyncStatusSnapshot {
        let (setup, initialSnap): ((asked: Int, gen: Int64, link: any RingLink, isPretend: Bool)?, SyncStatusSnapshot) = lock.withLock {
            lastTimeZone = timeZone
            guard (try? DataGate.shared.check()) != nil,
                  !AndroidDeleteAllRuntime.blocksWork,
                  !AndroidBackupRuntime.isBusy,
                  !isFinding, !isSyncing, activeTask == nil else {
                return (nil, buildSnapshotLocked())
            }
            opGeneration += 1
            activeOpCancelled = false
            let gen = opGeneration
            isFinding = true
            connectingTo = nil
            candidates = []
            searched = false
            confirming = nil
            message = nil
            choiceMessage = nil
            let asked = searchTracker.begin()
            let (link, isPretend) = activeLinkLocked()
            return ((asked, gen, link, isPretend), buildSnapshotLocked())
        }
        guard let setup else {
            return initialSnap
        }
        notify(initialSnap)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let found: [RingCandidate]
                #if DEBUG
                if setup.isPretend, let pretend = setup.link as? PretendRingLink {
                    found = try await pretend.scanForCandidates(duration: self.searchDuration)
                } else {
                    found = try await self.realLink.scanForCandidates(duration: self.searchDuration)
                }
                #else
                found = try await self.realLink.scanForCandidates(duration: self.searchDuration)
                #endif

                let snap = self.lock.withLock { () -> SyncStatusSnapshot in
                    self.isFinding = false
                    if self.opGeneration == setup.gen { self.activeTask = nil }
                    if self.message == Self.waitForSyncBeforeForgetMessage {
                        self.message = nil
                    }
                    if self.searchTracker.isAwaited(setup.asked) {
                        if let btProblem = self.bluetoothProblemLocked(), !setup.isPretend {
                            self.showNotSearchedLocked(error: nil, bluetoothProblem: btProblem)
                        } else {
                            self.showFoundLocked(found)
                        }
                    }
                    return self.buildSnapshotLocked()
                }
                self.refreshPairing()
                self.notify(snap)
            } catch {
                let snap = self.lock.withLock { () -> SyncStatusSnapshot in
                    self.isFinding = false
                    if self.opGeneration == setup.gen { self.activeTask = nil }
                    if self.message == Self.waitForSyncBeforeForgetMessage {
                        self.message = nil
                    }
                    if self.searchTracker.isAwaited(setup.asked) {
                        let btProblem = setup.isPretend ? nil : self.bluetoothProblemLocked()
                        self.showNotSearchedLocked(error: error, bluetoothProblem: btProblem)
                    }
                    return self.buildSnapshotLocked()
                }
                self.refreshPairing()
                self.notify(snap)
            }
        }
        lock.withLock {
            if self.opGeneration == setup.gen && self.isFinding {
                self.activeTask = task
            }
        }
        return initialSnap
    }

    /// Picks a candidate from the search list. Asks confirmation first when `RingPin.choice`
    /// returns `.confirm` and `confirmed == false`; otherwise connects via `RingTryout.run`,
    /// saves the pin only once it answers, and starts the first sync over the open connection.
    public func chooseRing(peripheralID: UUID, confirmed: Bool, timeZone: TimeZone) -> SyncStatusSnapshot {
        let (decision, initialSnap): ((gen: Int64, candidate: RingCandidate, nextPin: RingPin, link: any RingLink, isPretend: Bool)?, SyncStatusSnapshot) = lock.withLock {
            lastTimeZone = timeZone
            guard !isFinding, !isSyncing, activeTask == nil else {
                return (nil, buildSnapshotLocked())
            }
            guard let candidate = candidates.first(where: { $0.peripheralID == peripheralID }) else {
                return (nil, buildSnapshotLocked())
            }
            guard !mustBeAloneLocked(candidate) else {
                return (nil, buildSnapshotLocked())
            }

            let currentPin = currentEffectivePinLocked()
            let nextPin: RingPin
            switch RingPin.choice(candidate, current: currentPin) {
            case .pin(let pin):
                nextPin = pin
            case .confirm(let pin):
                guard confirmed else {
                    confirming = candidate
                    return (nil, buildSnapshotLocked())
                }
                nextPin = pin
            case .cannotPin:
                return (nil, buildSnapshotLocked())
            }

            opGeneration += 1
            activeOpCancelled = false
            let gen = opGeneration
            confirming = nil
            message = nil
            choiceMessage = nil
            isFinding = true
            connectingTo = candidate
            let (link, isPretend) = activeLinkLocked()
            return ((gen, candidate, nextPin, link, isPretend), buildSnapshotLocked())
        }

        notify(initialSnap)
        guard let decision else { return initialSnap }

        let task = Task { [weak self] in
            guard let self else { return }
            self.tryoutActiveBox.setActive(true)
            let end = await RingTryout.run(
                decision.nextPin,
                link: decision.link,
                pins: self.trialPins,
                timeouts: self.timeouts
            )
            self.tryoutActiveBox.setActive(false)
            let cancelledNow = Task.isCancelled || self.lock.withLock {
                self.activeOpCancelled || self.opGeneration != decision.gen
            }
            if end != .reached || cancelledNow {
                if end == .reached {
                    await decision.link.disconnect()
                    self.trialPins.drop()
                }
                let failedSnap = self.lock.withLock { () -> SyncStatusSnapshot in
                    self.isFinding = false
                    self.connectingTo = nil
                    self.firstSyncInProgress = false
                    if self.message == Self.waitForSyncBeforeForgetMessage {
                        self.message = nil
                    }
                    if self.opGeneration == decision.gen {
                        self.activeTask = nil
                        self.activeOpCancelled = false
                    }
                    let btProblem = decision.isPretend ? nil : self.bluetoothProblemLocked()
                    let reportedEnd: RingTryoutEnd = (end == .reached) ? .cancelled : end
                    self.choiceMessage = Self.tryoutMessage(
                        reportedEnd,
                        bluetooth: btProblem,
                        name: decision.candidate.name,
                        keeping: self.stateStore.state.ringName
                    )
                    return self.buildSnapshotLocked()
                }
                self.refreshPairing()
                self.notify(failedSnap)
                return
            }

            #if DEBUG
            if let hook = self.debugBeforeKeepReachedRing {
                await hook()
            }
            #endif

            // Reached! Decide Cancel vs (atomic reset + new pin save + first sync start) ONCE
            // under the controller's lock so Cancel can never slip between tryout and first sync.
            await self.keepReachedRing(
                gen: decision.gen,
                candidate: decision.candidate,
                link: decision.link,
                isPretend: decision.isPretend,
                timeZone: timeZone
            )
        }
        lock.withLock {
            if self.opGeneration == decision.gen && self.isFinding {
                self.activeTask = task
            }
        }
        return initialSnap
    }

    /// Cancels an open confirmation dialog, an in-progress first connection, or a first sync that
    /// has just started right after choosing a ring (#269, point 6).
    public func cancelChoosing() -> SyncStatusSnapshot {
        let (taskToCancel, storeToCancel, wasSyncing): (Task<Void, Never>?, AndroidRingStore?, Bool) = lock.withLock {
            confirming = nil
            if connectingTo != nil || firstSyncInProgress {
                activeOpCancelled = true
                return (activeTask, firstSyncInProgress ? ringStore : nil, isSyncing)
            }
            return (nil, nil, false)
        }
        storeToCancel?.running.cancel()
        taskToCancel?.cancel()
        if taskToCancel != nil && !wasSyncing {
            realLink.cancelConnectionNow()
            #if DEBUG
            lock.withLock { pretendLink?.cancelConnectionNow() }
            #endif
        }
        let snap = statusSnapshot()
        notify(snap)
        return snap
    }

    /// Saves updated sensor logging preferences (HR interval, SpO2, stress) applying only the
    /// fields passed as non-nil so two rapid UI edits never overwrite each other, and marks the
    /// ring as needing confirmation on the next sync or when the user taps Apply
    /// (mirrors `RingSyncModel.setLoggingPreferences`).
    public func setLoggingPreferences(
        hrIntervalMinutes: Int?,
        spo2Enabled: Bool?,
        stressEnabled: Bool?
    ) -> SyncStatusSnapshot {
        let snap = lock.withLock { () -> SyncStatusSnapshot in
            let current = stateStore.state.loggingPrefs
            let next = RingLoggingPreferences(
                hrIntervalMinutes: hrIntervalMinutes ?? current.hrIntervalMinutes,
                spo2Enabled: spo2Enabled ?? current.spo2Enabled,
                stressEnabled: stressEnabled ?? current.stressEnabled
            )
            if next != current {
                do {
                    try stateStore.update { s in
                        s.loggingPrefs = next
                        s.loggingIsOn = false
                    }
                    if message == Self.couldNotSaveLoggingSettingsMessage {
                        message = nil
                    } else if let currentMessage = message,
                              currentMessage.hasSuffix(AndroidWording.pendingLoggingChangesSuffix) {
                        message = String(currentMessage.dropLast(AndroidWording.pendingLoggingChangesSuffix.count))
                    }
                } catch {
                    message = Self.couldNotSaveLoggingSettingsMessage
                }
            }
            return buildSnapshotLocked()
        }
        notify(snap)
        return snap
    }

    /// "Turn on overnight logging" / "Apply logging settings to ring" (mirrors `RingSyncModel.turnOnLogging`):
    /// runs one sync that writes only the settings differing from `loggingPrefs` and verifies read-back.
    public func turnOnLogging(timeZone: TimeZone) -> SyncStatusSnapshot {
        let blockedSnap: SyncStatusSnapshot? = lock.withLock {
            lastTimeZone = timeZone
            if syncProblem == .dataFromNewerVersion {
                message = nil
                return buildSnapshotLocked()
            }
            return nil
        }
        if let blockedSnap {
            notify(blockedSnap)
            return blockedSnap
        }
        let (started, snap) = runSyncInternal(
            stepsOnly: false,
            userActive: true,
            onOpening: false,
            applyLogging: true,
            trigger: .manual,
            timeZone: timeZone
        )
        if !started {
            let errSnap = lock.withLock { () -> SyncStatusSnapshot in
                // Only tell the user to wait for a sync when one is actually busy;
                // idle blockers (missing phone identity, unreadable DB, no ring) already
                // populate `syncProblem` / `customProblemText`.
                if message == nil && (isSyncing || isFinding || activeTask != nil) {
                    message = "Raavu couldn't start. Wait for the sync to finish, then try again."
                }
                return buildSnapshotLocked()
            }
            notify(errSnap)
            return errSnap
        }
        return snap
    }

    /// Starts "Sync now". A second tap while any search, tryout, or sync runs is ignored cleanly
    /// and never starts a second sync.
    public func startSync(timeZone: TimeZone, trigger: SyncTrigger = .manual) -> SyncStatusSnapshot {
        runSyncInternal(
            stepsOnly: false,
            userActive: true,
            onOpening: false,
            applyLogging: false,
            trigger: trigger,
            timeZone: timeZone
        ).snapshot
    }

    /// Cancels any active search, first connection, or sync cleanly, disconnecting the ring and
    /// leaving the controller ready for the next sync.
    public func cancelSync() -> SyncStatusSnapshot {
        let (task, store, wasSyncing, snap) = lock.withLock { () -> (Task<Void, Never>?, AndroidRingStore?, Bool, SyncStatusSnapshot) in
            searchTracker.leave()
            confirming = nil
            let syncingNow = isSyncing
            if isFinding || isSyncing || activeTask != nil {
                activeOpCancelled = true
            }
            return (activeTask, ringStore, syncingNow, buildSnapshotLocked())
        }
        store?.running.cancel()
        task?.cancel()
        // When a SyncEngine run is active, let SyncEngine.closeLink run disconnectAndDrainResult()
        // so queued packets (including a late 0x81 clock rejection) finish draining instead of being
        // dropped in the window right before disconnect starts (#269 point 3).
        if !wasSyncing {
            realLink.cancelConnectionNow()
            #if DEBUG
            lock.withLock { pretendLink?.cancelConnectionNow() }
            #endif
        }
        notify(snap)
        return snap
    }

    /// Forgets the saved ring and clears device-specific sync state (`resetDeviceSyncState`),
    /// leaving all historical readings in `ring.db` untouched.
    /// Refuses while a sync, search, or first connection is still running/ending so an ending sync
    /// can never write the old ring's settings back after forgetting, and reports disk save errors.
    public func forgetRing(timeZone: TimeZone) -> SyncStatusSnapshot {
        let refusedSnap: SyncStatusSnapshot? = lock.withLock {
            lastTimeZone = timeZone
            if (try? DataGate.shared.check()) == nil || AndroidDeleteAllRuntime.blocksWork {
                return buildSnapshotLocked()
            }
            if isSyncing || isFinding || activeTask != nil || AndroidBackupRuntime.isBusy {
                message = Self.waitForSyncBeforeForgetMessage
                return buildSnapshotLocked()
            }
            return nil
        }
        if let refusedSnap {
            notify(refusedSnap)
            return refusedSnap
        }

        let wall = AndroidRingStore.phoneNow(at: nowProvider(), timeZone: timeZone).wall
        do {
            try stateStore.forgetRing(wallNow: wall)
        } catch {
            let errSnap = lock.withLock { () -> SyncStatusSnapshot in
                message = "Could not forget the saved ring because settings could not be saved on this phone. Try again."
                return buildSnapshotLocked()
            }
            notify(errSnap)
            return errSnap
        }

        let snap = lock.withLock { () -> SyncStatusSnapshot in
            lastTimeZone = timeZone
            pairedToThisPhone = false
            candidates = []
            searched = false
            confirming = nil
            choiceMessage = nil
            message = nil
            if syncProblem != .dataFromNewerVersion && syncProblem != .cannotOpenData {
                syncProblem = nil
                customProblemText = nil
            }
            return buildSnapshotLocked()
        }
        notify(snap)
        return snap
    }

    /// Waits for any currently running async operation (search, tryout, or sync) to finish.
    /// Intended for tests so tests never rely on arbitrary sleeps.
    public func waitForIdle() async {
        while true {
            let task = lock.withLock { activeTask }
            guard let task else { return }
            await task.value
            // A tryout chains into the first sync; loop once more if a follow-up task started.
            if lock.withLock({ activeTask == nil }) { return }
        }
    }

    public func statusSnapshot(
        timeZone: TimeZone? = nil,
        use24HourClock: Bool? = nil,
        locale: Locale? = nil
    ) -> SyncStatusSnapshot {
        let liveWake = readSettingsWakeMinute()
        return lock.withLock {
            cachedSettingsWakeMinute = liveWake
            if let timeZone { lastTimeZone = timeZone }
            if let use24HourClock { lastUse24HourClock = use24HourClock }
            if let locale { lastLocale = locale }
            recheckBluetoothLocked()
            return buildSnapshotLocked()
        }
    }

    public func readBatteryOverviewSync(
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?
    ) throws -> BatteryOverview {
        openStoreIfNeeded()
        let (store, problem): (AndroidRingStore?, SyncProblem?) = lock.withLock {
            (ringStore, syncProblem)
        }
        guard let store else {
            if problem == .dataFromNewerVersion {
                throw AndroidRingStore.StoreError.newerVersion
            }
            throw AndroidRingStore.StoreError.cannotOpen
        }
        final class ResultBox: @unchecked Sendable {
            var result: Result<BatteryOverview, Error>?
        }
        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                let data = try await store.readBatteryOverview(
                    now: now,
                    timeZone: timeZone,
                    batterySince: batterySince
                )
                box.result = .success(data)
            } catch {
                box.result = .failure(error)
            }
            sem.signal()
        }
        sem.wait()
        switch box.result {
        case .success(let data): return data
        case .failure(let err): throw err
        case nil: throw AndroidRingStore.StoreError.cannotOpen
        }
    }

    internal var currentOpGeneration: Int64 {
        lock.withLock { opGeneration }
    }

    public var currentTimeZone: TimeZone {
        lock.withLock { lastTimeZone }
    }

    public var busyForDataOperations: Bool {
        lock.withLock { isFinding || isSyncing || connectingTo != nil || activeTask != nil }
    }

    public func backupUnavailableLine() -> String? {
        openStoreIfNeeded()
        return lock.withLock {
            ringStore == nil ? StoreAvailability.backupBlockedLine(syncProblem) : nil
        }
    }

    public func databaseBytesSync() -> Int64 {
        openStoreIfNeeded()
        let store = lock.withLock { ringStore }
        guard let store else { return 0 }
        final class Box: @unchecked Sendable { var bytes: Int64 = 0 }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            box.bytes = await store.databaseBytes()
            sem.signal()
        }
        sem.wait()
        return box.bytes
    }

    public func writeBackupSync(toPath path: String) throws -> PhoneBackupCopy {
        try DataGate.shared.check()
        openStoreIfNeeded()
        let (store, problem): (AndroidRingStore?, SyncProblem?) = lock.withLock {
            (ringStore, syncProblem)
        }
        guard let store else {
            if problem == .dataFromNewerVersion {
                throw AndroidRingStore.StoreError.newerVersion
            }
            throw AndroidRingStore.StoreError.cannotOpen
        }
        final class Box: @unchecked Sendable { var result: Result<PhoneBackupCopy, Error>? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                box.result = .success(try await store.writeBackup(toPath: path))
            } catch {
                box.result = .failure(error)
            }
            sem.signal()
        }
        sem.wait()
        switch box.result {
        case .success(let copy): return copy
        case .failure(let err): throw err
        case nil: throw AndroidRingStore.StoreError.cannotOpen
        }
    }

    public func importPhoneBackupSync(
        atPath path: String,
        now: Date,
        timeZone: TimeZone
    ) throws -> (report: HistoryImportReport, hasReadings: Bool) {
        try DataGate.shared.check()
        openStoreIfNeeded()
        let (store, problem): (AndroidRingStore?, SyncProblem?) = lock.withLock {
            (ringStore, syncProblem)
        }
        guard let store else {
            if problem == .dataFromNewerVersion {
                throw AndroidRingStore.StoreError.newerVersion
            }
            throw AndroidRingStore.StoreError.cannotOpen
        }
        final class Box: @unchecked Sendable { var result: Result<(report: HistoryImportReport, hasReadings: Bool), Error>? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                box.result = .success(try await store.importPhoneBackup(atPath: path, now: now, timeZone: timeZone))
            } catch {
                box.result = .failure(error)
            }
            sem.signal()
        }
        sem.wait()
        switch box.result {
        case .success(let outcome):
            // Mark restored history WITHOUT touching pinnedRing or ringName so a new phone
            // still has to choose its ring again.
            let snap = lock.withLock { () -> SyncStatusSnapshot in
                if outcome.hasReadings {
                    dbHasReadings = true
                    _ = try? stateStore.update { $0.phoneHasData = true }
                }
                if outcome.report.rowsAdded > 0 || outcome.hasReadings {
                    dataGeneration += 1
                }
                return buildSnapshotLocked()
            }
            notify(snap)
            return outcome
        case .failure(let err):
            throw err
        case nil:
            throw AndroidRingStore.StoreError.cannotOpen
        }
    }

    /// Cancels any active operation, waits for it to finish, and closes both SQLite connections
    /// before `DeleteAllFlow` removes files on disk (Promise D8).
    public func closeForDeletion() async {
        _ = cancelSync()
        let task = lock.withLock { activeTask }
        await task?.value
        let store = lock.withLock { () -> AndroidRingStore? in
            let s = ringStore
            ringStore = nil
            dbHasReadings = false
            isFinding = false
            isSyncing = false
            connectingTo = nil
            confirming = nil
            candidates = []
            searched = false
            return s
        }
        await store?.closeForDeletion()
    }

    public func currentDataGeneration() -> Int {
        lock.withLock { dataGeneration }
    }

    /// Effective wake-up time used by sync: always read live from `raavu-settings.json` (outside
    /// `lock`, Round 3 Point 4 & Note B), falling back to `stateStore.state.wakeMinute`.
    public var effectiveWakeMinute: Int {
        let liveWake = readSettingsWakeMinute()
        return lock.withLock {
            cachedSettingsWakeMinute = liveWake
            return liveWake ?? stateStore.state.wakeMinute
        }
    }

    /// Reads the live wake-up time from `raavu-settings.json`. Must be called OUTSIDE `lock` so
    /// snapshots and sync progress ticks never perform file I/O or JSON parsing while holding `lock`.
    private func readSettingsWakeMinute() -> Int? {
        switch AndroidSettingsStore.read(storageDir: storageDir, migrateWakeMinute: false) {
        case .loaded(let s):
            return s.wakeMinute
        case .damaged(_, let s, _, let canRecover) where canRecover:
            return s.wakeMinute
        default:
            return nil
        }
    }

    /// Snapshot of sync/settings state used by `TodayPageBuilder` for the live database.
    public func todaySyncContext() -> TodayPageBuilder.SyncContext {
        let liveWake = readSettingsWakeMinute()
        return lock.withLock {
            cachedSettingsWakeMinute = liveWake
            let s = stateStore.state
            return TodayPageBuilder.SyncContext(
                hasRing: s.pinnedRing != nil,
                isSyncing: isSyncing,
                syncStageLabel: syncStageLabel,
                syncProblemCode: syncProblem.map { String(describing: $0) },
                syncProblemText: customProblemText ?? AndroidWording.syncProblemText(for: syncProblem),
                lastSync: s.lastSync,
                syncLog: s.syncLog,
                loggingIsOn: s.loggingIsOn,
                clockSent: stateStore.clockPolicy().lastSetDay != nil,
                wakeMinute: liveWake ?? s.wakeMinute,
                openCards: s.openCards,
                batterySince: s.batterySinceISO.flatMap(WallMinute.init(iso:)),
                dataGeneration: dataGeneration
            )
        }
    }

    /// Snapshot of sync/settings state used by `TrendsPageBuilder` for the live database.
    public func trendsSyncContext() -> TrendsPageBuilder.SyncContext {
        lock.withLock {
            let s = stateStore.state
            return TrendsPageBuilder.SyncContext(
                hasRing: s.pinnedRing != nil,
                isSyncing: isSyncing,
                syncStageLabel: syncStageLabel,
                syncProblemCode: syncProblem.map { String(describing: $0) },
                syncProblemText: customProblemText ?? AndroidWording.syncProblemText(for: syncProblem),
                lastSync: s.lastSync,
                syncLog: s.syncLog,
                batterySince: s.batterySinceISO.flatMap(WallMinute.init(iso:)),
                settledWeekEnd: s.settledWeekEnd,
                seenWeekEnd: s.seenWeekEnd,
                dataGeneration: dataGeneration
            )
        }
    }

    /// Records a settled weekly summary end date in `AndroidStateStore` (mirrors `RingSyncModel.weekSettled`).
    public func recordWeekSettled(_ weekEnd: String) {
        lock.withLock {
            let stored = stateStore.state.settledWeekEnd
            if stored.map({ $0 < weekEnd }) ?? true {
                _ = try? stateStore.update { s in
                    s.settledWeekEnd = weekEnd
                }
            }
        }
    }

    /// Marks the shown Last-week summary as seen in `AndroidStateStore` (mirrors `RingSyncModel.markWeekSeen`).
    public func markWeekSeen(_ weekEnd: String) -> Bool {
        lock.withLock {
            if stateStore.state.seenWeekEnd == weekEnd {
                return true
            }
            return (try? stateStore.update { s in
                s.seenWeekEnd = weekEnd
            }) != nil
        }
    }

    /// Synchronously reads Trends & Last-week data from the live WAL-enabled `AndroidRingStore` actor.
    public func readTrendsHistorySync(
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?,
        ownSleepNeed: Int? = nil
    ) throws -> TrendsHistoryData {
        openStoreIfNeeded()
        let (store, problem): (AndroidRingStore?, SyncProblem?) = lock.withLock {
            (ringStore, syncProblem)
        }
        guard let store else {
            if problem == .dataFromNewerVersion {
                throw AndroidRingStore.StoreError.newerVersion
            }
            throw AndroidRingStore.StoreError.cannotOpen
        }
        final class ResultBox: @unchecked Sendable {
            var result: Result<TrendsHistoryData, Error>?
        }
        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                let data = try await store.readTrendsData(
                    now: now,
                    timeZone: timeZone,
                    batterySince: batterySince,
                    ownSleepNeed: ownSleepNeed
                )
                box.result = .success(data)
            } catch {
                box.result = .failure(error)
            }
            sem.signal()
        }
        sem.wait()
        switch box.result {
        case .success(let data): return data
        case .failure(let err): throw err
        case nil: throw AndroidRingStore.StoreError.cannotOpen
        }
    }

    // MARK: - Part 4a Setup, Settings & Sleep Times Hooks

    public func clearSearchListForSetup() {
        let snap: SyncStatusSnapshot = lock.withLock {
            searchTracker.leave()
            candidates = []
            searched = false
            choiceMessage = nil
            confirming = nil
            return buildSnapshotLocked()
        }
        notify(snap)
    }

    public func keepSavedRingForSetup() {
        let snap: SyncStatusSnapshot? = lock.withLock {
            guard stateStore.state.pinnedRing != nil, !isFinding else { return nil }
            searchTracker.leave()
            candidates = []
            searched = false
            choiceMessage = nil
            confirming = nil
            return buildSnapshotLocked()
        }
        if let snap { notify(snap) }
    }

    private static let wakeSyncStartupProblemText =
        "Your chosen wake-up time is in use, but Raavu couldn't update its copy in the ring settings file just now and will try again at the next sync."
    private static let syncStateWriteProblemText =
        "Raavu couldn't update its ring settings file on this phone just now and will try again at the next sync."

    public func setWakeMinuteFromSettings(_ wakeMinute: Int) throws {
        let clamped = AutoSyncPolicy.forWake(wakeMinute).wakeMinute
        let outcome: (snap: SyncStatusSnapshot?, thrown: Error?) = lock.withLock {
            cachedSettingsWakeMinute = clamped
            let changed = stateStore.state.wakeMinute != clamped
            if changed {
                do {
                    _ = try stateStore.update { $0.wakeMinute = clamped }
                } catch {
                    // Publish wakeCopyMatchesSettings = false before throwing so cached status
                    // cannot later look repaired on rotation or same-process reopen.
                    return (buildSnapshotLocked(), error)
                }
            }
            let clearedStartupProblem = (customProblemText == Self.wakeSyncStartupProblemText)
            if clearedStartupProblem {
                syncProblem = nil
                customProblemText = nil
            }
            guard changed || clearedStartupProblem else { return (nil, nil) }
            return (buildSnapshotLocked(), nil)
        }
        if let snap = outcome.snap { notify(snap) }
        if let err = outcome.thrown { throw err }
    }

    public func setOwnSleepNeedFromSettings(_ minutes: Int?) {
        let store = lock.withLock { ringStore }
        guard let store else { return }
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await store.setOwnSleepNeed(minutes)
            sem.signal()
        }
        sem.wait()
    }

    public func sleepTimeChoicesSync(dayISO: String) -> SleepTimeChoices? {
        openStoreIfNeeded()
        let store = lock.withLock { ringStore }
        guard let store else { return nil }
        final class Box: @unchecked Sendable { var value: SleepTimeChoices? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            box.value = try? await store.sleepTimeChoices(dayISO)
            sem.signal()
        }
        sem.wait()
        return box.value
    }

    public func correctSleepSync(dayISO: String, to correction: SleepCorrection?) -> Bool {
        openStoreIfNeeded()
        let store = lock.withLock { ringStore }
        guard let store else { return false }
        final class Box: @unchecked Sendable { var ok = false }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                try await store.correctSleep(dayISO, to: correction)
                box.ok = true
            } catch {
                box.ok = false
            }
            sem.signal()
        }
        sem.wait()
        if box.ok {
            let snap = lock.withLock { () -> SyncStatusSnapshot in
                dataGeneration += 1
                return buildSnapshotLocked()
            }
            notify(snap)
        }
        return box.ok
    }

    /// Synchronously reads Today data from the live WAL-enabled `AndroidRingStore` actor
    /// (called off the Android main thread by `TodayPageBuilder`).
    public func readTodayHistorySync(
        requestedDay: RingDay?,
        now: Date,
        timeZone: TimeZone,
        batterySince: WallMinute?,
        ownSleepNeed: Int?
    ) throws -> TodayHistoryData {
        openStoreIfNeeded()
        let (store, problem): (AndroidRingStore?, SyncProblem?) = lock.withLock {
            (ringStore, syncProblem)
        }
        guard let store else {
            if problem == .dataFromNewerVersion {
                throw AndroidRingStore.StoreError.newerVersion
            }
            throw AndroidRingStore.StoreError.cannotOpen
        }
        final class ResultBox: @unchecked Sendable {
            var result: Result<TodayHistoryData, Error>?
        }
        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                let data = try await store.readTodayData(
                    requestedDay: requestedDay,
                    now: now,
                    timeZone: timeZone,
                    batterySince: batterySince,
                    ownSleepNeed: ownSleepNeed
                )
                box.result = .success(data)
            } catch {
                box.result = .failure(error)
            }
            sem.signal()
        }
        sem.wait()
        switch box.result {
        case .success(let data): return data
        case .failure(let err): throw err
        case nil: throw AndroidRingStore.StoreError.cannotOpen
        }
    }

    // MARK: - Internal sync lifecycle

    private struct SyncLaunchPlan {
        let gen: Int64
        let store: AndroidRingStore
        let link: any RingLink
        let isPretend: Bool
        let bindingTag: String?
        let startedAt: Date
        let policy: AutoSyncPolicy
        let scope: PullScope
        let engineScope: SyncScope
        let writeProfile: SettingsProfile?
        let requestedLoggingPrefs: RingLoggingPreferences
        let openedEarly: Bool
        let stepsOnly: Bool
        let userActive: Bool
        let trigger: SyncTrigger
        let timeZone: TimeZone
        let loggingAsked: Bool
    }

    private enum KeepReachedDecision {
        case cancelled(SyncStatusSnapshot)
        case saveFailed(SyncStatusSnapshot)
        case committedNoSync(SyncStatusSnapshot)
        case committedAndStarted(readySnap: SyncStatusSnapshot, syncSnap: SyncStatusSnapshot)
    }

    private func keepReachedRing(
        gen: Int64,
        candidate: RingCandidate,
        link: any RingLink,
        isPretend: Bool,
        timeZone: TimeZone
    ) async {
        // Query non-lock state outside `lock`, then make the ENTIRE Cancel-vs-(save + start first
        // sync) decision atomically under `lock` so Cancel can never slip between them (Point 5).
        openStoreIfNeeded()
        let radioState = isPretend ? nil : radio.queryState()
        let liveSettingsWake = readSettingsWakeMinute()
        let wall = AndroidRingStore.phoneNow(at: nowProvider(), timeZone: timeZone).wall

        let decision: KeepReachedDecision = lock.withLock {
            cachedSettingsWakeMinute = liveSettingsWake
            guard opGeneration == gen, !activeOpCancelled, !Task.isCancelled else {
                trialPins.drop()
                isFinding = false
                connectingTo = nil
                if opGeneration == gen {
                    activeTask = nil
                    activeOpCancelled = false
                }
                return .cancelled(buildSnapshotLocked())
            }

            let prior = stateStore.state
            let switchedRing = trialPins.triesAnotherRing() ?? (prior.lastSync != nil || prior.loggingIsOn != nil)
            #if DEBUG
            let tag: String? = isPretend ? Self.pretendBindingTag : radioState?.phoneBindingTag
            #else
            let tag: String? = radioState?.phoneBindingTag
            #endif
            let reachedPin = trialPins.load()

            var saveErrorMessage: String?
            if let reachedPin, let tag, !tag.isEmpty {
                do {
                    try stateStore.commitReachedRing(
                        reachedPin,
                        phoneBindingTag: tag,
                        ringName: RingWording.candidateName(candidate.name),
                        switchedRing: switchedRing,
                        wallNow: wall
                    )
                } catch {
                    saveErrorMessage = "Could not save the chosen ring on this phone. Nothing was changed; try again."
                }
            } else {
                saveErrorMessage = "Could not save the chosen ring on this phone. Nothing was changed; try again."
            }
            trialPins.drop()

            if let saveErrorMessage {
                isFinding = false
                connectingTo = nil
                if opGeneration == gen {
                    activeTask = nil
                    activeOpCancelled = false
                }
                choiceMessage = saveErrorMessage
                return .saveFailed(buildSnapshotLocked())
            }

            // Committed! Transition directly into the first sync under the SAME lock acquisition so
            // any Cancel arriving immediately afterwards sees the new sync's `activeTask` and stops it.
            isFinding = false
            connectingTo = nil
            activeTask = nil
            activeOpCancelled = false
            pairedToThisPhone = false
            candidates = []
            searched = false
            if syncProblem == .anotherRingPaired || syncProblem == .ringNotRecognised {
                syncProblem = nil
                customProblemText = nil
            }
            let readySnap = buildSnapshotLocked()

            guard let launch = prepareSyncLaunchLocked(
                stepsOnly: false,
                userActive: true,
                onOpening: false,
                applyLogging: false,
                trigger: .manual,
                timeZone: timeZone,
                radioState: radioState
            ) else {
                return .committedNoSync(buildSnapshotLocked())
            }
            firstSyncInProgress = true
            let syncTask = spawnSyncTask(launch)
            activeTask = syncTask
            return .committedAndStarted(readySnap: readySnap, syncSnap: buildSnapshotLocked())
        }

        switch decision {
        case .cancelled(let snap):
            await link.disconnect()
            refreshPairing()
            notify(snap)
        case .saveFailed(let snap):
            await link.disconnect()
            refreshPairing()
            notify(snap)
        case .committedNoSync(let snap):
            await link.disconnect()
            notify(snap)
        case .committedAndStarted(let readySnap, let syncSnap):
            notify(readySnap)
            notify(syncSnap)
        }
    }

    /// Prepares sync state under `lock` and returns a `SyncLaunchPlan` when ready to start.
    /// Caller MUST hold `lock` and install the spawned `Task` into `activeTask` before unlocking.
    private func prepareSyncLaunchLocked(
        stepsOnly: Bool,
        userActive: Bool,
        onOpening: Bool,
        applyLogging: Bool,
        trigger: SyncTrigger,
        timeZone: TimeZone,
        radioState: RadioStateSnapshot?
    ) -> SyncLaunchPlan? {
        lastTimeZone = timeZone
        guard (try? DataGate.shared.check()) != nil,
              !AndroidDeleteAllRuntime.blocksWork,
              !AndroidBackupRuntime.isBusy,
              !isSyncing, !isFinding, activeTask == nil else {
            return nil
        }
        guard let store = ringStore else {
            if syncProblem != .dataFromNewerVersion {
                syncProblem = .cannotOpenData
                customProblemText = nil
            }
            return nil
        }
        let (link, isPretend) = activeLinkLocked()
        let effectiveRadioState = isPretend ? nil : (radioState ?? radio.queryState())
        #if DEBUG
        let bindingTag = isPretend ? Self.pretendBindingTag : effectiveRadioState?.phoneBindingTag
        #else
        let bindingTag = effectiveRadioState?.phoneBindingTag
        #endif

        // Fail clearly if keystore is transiently unavailable without claiming "no ring chosen".
        if !isPretend, let rs = effectiveRadioState, rs.phoneBindingTag == nil {
            syncProblem = .interrupted
            customProblemText = AndroidRingLink.defaultPhoneIdentityUnavailableMessage
            return nil
        }

        guard stateStore.state.pinnedRing != nil else {
            syncProblem = .noRingChosen
            customProblemText = nil
            return nil
        }

        let state = stateStore.state
        let startedAt = nowProvider()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let policy = AutoSyncPolicy.forWake(cachedSettingsWakeMinute ?? state.wakeMinute, calendar: cal)
        let openedEarly = onOpening && !stepsOnly && SmartWakeSync.isInEarlyWakeWindow(policy: policy, now: startedAt)
        let scope = policy.scope(state.syncLog, now: startedAt)
        let engineScope: SyncScope = stepsOnly
            ? .steps(yesterday: policy.readsYesterdaysSteps(state.syncLog, now: startedAt))
            : Self.syncScope(scope)
        let requestedLoggingPrefs = state.loggingPrefs
        let desiredProfile = AndroidRingStore.loggingProfile(for: requestedLoggingPrefs)
        let loggingKnown = SettingsKnown(confirmed: state.loggingIsOn, unread: state.loggingUnread)
        let writeProfile: SettingsProfile? = stepsOnly
            ? nil
            : (applyLogging ? desiredProfile : loggingKnown.toPass(desiredProfile))

        opGeneration += 1
        activeOpCancelled = false
        let gen = opGeneration
        isSyncing = true
        activeSyncStartedAt = startedAt
        syncFraction = 0
        syncStageLabel = SyncStageKind.connecting.label
        syncProblem = nil
        customProblemText = nil
        searched = false
        message = nil

        return SyncLaunchPlan(
            gen: gen,
            store: store,
            link: link,
            isPretend: isPretend,
            bindingTag: bindingTag,
            startedAt: startedAt,
            policy: policy,
            scope: scope,
            engineScope: engineScope,
            writeProfile: writeProfile,
            requestedLoggingPrefs: requestedLoggingPrefs,
            openedEarly: openedEarly,
            stepsOnly: stepsOnly,
            userActive: userActive,
            trigger: trigger,
            timeZone: timeZone,
            loggingAsked: applyLogging && !stepsOnly
        )
    }

    private func spawnSyncTask(_ launch: SyncLaunchPlan) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            let cancelledBeforeStart = Task.isCancelled || self.lock.withLock {
                self.activeOpCancelled && self.opGeneration == launch.gen
            }
            if cancelledBeforeStart {
                await launch.link.disconnect()
                await self.finishSync(
                    gen: launch.gen,
                    nil,
                    store: launch.store,
                    scope: launch.scope,
                    stepsOnly: launch.stepsOnly,
                    openedEarly: launch.openedEarly,
                    startedAt: launch.startedAt,
                    nightBefore: .unknown,
                    rereadNight: false,
                    isPretend: launch.isPretend,
                    loggingAsked: launch.loggingAsked,
                    writeProfile: launch.writeProfile,
                    requestedLoggingPrefs: launch.requestedLoggingPrefs
                )
                return
            }

            let nightBefore: NightOnPhone = launch.stepsOnly
                ? .unknown
                : ((try? await launch.store.night(now: launch.startedAt, timeZone: launch.timeZone)) ?? .unknown)
            let rereadNight = !launch.stepsOnly && SmartWakeSync.shouldReadNight(
                policy: launch.policy,
                log: self.stateStore.state.syncLog,
                now: launch.startedAt,
                night: nightBefore,
                userActive: launch.userActive
            )

            let cancelledAfterNightCheck = Task.isCancelled || self.lock.withLock {
                self.activeOpCancelled && self.opGeneration == launch.gen
            }
            if cancelledAfterNightCheck {
                await launch.link.disconnect()
                await self.finishSync(
                    gen: launch.gen,
                    nil,
                    store: launch.store,
                    scope: launch.scope,
                    stepsOnly: launch.stepsOnly,
                    openedEarly: launch.openedEarly,
                    startedAt: launch.startedAt,
                    nightBefore: nightBefore,
                    rereadNight: rereadNight,
                    isPretend: launch.isPretend,
                    loggingAsked: launch.loggingAsked,
                    writeProfile: launch.writeProfile,
                    requestedLoggingPrefs: launch.requestedLoggingPrefs
                )
                return
            }

            let result = await launch.store.sync(
                link: launch.link,
                stateStore: self.stateStore,
                bindingTag: launch.bindingTag,
                timeZone: launch.timeZone,
                scope: launch.engineScope,
                rereadNight: rereadNight,
                profile: launch.writeProfile,
                trigger: launch.trigger,
                timeouts: self.timeouts,
                now: self.nowProvider
            ) { [weak self] progress in
                self?.handleProgress(gen: launch.gen, progress, store: launch.store)
            }

            await self.finishSync(
                gen: launch.gen,
                result,
                store: launch.store,
                scope: launch.scope,
                stepsOnly: launch.stepsOnly,
                openedEarly: launch.openedEarly,
                startedAt: launch.startedAt,
                nightBefore: nightBefore,
                rereadNight: rereadNight,
                isPretend: launch.isPretend,
                loggingAsked: launch.loggingAsked,
                writeProfile: launch.writeProfile,
                requestedLoggingPrefs: launch.requestedLoggingPrefs
            )
        }
    }

    @discardableResult
    private func runSyncInternal(
        stepsOnly: Bool,
        userActive: Bool,
        onOpening: Bool,
        applyLogging: Bool,
        trigger: SyncTrigger,
        timeZone: TimeZone
    ) -> (started: Bool, snapshot: SyncStatusSnapshot) {
        openStoreIfNeeded()
        let liveSettingsWake = readSettingsWakeMinute()
        let (started, initialSnap): (Bool, SyncStatusSnapshot) = lock.withLock {
            cachedSettingsWakeMinute = liveSettingsWake
            guard let launch = prepareSyncLaunchLocked(
                stepsOnly: stepsOnly,
                userActive: userActive,
                onOpening: onOpening,
                applyLogging: applyLogging,
                trigger: trigger,
                timeZone: timeZone,
                radioState: nil
            ) else {
                return (false, buildSnapshotLocked())
            }
            let task = spawnSyncTask(launch)
            activeTask = task
            return (true, buildSnapshotLocked())
        }
        notify(initialSnap)
        return (started, initialSnap)
    }

    private func handleProgress(gen: Int64, _ progress: SyncProgress, store: AndroidRingStore) {
        let snap = lock.withLock { () -> SyncStatusSnapshot? in
            guard isSyncing, opGeneration == gen else { return nil }
            syncFraction = progress.fractionComplete
            syncStageLabel = SyncStageKind.progressLabel(
                Self.stageKind(for: progress.stage),
                done: progress.completedRequests,
                of: progress.plannedRequests
            )
            return buildSnapshotLocked()
        }
        if let snap {
            notify(snap)
        }
        if progress.showsTodayEarly {
            Task { [weak self] in
                await self?.applyEarlyTodayDisplay(gen: gen, store: store)
            }
        }
    }

    internal func applyEarlyTodayDisplay(gen: Int64, store: AndroidRingStore) async {
        // Capture `startedAt` without mutating any shared read time ahead of the actor; `store.showStoredSoFar`
        // pairs `stepsReadAt` atomically with the advanced WAL snapshot ONLY when `beginReadSnapshot()` succeeds
        // so a failed/rolled-back read can never expose a newer read time next to older rows (Leftover #2).
        let startedAt: Date? = lock.withLock {
            guard isSyncing, opGeneration == gen else { return nil }
            return activeSyncStartedAt
        }
        guard let startedAt else { return }
        let advanced = await store.showStoredSoFar(stepsReadAt: startedAt)
        guard advanced else { return }
        let hasReadingsNow = await store.hasReadings()
        let earlySnap = lock.withLock { () -> SyncStatusSnapshot? in
            guard isSyncing, opGeneration == gen else { return nil }
            if hasReadingsNow {
                dbHasReadings = true
            }
            dataGeneration += 1
            return buildSnapshotLocked()
        }
        if let earlySnap {
            notify(earlySnap)
        }
    }

    private func finishSync(
        gen: Int64,
        _ result: SyncResult?,
        store: AndroidRingStore,
        scope: PullScope,
        stepsOnly: Bool,
        openedEarly: Bool,
        startedAt: Date,
        nightBefore: NightOnPhone,
        rereadNight: Bool,
        isPretend: Bool,
        loggingAsked: Bool,
        writeProfile: SettingsProfile?,
        requestedLoggingPrefs: RingLoggingPreferences
    ) async {
        let hasDataNow = await store.hasReadings()
        let liveSettingsWake = readSettingsWakeMinute()
        let finalSnap = lock.withLock { () -> SyncStatusSnapshot in
            cachedSettingsWakeMinute = liveSettingsWake
            if opGeneration == gen {
                activeTask = nil
                activeOpCancelled = false
            }
            isSyncing = false
            firstSyncInProgress = false
            activeSyncStartedAt = nil
            syncFraction = nil
            syncStageLabel = nil
            dbHasReadings = hasDataNow
            if message == Self.waitForSyncBeforeForgetMessage {
                message = nil
            }

            guard let result else {
                if let liveWake = liveSettingsWake, stateStore.state.wakeMinute != liveWake {
                    syncProblem = .interrupted
                    customProblemText = Self.wakeSyncStartupProblemText
                }
                return buildSnapshotLocked()
            }

            let outcome: PhoneSyncLog.Outcome
            switch result.outcome {
            case .complete: outcome = .complete
            case .partial: outcome = .partial
            case .failed, .cancelled: outcome = .failed
            }

            let btProblem = isPretend ? nil : bluetoothProblemLocked()
            let (rawProblem, customText) = Self.problemAndCustomText(for: result)
            let problem = rawProblem?.atTheEnd(bluetooth: btProblem)
            let held = problem == .anotherRingPaired
            let full = !stepsOnly && scope == .full
            let nightReply = PhoneSyncLog.NightReply(
                planned: full || rereadNight || openedEarly,
                reachedRing: result.reachedRing,
                nightsRead: result.nightsRead
            )

            var stateSaveFailed = false
            do {
                _ = try stateStore.update { s in
                    if let liveSettingsWake {
                        s.wakeMinute = liveSettingsWake
                    }
                    s.syncLog = s.syncLog.recording(
                        outcome,
                        full: full,
                        startedAt: startedAt,
                        heldBySystem: held,
                        stepsRead: result.todaysStepsRead,
                        yesterdaysStepsRead: result.yesterdaysStepsRead,
                        stepsOnly: stepsOnly,
                        openedEarly: openedEarly,
                        night: nightReply,
                        nightEndBefore: nightBefore.end
                    )
                    if outcome != .failed && !stepsOnly {
                        let rows = result.rows.values.reduce(0, +)
                        let batteryPercent = result.battery?.percent ?? s.lastSync?.battery
                        let batteryAt: Double? = result.battery != nil
                            ? startedAt.timeIntervalSince1970
                            : (s.lastSync?.batteryAtUnixSeconds ?? s.lastSync?.atUnixSeconds)
                        s.lastSync = StoredLastSync(
                            atUnixSeconds: startedAt.timeIntervalSince1970,
                            battery: batteryPercent,
                            batteryAtUnixSeconds: batteryPercent == nil ? nil : batteryAt,
                            rows: rows
                        )
                    }
                    if !result.settings.isEmpty {
                        let prefsChangedDuringSync = (s.loggingPrefs != requestedLoggingPrefs)
                        let summaryForResult: () -> String = {
                            if let writeProfile {
                                return Self.loggingWords(
                                    for: writeProfile,
                                    reported: result.settings,
                                    drift: result.settingsDrift
                                )
                            }
                            return Self.loggingWords(result.settings)
                        }
                        if prefsChangedDuringSync {
                            // Round 3 Blocker 1: This sync started with `requestedLoggingPrefs`, not
                            // the newer `s.loggingPrefs`, so it cannot confirm `s.loggingPrefs` (e.g.
                            // when a lost write read-back falls back to the pre-write value in
                            // SyncEngine and happens to equal a setting toggled back mid-sync). Keep
                            // `loggingIsOn = false` so Apply stays offered and the next whole sync
                            // sends `s.loggingPrefs`.
                            // Round 4: When this sync was given a `writeProfile`, always build the
                            // summary per setting of `writeProfile` (confirmed values + "<Setting> not
                            // confirmed" for drift/missing) instead of keeping an outdated summary.
                            if writeProfile != nil {
                                s.loggingSummary = summaryForResult()
                            } else {
                                // Leftover #12: On a read-only sync with a simultaneous phone edit,
                                // still update `s.loggingSummary` when the ring's reply contradicts
                                // `requestedLoggingPrefs` or confirms all settings, while keeping a
                                // prior confirmed line only if the read was cut short with no contrary
                                // evidence.
                                let requestedProfile = AndroidRingStore.loggingProfile(for: requestedLoggingPrefs)
                                var known = SettingsKnown(confirmed: s.loggingIsOn, unread: s.loggingUnread)
                                known.take(result.settings, for: requestedProfile)
                                if known.confirmed != true || requestedProfile.unconfirmed(by: result.settings).isEmpty {
                                    s.loggingSummary = Self.loggingWords(result.settings)
                                }
                            }
                            s.loggingIsOn = false
                            s.loggingUnread = false
                        } else {
                            let desired = AndroidRingStore.loggingProfile(for: s.loggingPrefs)
                            var known = SettingsKnown(confirmed: s.loggingIsOn, unread: s.loggingUnread)
                            known.take(result.settings, for: desired)
                            let isOn = known.confirmed == true
                            if !isOn || desired.unconfirmed(by: result.settings).isEmpty {
                                s.loggingSummary = summaryForResult()
                            }
                            s.loggingIsOn = isOn
                            s.loggingUnread = known.unread
                        }
                    }
                    if hasDataNow {
                        s.phoneHasData = true
                    }
                }
            } catch {
                stateSaveFailed = true
            }

            if stateSaveFailed, problem == nil {
                syncProblem = .interrupted
                customProblemText = (liveSettingsWake != nil && stateStore.state.wakeMinute != liveSettingsWake)
                    ? Self.wakeSyncStartupProblemText
                    : Self.syncStateWriteProblemText
            } else {
                syncProblem = problem
                customProblemText = customText
            }

            if loggingAsked {
                // Judge & word the Apply confirmation against the preferences THIS sync started
                // with (`requestedLoggingPrefs`), while `loggingIsOn` above keeps comparing against
                // the current saved preferences so any mid-sync edit stays pending.
                let requestedProfile = AndroidRingStore.loggingProfile(for: requestedLoggingPrefs)
                let hasNewerPendingEdit = stateStore.state.loggingPrefs != requestedLoggingPrefs
                if result.settings.isEmpty {
                    message = RingWording.settingsNotRead(after: problem)
                } else if requestedProfile.unconfirmed(by: result.settings).isEmpty {
                    message = hasNewerPendingEdit
                        ? AndroidWording.loggingAppliedWithPendingChangesMessage(for: requestedLoggingPrefs)
                        : AndroidWording.loggingAppliedMessage(for: requestedLoggingPrefs)
                } else {
                    message = "The ring didn't confirm every setting. Keep the ring close to the phone and try again."
                }
            }

            if hasDataNow || result.rows.values.reduce(0, +) > 0 {
                dataGeneration += 1
            }
            return buildSnapshotLocked()
        }
        await store.clearInFlightStepsReadAt()
        refreshPairing()
        notify(finalSnap)
    }

    // MARK: - Helpers

    #if DEBUG
    private static let pretendBindingTag = "raavu-debug-pretend-ring-binding"
    #endif

    private func openStoreIfNeeded() {
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return
        }
        lock.withLock {
            guard ringStore == nil else { return }
            do {
                let opened = try AndroidRingStore(dbPath: dbPath)
                ringStore = opened
                dbHasReadings = opened.initialHasReadings
                if syncProblem == .cannotOpenData || syncProblem == .dataFromNewerVersion {
                    syncProblem = nil
                    customProblemText = nil
                }
            } catch is RingSchemaError {
                syncProblem = .dataFromNewerVersion
                customProblemText = nil
            } catch {
                syncProblem = .cannotOpenData
                customProblemText = nil
            }
        }
    }

    private func activeLinkLocked() -> (any RingLink, Bool) {
        #if DEBUG
        if pretendRingEnabled {
            if let existing = pretendLink {
                return (existing, true)
            }
            let pace = pretendFastPace
                ? PretendRingLink.Pace(search: .milliseconds(25), connect: .milliseconds(25), request: .milliseconds(5))
                : .usual
            let tz = lastTimeZone
            let nowFn = nowProvider
            let created = PretendRingLink(
                pinStore: trialPins,
                defaults: pretendDefaults,
                pace: pace,
                today: {
                    WallMinute(instant: nowFn(), timeZone: tz)?.ringDay ?? PretendRingLink.phoneToday()
                }
            )
            pretendLink = created
            return (created, true)
        }
        #endif
        return (realLink, false)
    }

    private func currentEffectivePinLocked() -> RingPin? {
        #if DEBUG
        if pretendRingEnabled {
            return stateStore.effectivePin(currentPhoneBindingTag: Self.pretendBindingTag)
        }
        #endif
        return stateStore.effectivePin(currentPhoneBindingTag: radio.queryState().phoneBindingTag)
    }

    private func bluetoothProblemLocked() -> SyncProblem? {
        SyncProblem.bluetooth(allowed: !realLink.bluetoothNotAllowed, on: realLink.bluetoothIsPoweredOn)
    }

    private func recheckBluetooth() {
        lock.withLock {
            recheckBluetoothLocked()
        }
    }

    private func recheckBluetoothLocked() {
        let allowed = !realLink.bluetoothNotAllowed
        let on = realLink.bluetoothIsPoweredOn
        for problem in [SyncProblem.bluetoothOff, .bluetoothNotAllowed] where problem.isOver(allowed: allowed, on: on) {
            if choiceMessage == AndroidWording.syncProblemText(for: problem)
                || choiceMessage == RingWording.text(for: problem) {
                choiceMessage = nil
            }
            if syncProblem == problem {
                syncProblem = nil
                customProblemText = nil
            }
        }
    }

    private func refreshPairing() {
        let isPretend: Bool = lock.withLock {
            #if DEBUG
            return pretendRingEnabled
            #else
            return false
            #endif
        }
        guard !isPretend else {
            lock.withLock { pairedToThisPhone = false }
            return
        }
        let paired = realLink.pinnedRingIsPairedToThisPhone
        lock.withLock {
            guard connectingTo == nil else { return }
            if stateStore.state.pinnedRing == nil {
                pairedToThisPhone = false
            } else if let paired {
                pairedToThisPhone = paired
            }
        }
    }

    private func showFoundLocked(_ found: [RingCandidate]) {
        candidates = found
        searched = true
        if let pin = currentEffectivePinLocked(),
           case .several(let rings) = pin.match(in: found),
           !rings.contains(where: { mustBeAloneLocked($0) }) {
            choiceMessage = RingWording.severalRingsMatch(rings.map(\.name))
        }
    }

    private func showNotSearchedLocked(error: Error?, bluetoothProblem: SyncProblem?) {
        if syncProblem == .notFound {
            syncProblem = nil
            customProblemText = nil
        }
        if let linkErr = error as? RingLinkError,
           case .bluetoothUnavailable(let why) = linkErr {
            if let throttled = Self.formatScanThrottled(why) {
                choiceMessage = throttled
                return
            }
            if why.hasPrefix(AndroidRingLink.phoneIdentityUnavailablePrefix) {
                choiceMessage = String(why.dropFirst(AndroidRingLink.phoneIdentityUnavailablePrefix.count))
                return
            }
        }
        choiceMessage = AndroidWording.syncProblemText(for: bluetoothProblem) ?? RingWording.searchStopped
    }

    private func isChosenRingLocked(_ candidate: RingCandidate) -> Bool? {
        currentEffectivePinLocked().map { !RingPin.needsConfirmation(candidate, current: $0) }
    }

    private func mustBeAloneLocked(_ candidate: RingCandidate) -> Bool {
        guard isChosenRingLocked(candidate) != true else { return false }
        let others = candidates.filter { isChosenRingLocked($0) != true }.map(\.name)
        return FirstSetup.mustBeAlone(candidate.name, among: others)
    }

    private func buildSnapshotLocked() -> SyncStatusSnapshot {
        let s = stateStore.state
        let currentPin = currentEffectivePinLocked()
        let rows: [SyncCandidateSnapshot] = candidates.map { c in
            let chosen = currentPin.map { !RingPin.needsConfirmation(c, current: $0) }
            let needsConfirm = RingPin.needsConfirmation(c, current: currentPin)
            let subtitle = AndroidWording.candidateNote(paired: c.pairedToThisPhone, chosen: chosen)
            let alone = mustBeAloneLocked(c)
            return SyncCandidateSnapshot(
                peripheralID: c.peripheralID.uuidString,
                displayName: RingWording.candidateName(c.name),
                rssi: c.rssi,
                pairedToThisPhone: c.pairedToThisPhone,
                subtitle: subtitle,
                isChosenRing: chosen,
                needsConfirmation: needsConfirm,
                mustBeAlone: alone,
                looksTheSameNote: alone ? FirstSetup.looksTheSame : nil,
                modelNote: FirstSetup.modelNote(c.name)
            )
        }
        let problemText = customProblemText ?? AndroidWording.syncProblemText(for: syncProblem)
        let lastSyncedText = TodayPageBuilder.formatLock.withLock {
            let previousStyle = ClockText.style
            ClockText.style = lastUse24HourClock ? .hours24 : .hours12
            defer { ClockText.style = previousStyle }
            return AndroidWording.lastSyncedHeaderText(
                s.lastSync?.atUnixSeconds,
                now: nowProvider(),
                timeZone: lastTimeZone,
                locale: lastLocale
            )
        }
        let hasAnyMustBeAlone = rows.contains(where: { $0.mustBeAlone })
        let canSyncNow = (s.pinnedRing != nil) && !isSyncing && !isFinding && StoreAvailability.canSync(syncProblem)
        let showsProblem = RingWording.showsSyncProblem(syncProblem, finding: isFinding, searched: searched)
        let prefs = s.loggingPrefs
        let choices = RingLoggingPreferences.hrIntervalChoices.map {
            LoggingIntervalOption(
                minutes: $0,
                label: RingLoggingPreferences.intervalShortLabel($0),
                description: RingLoggingPreferences.intervalDescription($0)
            )
        }
        #if DEBUG
        let pretendOn = pretendRingEnabled
        #else
        let pretendOn = false
        #endif
        let wakeCopyMatches = cachedSettingsWakeMinute.map { s.wakeMinute == $0 } ?? false
        return SyncStatusSnapshot(
            revision: Self.nextRevision(),
            hasRing: s.pinnedRing != nil,
            ringName: s.ringName,
            pairedToThisPhone: pairedToThisPhone,
            isFinding: isFinding,
            connectingToName: connectingTo.map { RingWording.candidateName($0.name) },
            connectingMessage: connectingTo.map { RingWording.connecting(to: $0.name) },
            isSyncing: isSyncing,
            syncFraction: syncFraction,
            syncStageLabel: syncStageLabel,
            syncProblemCode: syncProblem.map { String(describing: $0) },
            syncProblemText: problemText,
            searched: searched,
            nothingFoundText: (searched && rows.isEmpty && choiceMessage == nil) ? RingWording.nothingFound : nil,
            tapYourRingText: AndroidWording.tapYourRing(prefs),
            candidates: rows,
            confirmingPeripheralID: confirming?.peripheralID.uuidString,
            confirmTitle: confirming != nil ? RingWording.confirmOtherRingTitle : nil,
            confirmMessage: confirming != nil ? RingWording.confirmOtherRing : nil,
            confirmActionLabel: confirming != nil ? RingWording.useThisRing : nil,
            choiceMessage: choiceMessage,
            message: message,
            lastSync: s.lastSync,
            loggingSummary: s.loggingSummary,
            loggingIsOn: s.loggingIsOn,
            loggingPrefs: prefs,
            hasData: s.phoneHasData || dbHasReadings,
            dataGeneration: dataGeneration,
            pretendRingEnabled: pretendOn,
            canSync: canSyncNow,
            showsSyncProblem: showsProblem,
            pairedToThisPhoneText: AndroidWording.pairedToThisPhone,
            sameNamesNote: hasAnyMustBeAlone ? FirstSetup.sameNamesNote : nil,
            lastSyncedText: lastSyncedText,
            readingsReceivedText: AndroidWording.readingsReceivedText(s.lastSync?.rows),
            loggingButtonLabel: AndroidWording.loggingButtonLabel(prefs: prefs),
            loggingNotReadText: AndroidWording.loggingNotReadText(newerVersion: syncProblem == .dataFromNewerVersion),
            loggingConfirmTitle: AndroidWording.loggingConfirmTitle,
            loggingConfirmMessage: prefs.confirmationMessage,
            loggingIntervalLabel: RingLoggingPreferences.intervalShortLabel(prefs.hrIntervalMinutes),
            loggingIntervalDescription: RingLoggingPreferences.intervalDescription(prefs.hrIntervalMinutes),
            loggingIntervalChoices: choices,
            loggingSettingsNote: AndroidWording.loggingSettingsNote,
            footerText: AndroidWording.ringFooter,
            wakeCopyMatchesSettings: wakeCopyMatches
        )
    }

    private func notify(_ snapshot: SyncStatusSnapshot) {
        let cb = lock.withLock { onStateChanged }
        cb?(snapshot)
    }

    public static func syncScope(_ scope: PullScope) -> SyncScope {
        switch scope {
        case .full: return .full
        case .todayOnly: return .todayOnly
        case .todayAndYesterday: return .todayAndYesterday
        }
    }

    public static func stageKind(for stage: SyncProgress.Stage) -> SyncStageKind {
        switch stage {
        case .connecting: return .connecting
        case .discovering: return .discovering
        case .disconnecting, .finished: return .updating
        case .request(let cmd):
            switch cmd {
            case .battery: return .battery
            case .activity: return .steps
            case .hrLog: return .heartRate
            case .hrv: return .hrv
            case .stress: return .stress
            case .settingsRead, .settingsWrite: return .settings
            case .setTime: return .clock
            case .v2(.sleep): return .sleep
            case .v2(.spo2): return .spo2
            case .v2(.temperature): return .temperature
            case .liveStart, .liveStop: return .updating
            }
        }
    }

    public static func loggingWords(_ settings: [RingSetting]) -> String {
        settings.map(Self.loggingWord(for:)).joined(separator: " · ")
    }

    /// Formats the "Overnight logging" summary for a sync that was given `writeProfile`: each
    /// setting of `writeProfile` confirmed by `reported` (and absent from `drift`) shows its
    /// confirmed wording; any setting in `drift`, missing from `reported`, or unconfirmed shows
    /// "<Feature> not confirmed" so neither a refusal nor a lost read-back hides confirmed edits
    /// or surfaces stale pre-write values.
    public static func loggingWords(
        for writeProfile: SettingsProfile,
        reported: [RingSetting],
        drift: [RingSetting]
    ) -> String {
        let driftKinds = Set(drift.map(\.kind))
        var reportedByKind: [SettingKind: RingSetting] = [:]
        for setting in reported {
            reportedByKind[setting.kind] = setting
        }
        return writeProfile.settings.map { wanted in
            if !driftKinds.contains(wanted.kind),
               let actual = reportedByKind[wanted.kind],
               actual == wanted {
                return loggingWord(for: actual)
            }
            return notConfirmedWord(for: wanted.kind)
        }.joined(separator: " · ")
    }

    private static func loggingWord(for setting: RingSetting) -> String {
        switch setting {
        case .heartRate(let on, let minutes): return on ? "Heart rate every \(minutes) min" : "Heart rate off"
        case .spo2(let on): return "SpO2 " + (on ? "on" : "off")
        case .stress(let on): return "Stress " + (on ? "on" : "off")
        case .hrv(let on): return "HRV " + (on ? "on" : "off")
        case .temperature(let on): return "Temperature " + (on ? "on" : "off")
        }
    }

    private static func notConfirmedWord(for kind: SettingKind) -> String {
        switch kind {
        case .heartRate: return "Heart rate not confirmed"
        case .spo2: return "SpO2 not confirmed"
        case .stress: return "Stress not confirmed"
        case .hrv: return "HRV not confirmed"
        case .temperature: return "Temperature not confirmed"
        }
    }

    public static func problemAndCustomText(for result: SyncResult) -> (SyncProblem?, String?) {
        if result.systemHold { return (.anotherRingPaired, nil) }
        guard let failure = result.failure else { return (nil, nil) }
        switch failure {
        case .connect(.heldBySystem):
            return (.anotherRingPaired, nil)
        case .connect(.ringNotRecognised):
            return (.ringNotRecognised, nil)
        case .connect(.connectFailed(let why)) where why == AndroidRingLink.unexpectedBondingMessage:
            return (.interrupted, AndroidRingLink.unexpectedBondingMessage)
        case .discovery(.discoveryFailed(let why)) where why == AndroidRingLink.unexpectedBondingMessage:
            return (.interrupted, AndroidRingLink.unexpectedBondingMessage)
        case .disconnected(let why) where why == AndroidRingLink.unexpectedBondingMessage:
            return (.interrupted, AndroidRingLink.unexpectedBondingMessage)
        case .connect(.ringNotFound), .connect(.connectTimedOut), .connect(.connectFailed):
            return (.notFound, nil)
        case .connect(.bluetoothNotAllowed), .discovery(.bluetoothNotAllowed), .write(.bluetoothNotAllowed):
            return (.bluetoothNotAllowed, nil)
        case .connect(.bluetoothUnavailable(let why)), .discovery(.bluetoothUnavailable(let why)), .write(.bluetoothUnavailable(let why)):
            if let throttled = formatScanThrottled(why) {
                return (.interrupted, throttled)
            }
            if why.hasPrefix(AndroidRingLink.phoneIdentityUnavailablePrefix) {
                return (.interrupted, String(why.dropFirst(AndroidRingLink.phoneIdentityUnavailablePrefix.count)))
            }
            return (.bluetoothOff, nil)
        case .connect(.noPinnedRing):
            return (.noRingChosen, nil)
        case .incomplete, .ringDateChanged:
            return (.partial, nil)
        case .alreadyRunning:
            return (nil, nil)
        default:
            return (.interrupted, nil)
        }
    }

    public static func tryoutMessage(
        _ end: RingTryoutEnd,
        bluetooth: SyncProblem?,
        name: String?,
        keeping current: String?
    ) -> String {
        let notConnected = RingWording.couldNotConnect(to: name, keeping: current)
        switch end {
        case .notReached(.connectFailed(let why)) where why == AndroidRingLink.unexpectedBondingMessage:
            return AndroidRingLink.unexpectedBondingMessage
        case .notReached(.discoveryFailed(let why)) where why == AndroidRingLink.unexpectedBondingMessage:
            return AndroidRingLink.unexpectedBondingMessage
        case .notReached(.bluetoothUnavailable(let why)):
            if let throttled = formatScanThrottled(why) { return throttled }
            if why.hasPrefix(AndroidRingLink.phoneIdentityUnavailablePrefix) {
                return String(why.dropFirst(AndroidRingLink.phoneIdentityUnavailablePrefix.count))
            }
            return AndroidWording.syncProblemText(for: bluetooth) ?? notConnected
        case .notReached(.bluetoothNotAllowed):
            return AndroidWording.syncProblemText(for: bluetooth) ?? notConnected
        case .reached, .notReached, .cancelled:
            return notConnected
        }
    }

    private static func formatScanThrottled(_ why: String) -> String? {
        guard why.hasPrefix(AndroidRingLink.scanThrottledPrefix) else { return nil }
        let secs = Int(why.dropFirst(AndroidRingLink.scanThrottledPrefix.count)) ?? 30
        if secs <= 1 {
            return "Android paused Bluetooth searches after too many tries. Wait a moment and try again."
        }
        return "Android paused Bluetooth searches after too many tries. Wait about \(secs) seconds and try again."
    }
}
