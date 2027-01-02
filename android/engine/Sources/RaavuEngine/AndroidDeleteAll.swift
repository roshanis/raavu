#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import RingDiaryCore
import RingKit
import RingStore

#if os(Android)
@_silgen_name("ALooper_forThread")
private func raavu_ALooper_forThread() -> OpaquePointer?

@_silgen_name("ALooper_acquire")
private func raavu_ALooper_acquire(_ looper: OpaquePointer)

@_silgen_name("ALooper_addFd")
private func raavu_ALooper_addFd(
    _ looper: OpaquePointer,
    _ fd: Int32,
    _ ident: Int32,
    _ events: Int32,
    _ callback: @convention(c) (Int32, Int32, UnsafeMutableRawPointer?) -> Int32,
    _ data: UnsafeMutableRawPointer?
) -> Int32

@_silgen_name("_dispatch_get_main_queue_handle_4CF")
private func raavu_dispatch_get_main_queue_handle() -> Int32

@_silgen_name("_dispatch_main_queue_callback_4CF")
private func raavu_dispatch_main_queue_callback(_ msg: UnsafeMutableRawPointer?)

private let raavuAndroidMainLooperLock = NSLock()
private var raavuAndroidMainLooperAttached = false

private func raavuDrainDispatchMainEventFd(_ fd: Int32) {
    var value: UInt64 = 0
    _ = withUnsafeMutableBytes(of: &value) { buf in
        read(fd, buf.baseAddress, buf.count)
    }
}

private func raavuAndroidMainLooperCallback(
    _ fd: Int32,
    _ events: Int32,
    _ data: UnsafeMutableRawPointer?
) -> Int32 {
    raavuDrainDispatchMainEventFd(fd)
    raavu_dispatch_main_queue_callback(nil)
    return 1
}

/// Bridges Swift 6.4's `libdispatch` main queue (`MainActor`) onto Android's main-thread
/// `ALooper`. Must be called on the OS main thread (`gettid() == getpid()`). Safe to call
/// repeatedly; attaches once per process.
private func ensureAndroidMainQueueAttached() {
    guard gettid() == getpid() else { return }
    raavuAndroidMainLooperLock.lock()
    if raavuAndroidMainLooperAttached {
        raavuAndroidMainLooperLock.unlock()
        return
    }
    raavuAndroidMainLooperLock.unlock()

    guard let looper = raavu_ALooper_forThread() else { return }
    let fd = raavu_dispatch_get_main_queue_handle()
    guard fd >= 0 else { return }

    raavuAndroidMainLooperLock.lock()
    defer { raavuAndroidMainLooperLock.unlock() }
    if raavuAndroidMainLooperAttached { return }
    raavu_ALooper_acquire(looper)
    // ALOOPER_POLL_CALLBACK = -2, ALOOPER_EVENT_INPUT = 1
    let added = raavu_ALooper_addFd(looper, fd, -2, 1, raavuAndroidMainLooperCallback, nil)
    if added == 1 {
        raavuAndroidMainLooperAttached = true
    }
}
#endif

/// Process-wide barrier coordinating every leaf disk write and standalone SQLite database open in
/// `RaavuEngine` against `DataGate` shutdown during Delete all my data (Promise D8, Round 1 Point 4).
///
/// Every leaf write (`writeAtomic`, `writeRawAtomic`, `ScoreRevisionFile.save`, `SleepTimes.write`,
/// privacy marker writes) and every standalone `RingHistory` / `RingDatabase` open runs inside
/// `withAccess`, which verifies `DataGate.shared.check()` and `!AndroidDeleteAllRuntime.blocksWork`
/// while holding `lock`. `shutAndDrain()` acquires `lock` (draining any in-flight leaf I/O to
/// completion before the first file is erased) and shuts `DataGate` atomically while holding `lock`.
/// Because `withAccess` only wraps synchronous leaf I/O (never actor hops or UI callbacks),
/// `shutAndDrain()` is guaranteed deadlock-free and establishes a strict happens-before boundary:
/// nothing paused before a write can recreate a file once deletion begins.
public enum AndroidDataGateBarrier {
    public struct Shut: Error, Sendable {
        public init() {}
    }

