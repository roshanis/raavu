package local.example.raavu.backup

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.DeleteAllStatusInfo
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.SettingsJsonParser
import local.example.raavu.ui.FoldPersistence
import local.example.raavu.ui.SettingsPersistence
import local.example.raavu.ui.SleepTimesPersistence
import java.io.File
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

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
    private fun ensureMainLooperAttached(storageDir: File, dbPath: String) {
        if (mainLooperAttached) return
        val mainLooper = Looper.getMainLooper() ?: return
        if (Looper.myLooper() == mainLooper) {
            // Current call is already on Android's main thread; nativeDeleteAllStatus attaches ALooper.
            return
        }
        val latch = CountDownLatch(1)
        Handler(mainLooper).post {
            try {
                RaavuSyncHost.engineClient.deleteAllStatus(storageDir.absolutePath, dbPath)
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

    private fun publish(status: DeleteAllStatusInfo) {
        latestStatus = status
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
        NativeEngine.configureTempDirectory(ctx.cacheDir, overwrite = true)
        val onMain = Looper.myLooper() == Looper.getMainLooper()
        if (!onMain) {
            ensureMainLooperAttached(storageDir, dbPath)
        }
        return when (val res = RaavuSyncHost.engineClient.deleteAllStatus(storageDir.absolutePath, dbPath)) {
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
                ensureMainLooperAttached(storageDir, dbPath)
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
    fun eraseAndroidPlatformData(context: Context, storageDir: File): Boolean {
        // Wait for any already-queued fold/settings/sleep-times writes to drain first, then clear.
        FoldPersistence.awaitPending()
        SettingsPersistence.awaitPending()
        SleepTimesPersistence.awaitPending()
        SettingsPersistence.clearAllFailures()
        SleepTimesPersistence.clearAllForErase()
        RaavuSyncHost.clearCachedStatusForErase()

        val ringKeyGone = AndroidKeyStoreIdentity().deleteForErase()
        val backupKeyGone = BackupKeyStore().deleteForErase(storageDir)
        RestoreFileStaging.releaseAllPersistedTreePermissions(context)
        return ringKeyGone && backupKeyGone
    }
}
