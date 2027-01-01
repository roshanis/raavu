package local.example.raavu.backup

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.BackupInspectionResult
import local.example.raavu.engine.DeleteAllStatusInfo
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.RestoreResult
import local.example.raavu.engine.SettingsBackupsSection
import local.example.raavu.engine.SettingsJsonParser
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.ui.FoldPersistence
import local.example.raavu.ui.SettingsPersistence
import local.example.raavu.ui.SleepTimesPersistence
import java.io.File
import java.lang.ref.WeakReference
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Process-scoped coordinator for Delete all my data (Promise D8).
 *
 * Checked synchronously at the very start of `MainActivity.onCreate` BEFORE any database,
 * sync controller, or settings load runs. While `status.hidesApp` is true, the UI renders
 * only `DeleteAllBlockingScreen` and no data can be opened or written.
 */
object DeleteAllHost {
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-delete-all").apply { isDaemon = true }
    }
    private val listeners = CopyOnWriteArraySet<(DeleteAllStatusInfo) -> Unit>()

    @Volatile
    var latestStatus: DeleteAllStatusInfo? = null
        private set

    @Volatile
    private var actionInFlight: Boolean = false

    @Volatile
    private var mainLooperAttached: Boolean = false

    /**
     * Ensures Swift's `libdispatch` main queue (`MainActor`) is bridged onto Android's main
     * `ALooper` once per process before any background thread awaits `@MainActor DeleteAllFlow`.
     */
    private fun ensureMainLooperAttached(storageDir: File, dbPath: String, cacheDirPath: String) {
        if (mainLooperAttached) return
        val mainLooper = Looper.getMainLooper() ?: return
        if (Looper.myLooper() == mainLooper) {
            // Current call is already on Android's main thread; nativeDeleteAllStatus attaches ALooper.
            return
        }
        val latch = CountDownLatch(1)
        Handler(mainLooper).post {
            try {
                RaavuSyncHost.engineClient.deleteAllStatus(storageDir.absolutePath, dbPath, cacheDirPath)
                mainLooperAttached = true
            } finally {
                latch.countDown()
            }
        }
        try {
            latch.await(5, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    fun addListener(listener: (DeleteAllStatusInfo) -> Unit) {
        listeners.add(listener)
    }

    fun removeListener(listener: (DeleteAllStatusInfo) -> Unit) {
        listeners.remove(listener)
    }

    internal fun clearCachedStatusForTest() {
        latestStatus = null
    }

    internal fun publish(status: DeleteAllStatusInfo) {
        latestStatus = status
        if (!status.blocksWork) {
            BackupAndRestoreHost.clearEraseBlock()
        }
        for (l in listeners) {
            l(status)
        }
    }

    /**
     * Synchronously inspects the shared Swift `DeleteAllFlow` / `DeleteAllMark` on startup before
     * any database, sync controller, or settings screen opens.
     */
    fun checkStatusSync(
        context: Context,
        storageDir: File = context.applicationContext.filesDir,
        dbPath: String = File(storageDir, "ring.db").absolutePath
    ): DeleteAllStatusInfo {
        val ctx = context.applicationContext
        val cacheDirPath = ctx.cacheDir.absolutePath
        NativeEngine.configureTempDirectory(ctx.cacheDir, overwrite = true)
        val onMain = Looper.myLooper() == Looper.getMainLooper()
        if (!onMain) {
            ensureMainLooperAttached(storageDir, dbPath, cacheDirPath)
        }
        return when (val res = RaavuSyncHost.engineClient.deleteAllStatus(storageDir.absolutePath, dbPath, cacheDirPath)) {
            is EngineResult.Success -> {
                if (onMain) mainLooperAttached = true
                publish(res.data)
                res.data
            }
            is EngineResult.Failure -> {
                // Fail closed if native status cannot be checked (never open data silently).
                val unknown = DeleteAllStatusInfo(
                    state = "unknown",
                    blocksWork = true,
                    hidesApp = true,
                    title = "Raavu can't open yet",
                    body = "Android couldn't say whether a deletion is still unfinished, so Raavu opens nothing and deletes nothing. Try again. If it keeps failing, restart your phone.",
                    message = res.error.message,
                    tryAgainLabel = "Try again",
                    leftParts = emptyList()
                )
                publish(unknown)
                unknown
            }
        }
    }

    /**
     * Runs `"start"` or `"retry"` on the shared Swift `DeleteAllFlow` off the main thread.
     */
    fun performAction(
        context: Context,
        activityProvider: () -> Activity?,
        storageDir: File,
        dbPath: String,
        action: String,
        unlockTitle: String,
        unlockSubtitle: String,
        onComplete: ((DeleteAllStatusInfo) -> Unit)? = null
    ) {
        synchronized(this) {
            if (actionInFlight) return
            actionInFlight = true
        }
        val appCtx = context.applicationContext
        executor.execute {
            try {
                NativeEngine.configureTempDirectory(appCtx.cacheDir, overwrite = true)
                ensureMainLooperAttached(storageDir, dbPath, appCtx.cacheDir.absolutePath)
                val callbacks = object : DeleteAllCallbacks {
                    override fun confirmDeviceLock(): Int =
                        DeviceLockPrompt.confirmBlocking(
                            activityProvider = activityProvider,
                            context = appCtx,
                            title = unlockTitle,
                            subtitle = unlockSubtitle
                        ).wireCode

                    override fun erasePlatformData(): Boolean {
                        return eraseAndroidPlatformData(appCtx, storageDir)
                    }

                    override fun onStateChanged(statusJson: String) {
                        val parsed = SettingsJsonParser.parseDeleteAllStatus(statusJson)
                        if (parsed is EngineResult.Success) {
                            publish(parsed.data)
                        }
                    }
                }
                val res = RaavuSyncHost.engineClient.deleteAllAction(
                    storageDir = storageDir.absolutePath,
                    dbPath = dbPath,
                    cacheDir = appCtx.cacheDir.absolutePath,
                    action = action,
                    callbacks = callbacks
                )
                val finalStatus = when (res) {
                    is EngineResult.Success -> res.data
                    is EngineResult.Failure -> latestStatus ?: DeleteAllStatusInfo(
                        state = "failed",
                        blocksWork = true,
                        hidesApp = true,
                        title = "Not everything is deleted yet",
                        body = res.error.message,
                        message = res.error.message,
                        tryAgainLabel = "Try again",
                        leftParts = listOf("settings")
                    )
                }
                publish(finalStatus)
                onComplete?.invoke(finalStatus)
            } finally {
                synchronized(this) {
                    actionInFlight = false
                }
            }
        }
    }

    /**
     * Deletes both app-only Android Keystore aliases (`raavu.ring.phone-binding.v1` and
     * `raavu.backup.wrap.v1`), deletes `raavu-backup-key.json`, releases persisted SAF folder
     * permissions (without touching any backup files in those folders!), and clears in-memory
     * Kotlin persistence state.
     */
    fun eraseAndroidPlatformData(context: Context, storageDir: File): Boolean =
        eraseAndroidPlatformDataInternal(
            storageDir = storageDir,
            deleteRingKey = { AndroidKeyStoreIdentity().deleteForErase() },
            deleteBackupKey = { dir -> BackupAndRestoreHost.keyStoreFactory().deleteForErase(dir) },
            releaseSafGrants = { RestoreFileStaging.releaseAllPersistedTreePermissions(context) },
            backupDrainTimeoutMs = 10_000L
        )

    internal fun eraseAndroidPlatformDataInternal(
        storageDir: File,
        deleteRingKey: () -> Boolean,
        deleteBackupKey: (File) -> Boolean,
        releaseSafGrants: () -> Boolean,
        backupDrainTimeoutMs: Long = 10_000L
    ): Boolean {
        // Pre-Round-2 Point 4: Wait for the backup/restore worker thread (including any in-flight
        // PBKDF2 password key derivation / save) BEFORE deleting raavu-backup-key.json and the
        // Keystore wrap key. If the worker does not become idle in time, report incomplete erase
        // ("Not everything is deleted yet") instead of returning success.
        val backupIdle = BackupAndRestoreHost.clearAllForErase(timeoutMs = backupDrainTimeoutMs)
        // Wait for any already-queued fold/settings/sleep-times writes to drain first, then clear.
        FoldPersistence.awaitPending()
        SettingsPersistence.awaitPending()
        SleepTimesPersistence.awaitPending()
        SettingsPersistence.clearAllFailures()
        SleepTimesPersistence.clearAllForErase()
        RaavuSyncHost.clearCachedStatusForErase()

        val ringKeyGone = deleteRingKey()
        val backupKeyGone = if (backupIdle) deleteBackupKey(storageDir) else false
        val safGrantsGone = releaseSafGrants()
        return backupIdle && ringKeyGone && backupKeyGone && safGrantsGone
    }
}

/**
 * Which backup/restore password dialog (if any) is currently open across configuration changes.
 * Typed password text is NEVER stored here — Compose dialogs keep text only in transient
 * `remember` state so a rotated dialog always reopens empty with `FLAG_SECURE` armed.
 */
enum class BackupPasswordPromptKind {
    NONE,
    CREATE,
    REENTER,
    RESTORE
}

/**
 * Immutable UI state owned by [BackupAndRestoreHost] for the lifetime of the Android process so
 * rotating the phone never loses a running backup/restore, its result or error, its open password
 * dialog, or required Today/Trends/Settings reloads.
 */
data class BackupRestoreUiState(
    val backupBusy: Boolean = false,
    /**
     * True ONLY while a backup copy is actively being written and verified (never while checking a
     * newly picked folder, stopping backups, or starting backup settings again). Controls the
     * `"Saving a backup…"` progress line, while [backupBusy] keeps backup buttons disabled.
     */
    val backupSaving: Boolean = false,
    val backupProblem: String? = null,
    val backupProblemCode: String? = null,
    val backupProblemDayIso: String? = null,
    val backupNote: String? = null,
    val backupLastTextOverride: String? = null,
    val backupLastTextOverrideSeq: Long = 0L,
    val restoreBusy: Boolean = false,
    val restoreResult: RestoreResult? = null,
    val activePasswordPrompt: BackupPasswordPromptKind = BackupPasswordPromptKind.NONE,
    val backupKeyFileCorrupt: Boolean = false,
    val passwordDialogError: String? = null,
    val settingsReloadSeq: Long = 0L,
    val restoreSuccessSeq: Long = 0L
) {
    val hasSensitivePasswordDialogOpen: Boolean
        get() = activePasswordPrompt != BackupPasswordPromptKind.NONE
}

/**
 * Process-scoped host for backup and restore work, modeled after [DeleteAllHost] and
 * `SettingsPersistence`. Owns the background worker thread, staged restore file lifecycle, and
 * observable [BackupRestoreUiState] so Activity recreation (`onDestroy` / `onCreate` on rotation)
 * never drops running work or deletes a staged restore file while restore is reading it.
 */
object BackupAndRestoreHost {
    private val processId: String = java.util.UUID.randomUUID().toString()

    // Final check Point 2: In production the worker thread has NO custom UncaughtExceptionHandler
    // so an unexpected crash surfaces normally instead of being swallowed and leaving backupBusy stuck.
    // Tests may opt in via setCaptureWorkerErrorsForTest(true) and must turn it off in finally.
    @Volatile
    private var captureWorkerErrorsForTest: Boolean = false
    private val lastWorkerError = AtomicReference<Throwable?>(null)
    private val testErrorHandler = Thread.UncaughtExceptionHandler { _, t ->
        lastWorkerError.compareAndSet(null, t)
    }
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-backup-restore").apply {
            isDaemon = true
            if (captureWorkerErrorsForTest) {
                uncaughtExceptionHandler = testErrorHandler
            }
        }
    }
    internal var keyStoreFactory: () -> BackupKeyStoreAccess = { BackupKeyStore() }
    internal var updateSettingsForReset: (String, String) -> EngineResult<local.example.raavu.engine.SettingsSnapshot> =
        { storageDir, patchJson -> RaavuSyncHost.engineClient.updateSettings(storageDir, patchJson) }
    internal var checkBackupFolderCall: (String, String, String, String, String, BackupFolderCallbacks) -> EngineResult<local.example.raavu.engine.BackupFolderCheckResult> =
        { storageDir, dbPath, folderUri, folderName, tzId, bridge ->
            RaavuSyncHost.engineClient.checkBackupFolder(storageDir, dbPath, folderUri, folderName, tzId, bridge)
        }
    internal var stopBackupsCall: (String) -> EngineResult<local.example.raavu.engine.BackupStopResult> =
        { storageDir -> RaavuSyncHost.engineClient.stopBackups(storageDir) }
    internal var runBackupCall: (String, String, String, String, Boolean, String, ByteArray, ByteArray, Int, BackupFolderCallbacks, BackupSealerCallbacks) -> EngineResult<local.example.raavu.engine.BackupRunResult> =
        { storageDir, dbPath, folderUri, tzId, use24h, localeId, keyBytes, saltBytes, rounds, bridge, sealer ->
            RaavuSyncHost.engineClient.runBackup(storageDir, dbPath, folderUri, tzId, use24h, localeId, keyBytes, saltBytes, rounds, bridge, sealer)
        }
    internal var folderBridgeFactory: (Context, String, Boolean) -> BackupFolderCallbacks? =
        { ctx, uriString, allowLocal -> RestoreFileStaging.folderBridgeForUri(ctx, uriString, allowLocal) }
    internal var releaseUnusedTreePermissions: (Context, String?) -> Boolean =
        { ctx, keepUri -> RestoreFileStaging.releaseUnusedPersistedTreePermissions(ctx, keepUri = keepUri) }

    private val stateLock = Any()
    private val listeners = CopyOnWriteArraySet<(BackupRestoreUiState) -> Unit>()
    private val currentActivityRef = AtomicReference<WeakReference<Activity>?>(null)

    @Volatile
    private var state: BackupRestoreUiState = BackupRestoreUiState()

    @Volatile
    private var eraseBlocked: Boolean = false

    private fun isEraseBlocked(): Boolean =
        eraseBlocked || DeleteAllHost.latestStatus?.blocksWork == true

    private var pendingBackupFolderUri: String? = null
    private var pendingRestoreStaged: RestoreFileStaging.StagedFile? = null
    private var pendingRestoreInspection: BackupInspectionResult? = null

    fun currentProcessId(): String = processId

    /**
     * Resolves `(lastHandledBackupSettingsSeq, lastHandledRestoreSuccessSeq)` during `onCreate`.
     * Counters only carry across Activity recreations within the SAME OS process; after process
     * death (different `processId` or missing `savedProcessId`), they reset to the fresh process's
     * current counters so new-process notifications (1, 2, ...) are never ignored (Round 1 Point 5).
     */
    internal fun resolveRestoredSequences(
        savedProcessId: String?,
        savedSettingsSeq: Long?,
        savedRestoreSeq: Long?,
        current: BackupRestoreUiState,
        liveProcessId: String = processId
    ): Pair<Long, Long> {
        if (savedProcessId != null && savedProcessId == liveProcessId) {
            return (savedSettingsSeq ?: current.settingsReloadSeq) to
                (savedRestoreSeq ?: current.restoreSuccessSeq)
        }
        return current.settingsReloadSeq to current.restoreSuccessSeq
    }

    private fun currentWallDayIso(tzId: String): String {
        val nowSec = local.example.raavu.engine.TodayTestOverrides.overrideUnixSecondsOrNull()
            ?: (System.currentTimeMillis() / 1000L)
        val cal = java.util.Calendar.getInstance(java.util.TimeZone.getTimeZone(tzId))
        cal.timeInMillis = nowSec * 1000L
        return String.format(
            java.util.Locale.US,
            "%04d-%02d-%02d",
            cal.get(java.util.Calendar.YEAR),
            cal.get(java.util.Calendar.MONTH) + 1,
            cal.get(java.util.Calendar.DAY_OF_MONTH)
        )
    }

    /**
     * Clears [BackupRestoreUiState.backupLastTextOverride] once a settings reload started at or
     * after [BackupRestoreUiState.backupLastTextOverrideSeq] finishes, so freshly formatted
     * `"Yesterday 09:30"` wins over an earlier `"Today 09:30"` override (Round 1 Point 6a).
     * Also clears a stale `"today_taken"` (`"again tomorrow"`) message once the wall calendar day
     * changes, right where `"Last backup"` refreshes (Round 4 Point C).
     */
    fun clearLastTextOverrideIfSuperseded(loadedAtBackupSeq: Long, currentDayIso: String? = null) {
        val updated = synchronized(stateLock) {
            var next = state
            if (next.backupLastTextOverride != null && loadedAtBackupSeq >= next.backupLastTextOverrideSeq) {
                next = next.copy(backupLastTextOverride = null)
            }
            if (currentDayIso != null &&
                next.backupProblemCode == "today_taken" &&
                next.backupProblemDayIso != null &&
                next.backupProblemDayIso != currentDayIso
            ) {
                next = next.copy(
                    backupProblem = null,
                    backupProblemCode = null,
                    backupProblemDayIso = null
                )
            }
            if (next != state) {
                state = next
                next
            } else {
                null
            }
        }
        if (updated != null) {
            for (l in listeners) l(updated)
        }
    }

    internal fun setBackupProblemForTest(message: String, code: String, dayIso: String) {
        updateState {
            it.copy(
                backupProblem = message,
                backupProblemCode = code,
                backupProblemDayIso = dayIso
            )
        }
    }

    internal fun setLastTextOverrideForTest(text: String, seq: Long) {
        updateState {
            it.copy(
                backupLastTextOverride = text,
                backupLastTextOverrideSeq = seq,
                settingsReloadSeq = maxOf(it.settingsReloadSeq, seq)
            )
        }
    }

    fun currentState(): BackupRestoreUiState = state

    fun addListener(listener: (BackupRestoreUiState) -> Unit) {
        listeners.add(listener)
    }

    fun removeListener(listener: (BackupRestoreUiState) -> Unit) {
        listeners.remove(listener)
    }

    fun attachActivity(activity: Activity) {
        currentActivityRef.set(WeakReference(activity))
    }

    fun detachActivity(activity: Activity) {
        val existing = currentActivityRef.get()
        if (existing?.get() === activity) {
            currentActivityRef.compareAndSet(existing, null)
        }
    }

    private fun currentLiveActivity(): Activity? {
        val act = currentActivityRef.get()?.get() ?: return null
        return if (act.isFinishing || act.isDestroyed) null else act
    }

    private fun updateState(transform: (BackupRestoreUiState) -> BackupRestoreUiState): BackupRestoreUiState {
        val updated = synchronized(stateLock) {
            val next = transform(state)
            state = next
            next
        }
        for (l in listeners) {
            l(updated)
        }
        return updated
    }

    fun clearUiForDeleteAll() {
        var stagedToClean: RestoreFileStaging.StagedFile? = null
        synchronized(stateLock) {
            pendingBackupFolderUri = null
            if (!state.restoreBusy) {
                stagedToClean = pendingRestoreStaged
                pendingRestoreStaged = null
                pendingRestoreInspection = null
            }
        }
        stagedToClean?.cleanup()
        updateState {
            it.copy(
                backupProblem = null,
                backupProblemCode = null,
                backupProblemDayIso = null,
                backupNote = null,
                backupLastTextOverride = null,
                restoreResult = null,
                activePasswordPrompt = BackupPasswordPromptKind.NONE,
                backupKeyFileCorrupt = false,
                passwordDialogError = null
            )
        }
    }

    fun clearAllForErase(timeoutMs: Long = 10_000L): Boolean {
        synchronized(stateLock) {
            eraseBlocked = true
            pendingBackupFolderUri = null
        }
        val idle = awaitIdle(timeoutMs = timeoutMs)
        if (!idle) {
            return false
        }
        val stagedToClean = synchronized(stateLock) {
            val s = pendingRestoreStaged
            pendingRestoreStaged = null
            pendingRestoreInspection = null
            s
        }
        stagedToClean?.cleanup()
        updateState {
            BackupRestoreUiState(
                settingsReloadSeq = it.settingsReloadSeq,
                restoreSuccessSeq = it.restoreSuccessSeq
            )
        }
        return true
    }

    /**
     * Lifts [eraseBlocked] once [DeleteAllHost] publishes a completed status (`blocksWork == false`),
     * so choosing a folder, backing up, and restoring work immediately in the same process that
     * finished an interrupted deletion (never cleared after a failed/timed-out erase or at
     * `close_raavu`).
     */
    internal fun clearEraseBlock() {
        synchronized(stateLock) {
            eraseBlocked = false
        }
    }

    fun resetForTest() {
        awaitIdle(timeoutMs = 5_000L)
        lastWorkerError.set(null)
        val stagedToClean = synchronized(stateLock) {
            eraseBlocked = false
            pendingBackupFolderUri = null
            val s = pendingRestoreStaged
            pendingRestoreStaged = null
            pendingRestoreInspection = null
            s
        }
        stagedToClean?.cleanup()
        synchronized(stateLock) {
            state = BackupRestoreUiState()
        }
    }

    internal fun setCaptureWorkerErrorsForTest(enabled: Boolean) {
        captureWorkerErrorsForTest = enabled
        lastWorkerError.set(null)
        val applied = CountDownLatch(1)
        executor.execute {
            Thread.currentThread().uncaughtExceptionHandler = if (enabled) testErrorHandler else null
            applied.countDown()
        }
        try {
            applied.await(5, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    internal fun clearWorkerErrorForTest() {
        lastWorkerError.set(null)
    }

    internal fun takeWorkerErrorForTest(): Throwable? = lastWorkerError.getAndSet(null)

    internal fun awaitIdleForTest(timeoutMs: Long = 5_000L): Boolean = awaitIdle(timeoutMs)

    private fun awaitIdle(timeoutMs: Long): Boolean {
        val latch = CountDownLatch(1)
        executor.execute { latch.countDown() }
        return try {
            latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
    }

    fun dismissBackupPasswordCreate() {
        synchronized(stateLock) {
            if (state.backupBusy) return
            pendingBackupFolderUri = null
        }
        updateState {
            if (it.activePasswordPrompt == BackupPasswordPromptKind.CREATE) {
                it.copy(
                    activePasswordPrompt = BackupPasswordPromptKind.NONE,
                    backupKeyFileCorrupt = false,
                    passwordDialogError = null
                )
            } else {
                it
            }
        }
    }

    fun dismissBackupPasswordReenter() {
        synchronized(stateLock) {
            if (state.backupBusy) return
            pendingBackupFolderUri = null
        }
        updateState {
            if (it.activePasswordPrompt == BackupPasswordPromptKind.REENTER) {
                it.copy(
                    activePasswordPrompt = BackupPasswordPromptKind.NONE,
                    backupKeyFileCorrupt = false,
                    passwordDialogError = null
                )
            } else {
                it
            }
        }
    }

    fun switchReenterToCreatePassword() {
        updateState {
            if (it.backupBusy) it
            else it.copy(
                activePasswordPrompt = BackupPasswordPromptKind.CREATE,
                backupKeyFileCorrupt = false,
                passwordDialogError = null
            )
        }
    }

    fun dismissRestorePasswordDialog() {
        val stagedToClean = synchronized(stateLock) {
            if (state.restoreBusy) return
            val s = pendingRestoreStaged
            pendingRestoreStaged = null
            pendingRestoreInspection = null
            s
        }
        stagedToClean?.cleanup()
        updateState {
            if (it.activePasswordPrompt == BackupPasswordPromptKind.RESTORE) {
                it.copy(activePasswordPrompt = BackupPasswordPromptKind.NONE, passwordDialogError = null)
            } else {
                it
            }
        }
    }

    fun handlePickedBackupFolder(
        context: Context,
        storageDir: File,
        dbPath: String,
        uri: Uri,
        previousFolderUri: String? = null,
        tzId: String,
        use24h: Boolean,
        localeId: String,
        allowLocal: Boolean
    ) {
        val appCtx = context.applicationContext
        val uriString = uri.toString()
        handlePickedBackupFolderUri(
            appCtx = appCtx,
            storageDir = storageDir,
            dbPath = dbPath,
            uriString = uriString,
            onStarted = {
                if (uri.scheme == "content") {
                    try {
                        appCtx.contentResolver.takePersistableUriPermission(
                            uri,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        )
                    } catch (_: SecurityException) {
                    }
                }
            },
            folderNameProvider = { RestoreFileStaging.folderDisplayName(appCtx, uri) },
            releaseIfRejected = {
                if (uri.scheme == "content" && uriString != previousFolderUri) {
                    RestoreFileStaging.releasePersistedTreePermission(appCtx, uri)
                }
            },
            tzId = tzId,
            use24h = use24h,
            localeId = localeId,
            allowLocal = allowLocal
        )
    }

    internal const val BACKUP_FOLDER_PHONE_ONLY_MESSAGE =
        "Raavu can't save backups there. Choose a folder in this phone's own storage, such as a new one inside Documents."

    private fun rejectNonLocalBackupFolder(): BackupRestoreUiState = updateState {
        it.copy(
            backupBusy = false,
            backupSaving = false,
            backupProblem = BACKUP_FOLDER_PHONE_ONLY_MESSAGE,
            backupProblemCode = "not_local_folder",
            backupProblemDayIso = null,
            backupNote = null,
            activePasswordPrompt = BackupPasswordPromptKind.NONE,
            backupKeyFileCorrupt = false,
            passwordDialogError = null
        )
    }

    private fun rejectNonLocalIfIdle(): Boolean {
        val next = synchronized(stateLock) {
            if (isEraseBlocked() || state.backupBusy || state.restoreBusy) {
                null
            } else {
                state = state.copy(
                    backupBusy = false,
                    backupSaving = false,
                    backupProblem = BACKUP_FOLDER_PHONE_ONLY_MESSAGE,
                    backupProblemCode = "not_local_folder",
                    backupProblemDayIso = null,
                    backupNote = null,
                    activePasswordPrompt = BackupPasswordPromptKind.NONE,
                    backupKeyFileCorrupt = false,
                    passwordDialogError = null
                )
                state
            }
        } ?: return false
        for (l in listeners) l(next)
        return true
    }

    internal fun handlePickedBackupFolderUri(
        appCtx: Context,
        storageDir: File,
        dbPath: String,
        uriString: String,
        onStarted: () -> Unit = {},
        folderNameProvider: () -> String,
        releaseIfRejected: () -> Unit,
        tzId: String,
        use24h: Boolean,
        localeId: String,
        allowLocal: Boolean
    ) {
        if (isEraseBlocked()) return
        // Part A1: Refuse any non-local provider BEFORE taking a persistable grant, querying its
        // display name, creating a bridge, or reading/writing anything. Earlier chosen folder stays.
        if (!RestoreFileStaging.isAllowedBackupFolderUri(uriString, allowLocal)) {
            rejectNonLocalIfIdle()
            return
        }
        val started = synchronized(stateLock) {
            if (isEraseBlocked() || state.backupBusy || state.restoreBusy) false
            else {
                state = state.copy(
                    backupBusy = true,
                    backupSaving = false,
                    backupProblem = null,
                    backupProblemCode = null,
                    backupProblemDayIso = null,
                    backupNote = null
                )
                true
            }
        }
        if (!started) return
        val snapshotAfterStart = state
        for (l in listeners) l(snapshotAfterStart)
        onStarted()

        executor.execute {
            val folderName = folderNameProvider()
            val bridge = folderBridgeFactory(appCtx, uriString, allowLocal)
            if (bridge == null) {
                releaseIfRejected()
                updateState {
                    it.copy(
                        backupBusy = false,
                        backupProblem = "Raavu can't reach that folder. Choose the folder again, or make a new one."
                    )
                }
                return@execute
            }
            val check = checkBackupFolderCall(
                storageDir.absolutePath,
                dbPath,
                uriString,
                folderName,
                tzId,
                bridge
            )
            when (check) {
                is EngineResult.Failure -> {
                    releaseIfRejected()
                    updateState { it.copy(backupBusy = false, backupProblem = check.error.message) }
                }
                is EngineResult.Success -> {
                    val payload = check.data
                    if (!payload.accepted) {
                        releaseIfRejected()
                        val dayIso = currentWallDayIso(tzId)
                        updateState {
                            it.copy(
                                backupBusy = false,
                                backupProblem = payload.problemMessage,
                                backupProblemCode = payload.problemCode,
                                backupProblemDayIso = if (payload.problemCode != null) dayIso else null
                            )
                        }
                        return@execute
                    }
                    // Point 11d & Extra-round Point 3: Release persisted grants via the injectable callback.
                    releaseUnusedTreePermissions(appCtx, uriString)
                    updateState {
                        it.copy(
                            backupLastTextOverride = null,
                            settingsReloadSeq = it.settingsReloadSeq + 1L
                        )
                    }
                    if (!payload.readyForBackup) {
                        val dayIso = currentWallDayIso(tzId)
                        updateState {
                            it.copy(
                                backupBusy = false,
                                backupProblem = payload.problemMessage,
                                backupProblemCode = payload.problemCode,
                                backupProblemDayIso = if (payload.problemCode != null) dayIso else null
                            )
                        }
                        return@execute
                    }
                    if (!payload.hasRingData) {
                        updateState {
                            it.copy(
                                backupBusy = false,
                                backupProblem = "There's nothing to back up yet. Back up now works after this phone's first ring sync."
                            )
                        }
                        return@execute
                    }
                    continueBackupFlowOnWorker(
                        appCtx = appCtx,
                        storageDir = storageDir,
                        dbPath = dbPath,
                        folderUriString = uriString,
                        tzId = tzId,
                        use24h = use24h,
                        localeId = localeId,
                        allowLocal = allowLocal
                    )
                }
            }
        }
    }

    fun startBackupFlow(
        context: Context,
        storageDir: File,
        dbPath: String,
        folderUriString: String,
        tzId: String,
        use24h: Boolean,
        localeId: String,
        allowLocal: Boolean
    ) {
        if (isEraseBlocked()) return
        // Part A1: Re-check that the chosen folder is on this phone BEFORE keystore/password or any
        // folder read/write.
        if (!RestoreFileStaging.isAllowedBackupFolderUri(folderUriString, allowLocal)) {
            rejectNonLocalIfIdle()
            return
        }
        val started = synchronized(stateLock) {
            if (isEraseBlocked() || state.backupBusy || state.restoreBusy) false
            else {
                state = state.copy(
                    backupBusy = true,
                    backupSaving = false,
                    backupProblem = null,
                    backupProblemCode = null,
                    backupProblemDayIso = null,
                    backupNote = null
                )
                true
            }
        }
        if (!started) return
        val snapshotAfterStart = state
        for (l in listeners) l(snapshotAfterStart)

        val appCtx = context.applicationContext
        executor.execute {
            continueBackupFlowOnWorker(
                appCtx = appCtx,
                storageDir = storageDir,
                dbPath = dbPath,
                folderUriString = folderUriString,
                tzId = tzId,
                use24h = use24h,
                localeId = localeId,
                allowLocal = allowLocal
            )
        }
    }

    private fun continueBackupFlowOnWorker(
        appCtx: Context,
        storageDir: File,
        dbPath: String,
        folderUriString: String,
        tzId: String,
        use24h: Boolean,
        localeId: String,
        allowLocal: Boolean
    ) {
        val keyStore = keyStoreFactory()
        if (isEraseBlocked()) {
            updateState { it.copy(backupBusy = false) }
            return
        }
        when (val st = keyStore.status(storageDir)) {
            is BackupKeyStore.KeyStatus.NotSet -> {
                synchronized(stateLock) { pendingBackupFolderUri = folderUriString }
                updateState {
                    it.copy(
                        backupBusy = false,
                        activePasswordPrompt = BackupPasswordPromptKind.CREATE,
                        backupKeyFileCorrupt = false,
                        passwordDialogError = null
                    )
                }
            }
            is BackupKeyStore.KeyStatus.NeedsPasswordReentry -> {
                synchronized(stateLock) { pendingBackupFolderUri = folderUriString }
                updateState {
                    it.copy(
                        backupBusy = false,
                        activePasswordPrompt = if (st.fileCorrupt) {
                            BackupPasswordPromptKind.CREATE
                        } else {
                            BackupPasswordPromptKind.REENTER
                        },
                        backupKeyFileCorrupt = st.fileCorrupt,
                        passwordDialogError = null
                    )
                }
            }
            is BackupKeyStore.KeyStatus.Ready -> {
                when (val unwrappedRes = keyStore.unwrapForBackup(storageDir)) {
                    is BackupKeyStore.UnwrapResult.Success -> {
                        unwrappedRes.key.use { unwrapped ->
                            executeBackupWithKeyOnWorker(
                                appCtx = appCtx,
                                storageDir = storageDir.absolutePath,
                                dbPath = dbPath,
                                folderUriString = folderUriString,
                                tzId = tzId,
                                use24h = use24h,
                                localeId = localeId,
                                allowLocal = allowLocal,
                                keyBytes = unwrapped.key,
                                saltBytes = unwrapped.salt,
                                rounds = unwrapped.rounds
                            )
                        }
                    }
                    BackupKeyStore.UnwrapResult.NotSet -> {
                        synchronized(stateLock) { pendingBackupFolderUri = folderUriString }
                        updateState {
                            it.copy(
                                backupBusy = false,
                                activePasswordPrompt = BackupPasswordPromptKind.CREATE,
                                backupKeyFileCorrupt = false,
                                passwordDialogError = null
                            )
                        }
                    }
                    is BackupKeyStore.UnwrapResult.NeedsPasswordReentry -> {
                        synchronized(stateLock) { pendingBackupFolderUri = folderUriString }
                        updateState {
                            it.copy(
                                backupBusy = false,
                                activePasswordPrompt = if (unwrappedRes.fileCorrupt) {
                                    BackupPasswordPromptKind.CREATE
                                } else {
                                    BackupPasswordPromptKind.REENTER
                                },
                                backupKeyFileCorrupt = unwrappedRes.fileCorrupt,
                                passwordDialogError = null
                            )
                        }
                    }
                }
            }
        }
    }

    private fun executeBackupWithKeyOnWorker(
        appCtx: Context,
        storageDir: String,
        dbPath: String,
        folderUriString: String,
        tzId: String,
        use24h: Boolean,
        localeId: String,
        allowLocal: Boolean,
        keyBytes: ByteArray,
        saltBytes: ByteArray,
        rounds: Int
    ) {
        if (!RestoreFileStaging.isAllowedBackupFolderUri(folderUriString, allowLocal)) {
            rejectNonLocalBackupFolder()
            return
        }
        updateState { it.copy(backupBusy = true, backupSaving = true) }
        val delayMs = TodayTestOverrides.backupDelayMs
        if (delayMs > 0L) {
            try {
                Thread.sleep(delayMs)
            } catch (_: InterruptedException) {
            }
        }
        val bridge = folderBridgeFactory(appCtx, folderUriString, allowLocal)
        if (bridge == null) {
            updateState {
                it.copy(
                    backupBusy = false,
                    backupSaving = false,
                    backupProblem = "Raavu can't reach your backups folder. Tap Choose another folder and pick it again."
                )
            }
            return
        }
        val res = runBackupCall(
            storageDir,
            dbPath,
            folderUriString,
            tzId,
            use24h,
            localeId,
            keyBytes,
            saltBytes,
            rounds,
            bridge,
            JcaBackupSealerCallbacks()
        )
        updateState { cur ->
            when (res) {
                is EngineResult.Failure -> cur.copy(
                    backupBusy = false,
                    backupSaving = false,
                    backupProblem = res.error.message,
                    backupNote = null
                )
                is EngineResult.Success -> {
                    val data = res.data
                    val nextSeq = cur.settingsReloadSeq + 1L
                    val dayIso = if (!data.saved && data.problemCode != null) currentWallDayIso(tzId) else null
                    cur.copy(
                        backupBusy = false,
                        backupSaving = false,
                        backupProblem = if (data.saved) null else data.problemMessage,
                        backupProblemCode = if (data.saved) null else data.problemCode,
                        backupProblemDayIso = dayIso,
                        backupNote = if (data.saved) data.statusMessage else null,
                        backupLastTextOverride = if (data.saved) data.lastBackupText else cur.backupLastTextOverride,
                        backupLastTextOverrideSeq = if (data.saved) nextSeq else cur.backupLastTextOverrideSeq,
                        settingsReloadSeq = nextSeq
                    )
                }
            }
        }
    }

    fun submitNewBackupPassword(
        context: Context,
        storageDir: File,
        dbPath: String,
        fallbackFolderUri: String?,
        tzId: String,
        use24h: Boolean,
        localeId: String,
        allowLocal: Boolean,
        saveFailedText: String,
        passwordChars: CharArray
    ) {
        val folderUri = synchronized(stateLock) { pendingBackupFolderUri } ?: fallbackFolderUri
        if (folderUri.isNullOrBlank()) {
            passwordChars.fill('\u0000')
            dismissBackupPasswordCreate()
            return
        }
        if (!RestoreFileStaging.isAllowedBackupFolderUri(folderUri, allowLocal)) {
            passwordChars.fill('\u0000')
            synchronized(stateLock) { pendingBackupFolderUri = null }
            rejectNonLocalBackupFolder()
            return
        }
        val started = synchronized(stateLock) {
            if (isEraseBlocked() || state.backupBusy || state.restoreBusy) false
            else {
                state = state.copy(backupBusy = true, passwordDialogError = null)
                true
            }
        }
        if (!started) {
            passwordChars.fill('\u0000')
            return
        }
        val snapshotAfterStart = state
        for (l in listeners) l(snapshotAfterStart)

        val appCtx = context.applicationContext
        executor.execute {
            if (isEraseBlocked()) {
                passwordChars.fill('\u0000')
                updateState { it.copy(backupBusy = false) }
                return@execute
            }
            val unwrapped = try {
                keyStoreFactory().setNewPassword(storageDir, passwordChars)
            } catch (_: Throwable) {
                null
            } finally {
                passwordChars.fill('\u0000')
            }
            if (isEraseBlocked()) {
                unwrapped?.close()
                updateState { it.copy(backupBusy = false) }
                return@execute
            }
            if (unwrapped == null) {
                updateState {
                    it.copy(backupBusy = false, passwordDialogError = saveFailedText)
                }
                return@execute
            }
            synchronized(stateLock) { pendingBackupFolderUri = null }
            updateState {
                it.copy(
                    backupSaving = true,
                    activePasswordPrompt = BackupPasswordPromptKind.NONE,
                    backupKeyFileCorrupt = false,
                    passwordDialogError = null
                )
            }
            unwrapped.use { key ->
                executeBackupWithKeyOnWorker(
                    appCtx = appCtx,
                    storageDir = storageDir.absolutePath,
                    dbPath = dbPath,
                    folderUriString = folderUri,
                    tzId = tzId,
                    use24h = use24h,
                    localeId = localeId,
                    allowLocal = allowLocal,
                    keyBytes = key.key,
                    saltBytes = key.salt,
                    rounds = key.rounds
                )
            }
        }
    }

    fun submitReenterBackupPassword(
        context: Context,
        storageDir: File,
        dbPath: String,
        fallbackFolderUri: String?,
        tzId: String,
        use24h: Boolean,
        localeId: String,
        allowLocal: Boolean,
        wrongText: String,
        saveFailedText: String,
        passwordChars: CharArray
    ) {
        val folderUri = synchronized(stateLock) { pendingBackupFolderUri } ?: fallbackFolderUri
        if (folderUri.isNullOrBlank()) {
            passwordChars.fill('\u0000')
            dismissBackupPasswordReenter()
            return
        }
        if (!RestoreFileStaging.isAllowedBackupFolderUri(folderUri, allowLocal)) {
            passwordChars.fill('\u0000')
            synchronized(stateLock) { pendingBackupFolderUri = null }
            rejectNonLocalBackupFolder()
            return
        }
        val started = synchronized(stateLock) {
            if (isEraseBlocked() || state.backupBusy || state.restoreBusy) false
            else {
                state = state.copy(backupBusy = true, passwordDialogError = null)
                true
            }
        }
        if (!started) {
            passwordChars.fill('\u0000')
            return
        }
        val snapshotAfterStart = state
        for (l in listeners) l(snapshotAfterStart)

        val appCtx = context.applicationContext
        executor.execute {
            if (isEraseBlocked()) {
                passwordChars.fill('\u0000')
                updateState { it.copy(backupBusy = false) }
                return@execute
            }
            val outcome = try {
                keyStoreFactory().reenterExistingPassword(storageDir, passwordChars)
            } finally {
                passwordChars.fill('\u0000')
            }
            if (isEraseBlocked()) {
                if (outcome is BackupKeyStore.ReentryResult.Success) outcome.key.close()
                updateState { it.copy(backupBusy = false) }
                return@execute
            }
            when (outcome) {
                is BackupKeyStore.ReentryResult.Success -> {
                    synchronized(stateLock) { pendingBackupFolderUri = null }
                    updateState {
                        it.copy(
                            backupSaving = true,
                            activePasswordPrompt = BackupPasswordPromptKind.NONE,
                            backupKeyFileCorrupt = false,
                            passwordDialogError = null
                        )
                    }
                    outcome.key.use { key ->
                        executeBackupWithKeyOnWorker(
                            appCtx = appCtx,
                            storageDir = storageDir.absolutePath,
                            dbPath = dbPath,
                            folderUriString = folderUri,
                            tzId = tzId,
                            use24h = use24h,
                            localeId = localeId,
                            allowLocal = allowLocal,
                            keyBytes = key.key,
                            saltBytes = key.salt,
                            rounds = key.rounds
                        )
                    }
                }
                BackupKeyStore.ReentryResult.WrongPassword -> {
                    updateState { it.copy(backupBusy = false, passwordDialogError = wrongText) }
                }
                is BackupKeyStore.ReentryResult.Failed -> {
                    updateState {
                        it.copy(
                            backupBusy = false,
                            passwordDialogError = outcome.message.ifBlank { saveFailedText }
                        )
                    }
                }
            }
        }
    }

    fun stopBackupsNow(context: Context, storageDir: File) {
        if (isEraseBlocked()) return
        val started = synchronized(stateLock) {
            if (isEraseBlocked() || state.backupBusy || state.restoreBusy) false
            else {
                state = state.copy(backupBusy = true, backupSaving = false)
                true
            }
        }
        if (!started) return
        val snapshotAfterStart = state
        for (l in listeners) l(snapshotAfterStart)

        val appCtx = context.applicationContext
        executor.execute {
            if (isEraseBlocked()) {
                updateState { it.copy(backupBusy = false, backupSaving = false) }
                return@execute
            }
            val res = stopBackupsCall(storageDir.absolutePath)
            if (res is EngineResult.Success && res.data.stopped) {
                releaseUnusedTreePermissions(appCtx, null)
            }
            updateState { cur ->
                when {
                    res is EngineResult.Success && res.data.stopped -> cur.copy(
                        backupBusy = false,
                        backupProblem = null,
                        backupProblemCode = null,
                        backupProblemDayIso = null,
                        backupNote = null,
                        backupLastTextOverride = null,
                        settingsReloadSeq = cur.settingsReloadSeq + 1L
                    )
                    res is EngineResult.Success && res.data.message != null -> cur.copy(
                        backupBusy = false,
                        backupProblem = res.data.message,
                        backupProblemCode = null,
                        backupProblemDayIso = null
                    )
                    res is EngineResult.Failure -> cur.copy(
                        backupBusy = false,
                        backupProblem = res.error.message,
                        backupProblemCode = null,
                        backupProblemDayIso = null
                    )
                    else -> cur.copy(backupBusy = false)
                }
            }
        }
    }

    /**
     * Starts backup settings again after `raavu-backups.json` became damaged or unreadable
     * (Round 1 Point 7). Refuses newer-version config files in the Swift engine, releases any
     * persisted SAF folder grants, and triggers a fresh Settings reload.
     */
    fun resetDamagedBackupConfig(context: Context, storageDir: File) {
        if (isEraseBlocked()) return
        val started = synchronized(stateLock) {
            if (isEraseBlocked() || state.backupBusy || state.restoreBusy) false
            else {
                state = state.copy(
                    backupBusy = true,
                    backupSaving = false,
                    backupProblem = null,
                    backupProblemCode = null,
                    backupProblemDayIso = null,
                    backupNote = null
                )
                true
            }
        }
        if (!started) return
        val snapshotAfterStart = state
        for (l in listeners) l(snapshotAfterStart)

        val appCtx = context.applicationContext
        executor.execute {
            if (isEraseBlocked()) {
                updateState { it.copy(backupBusy = false) }
                return@execute
            }
            val res = updateSettingsForReset(
                storageDir.absolutePath,
                """{"action":"reset_backup_config"}"""
            )
            if (res is EngineResult.Success && res.data.backups.configProblemCode == null) {
                // Round 2 D2: If raavu-backups.json turned out to be readable after all and kept
                // its folder, preserve that folder's persisted SAF access instead of releasing it.
                val keptFolderUri = res.data.backups.folderUri?.takeIf { res.data.backups.hasFolder }
                releaseUnusedTreePermissions(appCtx, keptFolderUri)
            }
            updateState { cur ->
                when (res) {
                    is EngineResult.Success -> cur.copy(
                        backupBusy = false,
                        backupProblem = null,
                        backupProblemCode = null,
                        backupProblemDayIso = null,
                        backupNote = null,
                        backupLastTextOverride = null,
                        settingsReloadSeq = cur.settingsReloadSeq + 1L
                    )
                    is EngineResult.Failure -> cur.copy(
                        backupBusy = false,
                        backupProblem = res.error.message
                    )
                }
            }
        }
    }

    fun handlePickedRestoreFile(
        context: Context,
        storageDir: File,
        dbPath: String,
        uri: Uri,
        tzId: String,
        backupsWording: SettingsBackupsSection?
    ) {
        if (isEraseBlocked()) return
        val started = synchronized(stateLock) {
            if (isEraseBlocked() || state.restoreBusy || state.backupBusy) false
            else {
                state = state.copy(restoreBusy = true, restoreResult = null)
                true
            }
        }
        if (!started) return
        val snapshotAfterStart = state
        for (l in listeners) l(snapshotAfterStart)

        val appCtx = context.applicationContext
        val unlockTitle = backupsWording?.restoreButtonTitle ?: "Restore from a backup"
        val unlockReason = backupsWording?.restoreUnlockReason ?: "Confirm that you want to restore a backup into Raavu."
        val notConfirmedText = backupsWording?.restoreNotConfirmed ?: "Not confirmed, so nothing was changed."
        val promptUnavailableText = backupsWording?.restorePromptUnavailable
            ?: "Android couldn't show the screen-lock prompt just now, so nothing was changed. Try again."
        val copyFailedText = backupsWording?.restoreCopyFailed
            ?: "Raavu couldn't read that backup file. Nothing was changed. Try again."

        executor.execute {
            if (isEraseBlocked()) {
                updateState { it.copy(restoreBusy = false) }
                return@execute
            }
            val confirmOutcome = DeviceLockPrompt.confirmBlocking(
                activityProvider = { currentLiveActivity() },
                context = appCtx,
                title = unlockTitle,
                subtitle = unlockReason
            )
            if (confirmOutcome != LockConfirmOutcome.CONFIRMED) {
                val isUnavailable = (confirmOutcome == LockConfirmOutcome.UNAVAILABLE)
                updateState {
                    it.copy(
                        restoreBusy = false,
                        restoreResult = RestoreResult(
                            restored = false,
                            alreadyImported = false,
                            wrongPassword = false,
                            rowsAdded = 0,
                            title = if (isUnavailable) promptUnavailableText else notConfirmedText,
                            lines = emptyList(),
                            errorCode = if (isUnavailable) "prompt_unavailable" else "not_confirmed"
                        )
                    )
                }
                return@execute
            }

            when (val stagedOutcome = RestoreFileStaging.copyPickedBackupToTemp(appCtx, uri)) {
                RestoreFileStaging.StageOutcome.TooLarge -> {
                    updateState {
                        it.copy(
                            restoreBusy = false,
                            restoreResult = RestoreResult(
                                restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                                title = "That backup is larger than the 4 GiB import limit. Nothing was changed.",
                                lines = emptyList(), errorCode = "too_large"
                            )
                        )
                    }
                    return@execute
                }
                RestoreFileStaging.StageOutcome.Failed -> {
                    updateState {
                        it.copy(
                            restoreBusy = false,
                            restoreResult = RestoreResult(
                                restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                                title = copyFailedText, lines = emptyList(), errorCode = "copy_failed"
                            )
                        )
                    }
                    return@execute
                }
                is RestoreFileStaging.StageOutcome.Ready -> {
                    val staged = stagedOutcome.staged
                    val inspected = RaavuSyncHost.engineClient.inspectBackupFile(staged.file.absolutePath)
                    if (inspected is EngineResult.Failure) {
                        staged.cleanup()
                        updateState {
                            it.copy(
                                restoreBusy = false,
                                restoreResult = RestoreResult(
                                    restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                                    title = inspected.error.message, lines = emptyList(), errorCode = inspected.error.code
                                )
                            )
                        }
                        return@execute
                    }
                    val info = (inspected as EngineResult.Success).data
                    if (info.status == "password_locked") {
                        val oldStaged = synchronized(stateLock) {
                            val prev = pendingRestoreStaged
                            pendingRestoreStaged = staged
                            pendingRestoreInspection = info
                            prev
                        }
                        oldStaged?.cleanup()
                        updateState {
                            it.copy(
                                restoreBusy = false,
                                activePasswordPrompt = BackupPasswordPromptKind.RESTORE,
                                passwordDialogError = null
                            )
                        }
                        return@execute
                    }
                    if (info.status != "unlocked") {
                        staged.cleanup()
                        updateState {
                            it.copy(
                                restoreBusy = false,
                                restoreResult = RestoreResult(
                                    restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                                    title = info.message ?: copyFailedText,
                                    lines = emptyList(), errorCode = info.status
                                )
                            )
                        }
                        return@execute
                    }

                    val delayMs = TodayTestOverrides.restoreDelayMs
                    if (delayMs > 0L) {
                        try {
                            Thread.sleep(delayMs)
                        } catch (_: InterruptedException) {
                        }
                    }

                    // Plain unlocked backup (or non-backup file): delegate directly to Swift importHistory.
                    val res = RaavuSyncHost.engineClient.restoreBackup(
                        storageDir = storageDir.absolutePath,
                        dbPath = dbPath,
                        sourcePath = staged.file.absolutePath,
                        timeZoneId = tzId,
                        keyBytes = null,
                        sealerHost = null
                    )
                    staged.cleanup()
                    finishRestoreOnWorker(res)
                }
            }
        }
    }

    fun submitRestorePassword(
        storageDir: File,
        dbPath: String,
        tzId: String,
        passwordChars: CharArray
    ) {
        val pair = synchronized(stateLock) {
            if (isEraseBlocked() || state.restoreBusy || state.backupBusy) null
            else {
                val staged = pendingRestoreStaged
                val info = pendingRestoreInspection
                if (staged == null || info == null || info.saltBase64 == null || info.rounds == null) {
                    null
                } else {
                    state = state.copy(restoreBusy = true, passwordDialogError = null)
                    staged to info
                }
            }
        }
        if (pair == null) {
            passwordChars.fill('\u0000')
            if (!state.restoreBusy) dismissRestorePasswordDialog()
            return
        }
        val snapshotAfterStart = state
        for (l in listeners) l(snapshotAfterStart)

        val (staged, info) = pair
        executor.execute {
            var deriveOom = false
            val key: ByteArray? = try {
                val salt = Base64.decode(info.saltBase64, Base64.DEFAULT)
                BackupCrypto.deriveKey(passwordChars, salt, info.rounds!!)
            } catch (_: OutOfMemoryError) {
                deriveOom = true
                null
            } catch (_: Throwable) {
                null
            } finally {
                passwordChars.fill('\u0000')
            }
            if (key == null) {
                updateState {
                    it.copy(
                        restoreBusy = false,
                        passwordDialogError = if (deriveOom) {
                            "This phone ran out of memory while opening that backup. Nothing was changed. Close other apps and try again."
                        } else {
                            "That backup file didn't pass its check. Nothing was changed. Try another backup."
                        }
                    )
                }
                return@execute
            }
            val delayMs = TodayTestOverrides.restoreDelayMs
            if (delayMs > 0L) {
                try {
                    Thread.sleep(delayMs)
                } catch (_: InterruptedException) {
                }
            }
            val res = try {
                RaavuSyncHost.engineClient.restoreBackup(
                    storageDir = storageDir.absolutePath,
                    dbPath = dbPath,
                    sourcePath = staged.file.absolutePath,
                    timeZoneId = tzId,
                    keyBytes = key,
                    sealerHost = JcaBackupSealerCallbacks()
                )
            } finally {
                key.fill(0)
            }
            if (res is EngineResult.Success && res.data.wrongPassword) {
                updateState {
                    it.copy(restoreBusy = false, passwordDialogError = res.data.title)
                }
                return@execute
            }
            synchronized(stateLock) {
                if (pendingRestoreStaged === staged) {
                    pendingRestoreStaged = null
                    pendingRestoreInspection = null
                }
            }
            staged.cleanup()
            finishRestoreOnWorker(res)
        }
    }

    private fun finishRestoreOnWorker(res: EngineResult<RestoreResult>) {
        updateState { cur ->
            val resultObj = when (res) {
                is EngineResult.Failure -> RestoreResult(
                    restored = false,
                    alreadyImported = false,
                    wrongPassword = false,
                    rowsAdded = 0,
                    title = res.error.message,
                    lines = emptyList(),
                    errorCode = res.error.code
                )
                is EngineResult.Success -> res.data
            }
            val restoredOk = resultObj.restored
            cur.copy(
                restoreBusy = false,
                restoreResult = resultObj,
                activePasswordPrompt = if (cur.activePasswordPrompt == BackupPasswordPromptKind.RESTORE) {
                    BackupPasswordPromptKind.NONE
                } else {
                    cur.activePasswordPrompt
                },
                passwordDialogError = null,
                settingsReloadSeq = if (restoredOk) cur.settingsReloadSeq + 1L else cur.settingsReloadSeq,
                restoreSuccessSeq = if (restoredOk) cur.restoreSuccessSeq + 1L else cur.restoreSuccessSeq
            )
        }
    }
}