    private static let lock = NSRecursiveLock()

    public static func shutAndDrain() {
        lock.lock()
        defer { lock.unlock() }
        DataGate.shared.set(shut: true)
    }

    public static func openForRecovery() {
        lock.lock()
        defer { lock.unlock() }
        DataGate.shared.set(shut: false)
    }

    @discardableResult
    public static func withAccess<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try DataGate.shared.check()
        if AndroidDeleteAllRuntime.blocksWork {
            throw Shut()
        }
        return try body()
    }
}

/// Status snapshot for Delete all my data (Promise D8), driven by shared `RingDiaryCore.DeleteAllFlow`.
public struct DeleteAllStatusPayload: Codable, Equatable, Sendable {
    /// One of `"none"`, `"unknown"`, `"working"`, `"finishing"`, `"erasing"`, `"close_raavu"`, `"failed"`.
    public let state: String
    public let blocksWork: Bool
    public let hidesApp: Bool
    public let title: String
    public let body: String
    public let message: String?
    public let tryAgainLabel: String
    public let closeLabel: String
    public let leftParts: [String]
}

/// Distinct outcomes returned by Android's screen-lock prompt before Delete all my data.
public enum DeleteAllLockOutcome: Int32, Sendable {
    case cancelled = 0
    case confirmed = 1
    case unavailable = 2
}

/// Platform callbacks supplied by Android Kotlin (or Swift unit tests) for Delete all my data.
public struct DeleteAllPlatformCallbacks: Sendable {
    /// Native screen-lock confirmation outcome (`BiometricPrompt` on Android; `.confirmed`
    /// immediately if phone has no screen lock and the user already confirmed in the dialog).
    public let confirmDeviceLockOutcome: @Sendable () -> DeleteAllLockOutcome
    /// Deletes Android-only Keystore aliases (`raavu.ring.phone-binding.v1`, `raavu.backup.wrap.v1`),
    /// removes `raavu-backup-key.json`, releases persisted SAF folder permissions, and clears
    /// in-memory Kotlin persistence caches. Returns true only when all are confirmed gone.
    public let erasePlatformData: @Sendable () -> Bool
    /// Optional observer fired on every `DeleteAllFlow.state` transition with the encoded
    /// `EngineEnvelope<DeleteAllStatusPayload>` JSON so Compose updates immediately while erasing.
    public let onStateChanged: (@Sendable (String) -> Void)?

    public init(
        confirmDeviceLock: @escaping @Sendable () -> Bool = { false },
        erasePlatformData: @escaping @Sendable () -> Bool = { true },
        onStateChanged: (@Sendable (String) -> Void)? = nil
    ) {
        self.confirmDeviceLockOutcome = { confirmDeviceLock() ? .confirmed : .cancelled }
        self.erasePlatformData = erasePlatformData
        self.onStateChanged = onStateChanged
    }

    public init(
        confirmDeviceLockOutcome: @escaping @Sendable () -> DeleteAllLockOutcome,
        erasePlatformData: @escaping @Sendable () -> Bool = { true },
        onStateChanged: (@Sendable (String) -> Void)? = nil
    ) {
        self.confirmDeviceLockOutcome = confirmDeviceLockOutcome
        self.erasePlatformData = erasePlatformData
        self.onStateChanged = onStateChanged
    }
}

/// Android worker backing shared `RingDiaryCore.DeleteAllFlow` (Promise D8).
///
/// Mirrors `DeleteAllWorker` in `ios/RingDiary/RingDiary/DeleteAllRun.swift` without Apple Health,
/// widgets, or notifications (left out of Android 0.7.5).
@MainActor
final class AndroidDeleteAllWorker: DeleteAllWork {
    let storageDir: URL
    let dbPath: String
    var extraTempDirs: [URL]
    var callbacks: DeleteAllPlatformCallbacks
    var lastConfirmUnavailable: Bool = false

    init(
        storageDir: URL,
        dbPath: String,
        extraTempDirs: [URL],
        callbacks: DeleteAllPlatformCallbacks
    ) {
        self.storageDir = storageDir
        self.dbPath = dbPath
        self.extraTempDirs = extraTempDirs
        self.callbacks = callbacks
    }

    var isBusy: Bool {
        if AndroidBackupRuntime.isBusy { return true }
        if let ctrl = AndroidSyncRuntime.activeControllerFor(storageDir: storageDir.path),
           ctrl.busyForDataOperations {
            return true
        }
        return false
    }

    func confirmed() async -> Bool {
        lastConfirmUnavailable = false
        let confirmFn = callbacks.confirmDeviceLockOutcome
        let outcome = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: confirmFn())
            }
        }
        lastConfirmUnavailable = (outcome == .unavailable)
        return outcome == .confirmed
    }

    func turnOffHealth() -> Bool { true }

    func removeFromHealth() async -> DeleteAllState.HealthLeft? { nil }

    func closeData() async {
        AndroidDataGateBarrier.shutAndDrain()
        await AndroidSyncRuntime.closeForDeletion(storageDir: storageDir.path)
    }

    func erase(confirmed: Date) async -> [DeleteAllData.Left] {
        AndroidDataGateBarrier.shutAndDrain()
        let dir = storageDir
        let db = dbPath
        let extras = extraTempDirs
        let erasePlatform = callbacks.erasePlatformData
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let left = AndroidDeleteAllRuntime.performDiskAndPlatformErase(
                    storageDir: dir,
                    dbPath: db,
                    extraTempDirs: extras,
                    erasePlatformData: erasePlatform
                )
                cont.resume(returning: left)
            }
        }
    }

    func resume() {
        AndroidDataGateBarrier.openForRecovery()
    }
}

/// Process-level runtime managing shared `RingDiaryCore.DeleteAllFlow` on Android (Promise D8).
///
/// Keeps one `DeleteAllFlow` per `storageDir` for the life of the process so `DeleteAllFlow.opened`
/// faithfully distinguishes a run that started cleanly (`opened = true` -> `.closeRaavu`, leaving
/// `delete-all-confirmed` on disk until restart) from a restarted run that saw the mark at launch
/// (`opened = false` -> finishes deleting and clears `delete-all-confirmed`).
public enum AndroidDeleteAllRuntime {
    private static let lock = NSLock()
    private static var blockingActive = false

    #if DEBUG
    /// Debug/test-only hook called right after each erase milestone (`"mark_set"`,
    /// `"ring_data_deleted"`, `"settings_deleted"`, `"platform_deleted"`) so multi-process
    /// restart tests can kill the process at every exact step. Excluded from Release builds.
    public static var debugOnEraseStep: (@Sendable (String) -> Void)? {
        get { lock.withLock { _debugOnEraseStep } }
        set { lock.withLock { _debugOnEraseStep = newValue } }
    }
    private static var _debugOnEraseStep: (@Sendable (String) -> Void)?
    #endif

    @MainActor
    private final class Session {
        let storageKey: String
        let worker: AndroidDeleteAllWorker
        let flow: DeleteAllFlow

        init(storageDir: URL, dbPath: String, extraTempDirs: [URL], callbacks: DeleteAllPlatformCallbacks) {
            self.storageKey = storageDir.standardizedFileURL.path
            self.worker = AndroidDeleteAllWorker(
                storageDir: storageDir,
                dbPath: dbPath,
                extraTempDirs: extraTempDirs,
                callbacks: callbacks
            )
            self.flow = DeleteAllFlow(folder: storageDir, work: self.worker)
            let state = self.flow.state
            AndroidDeleteAllRuntime.setBlockingActive(state.blocksWork)
            if state.blocksWork {
                AndroidDataGateBarrier.shutAndDrain()
            }
            self.flow.changed = { [weak self] in
                guard let self else { return }
                let nextState = self.flow.state
                AndroidDeleteAllRuntime.setBlockingActive(nextState.blocksWork)
                if nextState.blocksWork {
                    AndroidDataGateBarrier.shutAndDrain()
                }
                let payload = AndroidDeleteAllRuntime.payload(
                    for: nextState,
                    message: self.flow.message,
                    promptUnavailable: self.worker.lastConfirmUnavailable
                )
                let encoded = EngineBridge.encodeEnvelope(EngineEnvelope.success(payload))
                self.worker.callbacks.onStateChanged?(encoded)
            }
        }
    }

    @MainActor
    private static var activeSession: Session?

    public static var blocksWork: Bool {
        lock.withLock { blockingActive }
    }

    private static func setBlockingActive(_ value: Bool) {
        lock.withLock { blockingActive = value }
    }

    /// Resets in-memory session state for isolated unit tests (never used in production).
    @MainActor
    public static func resetForTests() {
        activeSession = nil
        setBlockingActive(false)
        AndroidDataGateBarrier.openForRecovery()
        #if DEBUG
        debugOnEraseStep = nil
        #endif
    }

    #if DEBUG
    /// Synchronous debug-only wrapper around `resetForTests()` for instrumentation tests that
    /// exercise a full Delete All into `close_raavu` within the same OS process before another test.
    public static func resetForTestsSync() {
        #if os(Android)
        if gettid() == getpid() {
            ensureAndroidMainQueueAttached()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { resetForTests() }
            }
            let fd = raavu_dispatch_get_main_queue_handle()
            if fd >= 0 {
                raavuDrainDispatchMainEventFd(fd)
            }
            raavu_dispatch_main_queue_callback(nil)
            return
        }
        #else
        if Thread.isMainThread {
            MainActor.assumeIsolated { resetForTests() }
            return
        }
        #endif
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await MainActor.run { resetForTests() }
            sem.signal()
        }
        sem.wait()
    }
    #endif

    /// Ensures the process-wide `DeleteAllFlow` is initialized for `storageDir` and returns its
    /// current `DeleteAllStatusPayload`. Safe to call before opening any database, sync, or settings.
    @MainActor
    public static func statusAsync(
        storageDir: String,
        dbPath: String = "",
        extraTempDirs: [URL] = []
    ) -> EngineEnvelope<DeleteAllStatusPayload> {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        let trimmed = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage directory is empty.")
        }
        let url = URL(fileURLWithPath: trimmed, isDirectory: true)
        let resolvedDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? url.appendingPathComponent("ring.db", isDirectory: false).path
            : dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = getOrCreateSession(
            storageDir: url,
            dbPath: resolvedDB,
            extraTempDirs: extraTempDirs,
            callbacks: nil
        )
        return .success(payload(
            for: session.flow.state,
            message: session.flow.message,
            promptUnavailable: session.worker.lastConfirmUnavailable
        ))
    }

    /// Executes `"start"` or `"retry"` on the shared `DeleteAllFlow`.
    @MainActor
    public static func performActionAsync(
        storageDir: String,
        dbPath: String,
        action: String,
        extraTempDirs: [URL] = [],
        callbacks: DeleteAllPlatformCallbacks
    ) async -> EngineEnvelope<DeleteAllStatusPayload> {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        let trimmed = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage directory is empty.")
        }
        let url = URL(fileURLWithPath: trimmed, isDirectory: true)
        let resolvedDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? url.appendingPathComponent("ring.db", isDirectory: false).path
            : dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = getOrCreateSession(
            storageDir: url,
            dbPath: resolvedDB,
            extraTempDirs: extraTempDirs,
            callbacks: callbacks
        )
        switch action {
        case "start":
            await session.flow.start(removeFromHealth: false)
        case "retry":
            await session.flow.retry()
        default:
            return .failure(code: "invalid_action", message: "Unknown delete-all action.")
        }
        return .success(payload(
            for: session.flow.state,
            message: session.flow.message,
            promptUnavailable: session.worker.lastConfirmUnavailable
        ))
    }

    @MainActor
    private static func getOrCreateSession(
        storageDir: URL,
        dbPath: String,
        extraTempDirs: [URL],
        callbacks: DeleteAllPlatformCallbacks?
    ) -> Session {
        let key = storageDir.standardizedFileURL.path
        if let existing = activeSession, existing.storageKey == key {
            // Point 11a: Merge any newly provided cache/temp directories into an existing session
            // created at startup before the action call supplied them.
            for dir in extraTempDirs {
                let std = dir.standardizedFileURL.path
                if !existing.worker.extraTempDirs.contains(where: { $0.standardizedFileURL.path == std }) {
                    existing.worker.extraTempDirs.append(dir)
                }
            }
            if let callbacks {
                existing.worker.callbacks = callbacks
            }
            return existing
        }
        let created = Session(
            storageDir: storageDir,
            dbPath: dbPath,
            extraTempDirs: extraTempDirs,
            callbacks: callbacks ?? DeleteAllPlatformCallbacks()
        )
        activeSession = created
        return created
    }

    /// Synchronous JNI bridge helper for `nativeDeleteAllStatus`.
    /// - On Android main thread (`gettid() == getpid()`): attaches `libdispatch`'s main-queue
    ///   eventfd to Android's main `ALooper` (once per process), enqueues onto `DispatchQueue.main`,
    ///   and pumps `_dispatch_main_queue_callback_4CF` synchronously on the main thread so
    ///   `MainActor` isolation holds without blocking Android's UI loop.
    /// - On Darwin/Linux main thread: uses `MainActor.assumeIsolated` so synchronous callers never
    ///   deadlock blocking the main thread on `MainActor.run`.
    /// - Off the main thread: hops cleanly to `MainActor` (drained by the attached main `ALooper`).
    public static func statusJSON(
        storageDir: String,
        dbPath: String = "",
        extraTempDirs: [URL] = []
    ) -> String {
        #if os(Android)
        if gettid() == getpid() {
            ensureAndroidMainQueueAttached()
            final class MainBox: @unchecked Sendable {
                var json: String?
            }
            let box = MainBox()
            DispatchQueue.main.async {
                let env = MainActor.assumeIsolated {
                    statusAsync(storageDir: storageDir, dbPath: dbPath, extraTempDirs: extraTempDirs)
                }
                box.json = EngineBridge.encodeEnvelope(env)
            }
            let fd = raavu_dispatch_get_main_queue_handle()
            if fd >= 0 {
                raavuDrainDispatchMainEventFd(fd)
            }
            raavu_dispatch_main_queue_callback(nil)
            if let json = box.json {
                return json
            }
        }
        #else
        if Thread.isMainThread {
            let env = MainActor.assumeIsolated {
                statusAsync(storageDir: storageDir, dbPath: dbPath, extraTempDirs: extraTempDirs)
            }
            return EngineBridge.encodeEnvelope(env)
        }
        #endif
        final class Box: @unchecked Sendable { var json = "" }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let env = await MainActor.run {
                statusAsync(storageDir: storageDir, dbPath: dbPath, extraTempDirs: extraTempDirs)
            }
            box.json = EngineBridge.encodeEnvelope(env)
            sem.signal()
        }
        sem.wait()
        return box.json
    }

    /// Synchronous JNI bridge helper for `nativeDeleteAllAction` (must be called off the main thread).
    public static func performActionJSON(
        storageDir: String,
        dbPath: String,
        action: String,
        extraTempDirs: [URL] = [],
        callbacks: DeleteAllPlatformCallbacks
    ) -> String {
        final class Box: @unchecked Sendable { var json = "" }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let env = await performActionAsync(
                storageDir: storageDir,
                dbPath: dbPath,
                action: action,
                extraTempDirs: extraTempDirs,
                callbacks: callbacks
            )
            box.json = EngineBridge.encodeEnvelope(env)
            sem.signal()
        }
        sem.wait()
        return box.json
    }

    // MARK: - Erase implementation

    /// Removes every Raavu file in `storageDir` / beside `dbPath` EXCEPT `delete-all-confirmed`,
    /// cleans temporary copies, calls `erasePlatformData` (Keystore aliases + SAF grants), fsyncs
    /// directories, and verifies absence via `FilePresence.of`.
    static func performDiskAndPlatformErase(
        storageDir: URL,
        dbPath: String,
        extraTempDirs: [URL],
        erasePlatformData: @Sendable () -> Bool
    ) -> [DeleteAllData.Left] {
        #if DEBUG
        debugOnEraseStep?("mark_set")
        #endif

        var left: [DeleteAllData.Left] = []

        // 1. Ring database files + corrected sleep times + score revisions.
        let dbURL = URL(fileURLWithPath: dbPath)
        let dbDir = dbURL.deletingLastPathComponent()
        let dbName = dbURL.lastPathComponent
        let ringTargets = [
            dbName,
            SleepTimes.fileName,
            ".\(SleepTimes.fileName)",
            ScoreRevisionFile.name,
            ".\(ScoreRevisionFile.name)",
        ]
        if !removeMatchingEntries(in: dbDir, prefixes: ringTargets, excluding: [DeleteAllMark.eraseName]) {
            left.append(.ringData)
        }
        if dbDir.standardizedFileURL.path != storageDir.standardizedFileURL.path {
            if !removeMatchingEntries(in: storageDir, prefixes: ringTargets, excluding: [DeleteAllMark.eraseName]) {
                if !left.contains(.ringData) { left.append(.ringData) }
            }
        }
        fsyncDirectory(dbDir)

        #if DEBUG
        debugOnEraseStep?("ring_data_deleted")
        #endif

        // 2. Temporary copies (backup/restore/gzip temp directories).
        var tempDirs: [URL] = [FileManager.default.temporaryDirectory]
        for extra in extraTempDirs {
            let std = extra.standardizedFileURL.path
            if !tempDirs.contains(where: { $0.standardizedFileURL.path == std }) {
                tempDirs.append(extra)
            }
        }
        for dir in tempDirs {
            if !DeleteAllData.emptyTemporary(dir, isOurs: AndroidBackupTempCopies.isOurs) {
                if !left.contains(.temporaryCopies) { left.append(.temporaryCopies) }
            }
        }

        // 3. Settings, sync state, privacy marker, backups metadata, and wrapped backup key file.
        //    NEVER remove `delete-all-confirmed`: shared `DeleteAllFlow` owns clearing it after
        //    everything is gone on a fresh process launch!
        let settingsPrefixes = [
            AndroidStateStore.defaultFileName,
            ".\(AndroidStateStore.defaultFileName)",
            AndroidSettingsStore.fileName,
            ".\(AndroidSettingsStore.fileName)",
            AndroidSettingsStore.privacyMarkerFileName,
            ".\(AndroidSettingsStore.privacyMarkerFileName)",
            AndroidBackupStore.fileName,
            ".\(AndroidBackupStore.fileName)",
            "raavu-backup-key.json",
            ".raavu-backup-key.json",
        ]
        if !removeMatchingEntries(in: storageDir, prefixes: settingsPrefixes, excluding: [DeleteAllMark.eraseName]) {
            left.append(.settings)
        }
        fsyncDirectory(storageDir)

        #if DEBUG
        debugOnEraseStep?("settings_deleted")
        #endif

        // 4. Android Keystore keys (`raavu.ring.phone-binding.v1`, `raavu.backup.wrap.v1`),
        //    persisted SAF permissions, and in-memory Kotlin persistence caches.
        if !erasePlatformData() {
            if !left.contains(.settings) { left.append(.settings) }
        }
        fsyncDirectory(storageDir)

        #if DEBUG
        debugOnEraseStep?("platform_deleted")
        #endif

        return left
    }

    private static func removeMatchingEntries(
        in directory: URL,
        prefixes: [String],
        excluding: Set<String>
    ) -> Bool {
        if FilePresence.of(directory.path) == .absent { return true }
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else {
            return false
        }
        func matches(_ name: String) -> Bool {
            if excluding.contains(name) { return false }
            return prefixes.contains { prefix in
                name == prefix || name.hasPrefix(prefix + "-") || name.hasPrefix(prefix + ".")
            }
        }
        for name in names where matches(name) {
            let entry = directory.appendingPathComponent(name)
            try? fm.removeItem(at: entry)
        }
        guard let after = try? fm.contentsOfDirectory(atPath: directory.path) else {
            return false
        }
        for name in after where matches(name) {
            if FilePresence.of(directory.appendingPathComponent(name).path) != .absent {
                return false
            }
        }
        return true
    }

    private static func fsyncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY)
        if fd >= 0 {
            _ = fsync(fd)
            close(fd)
        }
    }

    // MARK: - Payload mapping

    static func payload(
        for state: DeleteAllState,
        message: String?,
        promptUnavailable: Bool = false
    ) -> DeleteAllStatusPayload {
        let androidMessage = normalizeAndroidMessage(message, promptUnavailable: promptUnavailable)
        switch state {
        case .none:
            return DeleteAllStatusPayload(
                state: "none",
                blocksWork: false,
                hidesApp: false,
                title: "",
                body: "",
                message: androidMessage,
                tryAgainLabel: AndroidWording.deleteAllTryAgain,
                closeLabel: AndroidWording.deleteAllCloseButton,
                leftParts: []
            )
        case .unknown:
            return DeleteAllStatusPayload(
                state: "unknown",
                blocksWork: true,
                hidesApp: true,
                title: AndroidWording.deleteAllUnknownTitle,
                body: AndroidWording.deleteAllUnknownBody,
                message: androidMessage,
                tryAgainLabel: AndroidWording.deleteAllTryAgain,
                closeLabel: AndroidWording.deleteAllCloseButton,
                leftParts: []
            )
        case .working:
            return DeleteAllStatusPayload(
                state: "working",
                blocksWork: true,
                hidesApp: false,
                title: AndroidWording.deleteAllWorking,
                body: "",
                message: androidMessage,
                tryAgainLabel: AndroidWording.deleteAllTryAgain,
                closeLabel: AndroidWording.deleteAllCloseButton,
                leftParts: []
            )
        case .finishing:
            return DeleteAllStatusPayload(
                state: "finishing",
                blocksWork: true,
                hidesApp: true,
                title: AndroidWording.deleteAllFinishingTitle,
                body: AndroidWording.deleteAllFinishingBody,
                message: androidMessage,
                tryAgainLabel: AndroidWording.deleteAllTryAgain,
                closeLabel: AndroidWording.deleteAllCloseButton,
                leftParts: []
            )
        case .erasing, .removingFromHealth, .healthLeft:
            return DeleteAllStatusPayload(
                state: "erasing",
                blocksWork: true,
                hidesApp: true,
                title: AndroidWording.deleteAllWorking,
                body: "",
                message: androidMessage,
                tryAgainLabel: AndroidWording.deleteAllTryAgain,
                closeLabel: AndroidWording.deleteAllCloseButton,
                leftParts: []
            )
        case .closeRaavu:
            return DeleteAllStatusPayload(
                state: "close_raavu",
                blocksWork: true,
                hidesApp: true,
                title: AndroidWording.deleteAllDoneTitle,
                body: AndroidWording.deleteAllDoneBody,
                message: nil,
                tryAgainLabel: AndroidWording.deleteAllTryAgain,
                closeLabel: AndroidWording.deleteAllCloseButton,
                leftParts: []
            )
        case .failed(let left):
            return DeleteAllStatusPayload(
                state: "failed",
                blocksWork: true,
                hidesApp: true,
                title: AndroidWording.deleteAllFailedTitle,
                body: AndroidWording.deleteAllFailedBody(left),
                message: androidMessage,
                tryAgainLabel: AndroidWording.deleteAllTryAgain,
                closeLabel: AndroidWording.deleteAllCloseButton,
                leftParts: left.map(\.rawValue)
            )
        }
    }

    private static func normalizeAndroidMessage(_ message: String?, promptUnavailable: Bool = false) -> String? {
        guard let message else { return nil }
        if promptUnavailable && message == DeleteAllWording.notConfirmed {
            return AndroidWording.deleteAllPromptUnavailable
        }
        if message == DeleteAllWording.couldNotStart {
            return AndroidWording.deleteAllCouldNotStart
        }
        return message.replacingOccurrences(of: "iPhone", with: "phone")
    }
}
