package local.example.raavu.engine

import android.app.Service
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import local.example.raavu.backup.BackupCrypto
import local.example.raavu.backup.BackupKeyStore
import local.example.raavu.backup.DeleteAllCallbacks
import local.example.raavu.backup.DeleteAllHost
import local.example.raavu.backup.JcaBackupSealerCallbacks
import local.example.raavu.backup.LocalDirBackupFolderBridge
import local.example.raavu.backup.LockConfirmOutcome
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.PhoneIdentityStatus
import local.example.raavu.ble.RaavuSyncHost
import java.io.File
import java.security.KeyStore
import java.util.TimeZone

/**
 * Debug-only bound service running in its own OS process (`android:process=":restart_probe"`).
 * Lets instrumentation tests sync with the pretend ring, kill the Linux process via
 * `Process.killProcess(Process.myPid())`, re-bind into a brand-new OS process (`pid2 != pid1`),
 * and prove all persisted Swift sync state, `ring.db`, and `AndroidKeyStore` identity survive.
 *
 * Excluded from Release builds by the `debug` source set and checked by `ReleaseArtifactVerifier`.
 */
class ProcessRestartProbeService : Service() {
    companion object {
        const val MSG_SYNC_AND_RECORD = 1
        const val MSG_KILL_SELF = 2
        const val MSG_READ_AFTER_RESTART = 3
        const val MSG_DELETE_ALL_KILL_AT_STEP = 4
        const val MSG_DELETE_ALL_FINISH_AFTER_RESTART = 5

        const val KEY_STORAGE_DIR = "storageDir"
        const val KEY_DB_PATH = "dbPath"
        const val KEY_TIME_ZONE = "timeZone"
        const val KEY_BACKUP_DIR = "backupDir"
        const val KEY_KILL_STEP = "killStep"
        const val KEY_BACKUP_PASSWORD = "backupPassword"

        const val KEY_OK = "ok"
        const val KEY_ERROR = "error"
        const val KEY_PID = "pid"
        const val KEY_BINDING_TAG = "bindingTag"
        const val KEY_DERIVED_UUID = "derivedUuid"
        const val KEY_STATUS_JSON = "statusJson"
        const val KEY_SCORES_JSON = "scoresJson"
        const val KEY_STATE_JSON = "stateJson"
        const val KEY_MARK_PRESENT = "markPresent"
        const val KEY_BLOCKED_BEFORE_RETRY = "blockedBeforeRetry"
        const val KEY_RESTORED_AFTER_DELETE = "restoredAfterDelete"
        const val KEY_SETUP_SHOWN_AFTER_DELETE = "setupShownAfterDelete"

        // Synthetic MAC compliant with tests/test_repo_privacy.py MAC_OK.
        private const val TEST_SYNTHETIC_MAC = "00:FF:00:FF:00:FF"
    }

    private lateinit var workerThread: HandlerThread
    private lateinit var workerHandler: Handler
    private lateinit var messenger: Messenger

    override fun onCreate() {
        super.onCreate()
        workerThread = HandlerThread("raavu-restart-probe").apply { start() }
        workerHandler = object : Handler(workerThread.looper) {
            override fun handleMessage(msg: Message) {
                val replyTo = msg.replyTo
                val requestData = msg.data
                when (msg.what) {
                    MSG_SYNC_AND_RECORD -> sendReply(replyTo, handleSyncAndRecord(requestData))
                    MSG_READ_AFTER_RESTART -> sendReply(replyTo, handleReadAfterRestart(requestData))
                    MSG_DELETE_ALL_KILL_AT_STEP -> handleDeleteAllKillAtStep(replyTo, requestData)
                    MSG_DELETE_ALL_FINISH_AFTER_RESTART -> sendReply(replyTo, handleDeleteAllFinishAfterRestart(requestData))
                    MSG_KILL_SELF -> {
                        val reply = Bundle().apply {
                            putBoolean(KEY_OK, true)
                            putInt(KEY_PID, Process.myPid())
                        }
                        sendReply(replyTo, reply)
                        Handler(Looper.getMainLooper()).postDelayed({
                            Process.killProcess(Process.myPid())
                        }, 50L)
                    }
                }
            }
        }
        messenger = Messenger(workerHandler)
    }

    override fun onBind(intent: Intent?): IBinder = messenger.binder

    override fun onDestroy() {
        workerThread.quitSafely()
        super.onDestroy()
    }

    private fun sendReply(replyTo: Messenger?, payload: Bundle) {
        if (replyTo == null) return
        val out = Message.obtain().apply { data = payload }
        try {
            replyTo.send(out)
        } catch (_: Exception) {
        }
    }

    private fun handleSyncAndRecord(data: Bundle): Bundle {
        return try {
            val storageDir = File(requireNotNull(data.getString(KEY_STORAGE_DIR)))
            val dbFile = File(requireNotNull(data.getString(KEY_DB_PATH)))
            val tz = data.getString(KEY_TIME_ZONE) ?: TimeZone.getDefault().id

            val id = AndroidKeyStoreIdentity()
            val idStatus = id.status() as? PhoneIdentityStatus.Available
                ?: return errorBundle("AndroidKeyStore identity unavailable: ${id.status()}")
            val derivedUuid = id.peripheralIdForAddress(TEST_SYNTHETIC_MAC)
                ?: return errorBundle("Failed to derive phone-bound UUID")

            val init = RaavuSyncHost.resetAndReconfigure(applicationContext, storageDir, dbFile)
            if (init is EngineResult.Failure) {
                return errorBundle("configureSync failed: ${init.error}")
            }

            val client = RaavuSyncHost.engineClient
            val pretendOn = client.setPretendRingMode(enabled = true, fastPace = true)
            if (pretendOn is EngineResult.Failure) {
                return errorBundle("setPretendRingMode failed: ${pretendOn.error}")
            }
            client.resetPretendRing()

            val searchStart = client.startSearch(tz)
            if (searchStart is EngineResult.Failure) {
                return errorBundle("startSearch failed: ${searchStart.error}")
            }
            val found = waitForStatus(timeoutMs = 15_000L) { !it.isFinding && it.searched && it.candidates.isNotEmpty() }
                ?: return errorBundle("Search timed out without pretend candidates")

            val works = found.candidates.firstOrNull { it.displayName.contains("(works)") }
                ?: return errorBundle("Missing pretend '(works)' candidate: ${found.candidates}")

            val choose = client.chooseRing(works.peripheralId, confirmed = true, timeZoneId = tz)
            if (choose is EngineResult.Failure) {
                return errorBundle("chooseRing failed: ${choose.error}")
            }
            val synced = waitForStatus(timeoutMs = 20_000L) {
                !it.isFinding && !it.isSyncing && it.hasRing && it.lastSync != null && it.hasData
            } ?: return errorBundle("Sync did not finish in time; last=${client.syncStatus()}")

            if (synced.syncProblemText != null) {
                return errorBundle("Unexpected sync problem: ${synced.syncProblemText}")
            }

            val stateFile = File(storageDir, "raavu-sync-state.json")
            val stateJson = if (stateFile.isFile) stateFile.readText() else ""
            val statusJson = NativeEngine.nativeSyncStatus(tz, true, "en-US") ?: ""
            val scoresJson = NativeEngine.nativeDayScores(dbFile.absolutePath, "", tz) ?: ""

            Bundle().apply {
                putBoolean(KEY_OK, true)
                putInt(KEY_PID, Process.myPid())
                putString(KEY_BINDING_TAG, idStatus.bindingTag)
                putString(KEY_DERIVED_UUID, derivedUuid)
                putString(KEY_STATUS_JSON, statusJson)
                putString(KEY_SCORES_JSON, scoresJson)
                putString(KEY_STATE_JSON, stateJson)
            }
        } catch (t: Throwable) {
            errorBundle("Exception in sync: ${t.javaClass.simpleName}: ${t.message}")
        }
    }

    private fun handleReadAfterRestart(data: Bundle): Bundle {
        return try {
            val storageDir = File(requireNotNull(data.getString(KEY_STORAGE_DIR)))
            val dbFile = File(requireNotNull(data.getString(KEY_DB_PATH)))
            val tz = data.getString(KEY_TIME_ZONE) ?: TimeZone.getDefault().id

            val id = AndroidKeyStoreIdentity()
            val idStatus = id.status() as? PhoneIdentityStatus.Available
                ?: return errorBundle("AndroidKeyStore unavailable after restart: ${id.status()}")
            val derivedUuid = id.peripheralIdForAddress(TEST_SYNTHETIC_MAC)
                ?: return errorBundle("Failed to derive UUID after restart")

            val init = RaavuSyncHost.resetAndReconfigure(applicationContext, storageDir, dbFile)
            if (init is EngineResult.Failure) {
                return errorBundle("configureSync after restart failed: ${init.error}")
            }
            val client = RaavuSyncHost.engineClient
            val pretendOn = client.setPretendRingMode(enabled = true, fastPace = true)
            if (pretendOn is EngineResult.Failure) {
                return errorBundle("setPretendRingMode after restart failed: ${pretendOn.error}")
            }

            val stateFile = File(storageDir, "raavu-sync-state.json")
            val stateJson = if (stateFile.isFile) stateFile.readText() else ""
            val statusJson = NativeEngine.nativeSyncStatus(tz, true, "en-US") ?: ""
            val scoresJson = NativeEngine.nativeDayScores(dbFile.absolutePath, "", tz) ?: ""

            Bundle().apply {
                putBoolean(KEY_OK, true)
                putInt(KEY_PID, Process.myPid())
                putString(KEY_BINDING_TAG, idStatus.bindingTag)
                putString(KEY_DERIVED_UUID, derivedUuid)
                putString(KEY_STATUS_JSON, statusJson)
                putString(KEY_SCORES_JSON, scoresJson)
                putString(KEY_STATE_JSON, stateJson)
            }
        } catch (t: Throwable) {
            errorBundle("Exception after restart: ${t.javaClass.simpleName}: ${t.message}")
        }
    }

    private fun handleDeleteAllKillAtStep(replyTo: Messenger?, data: Bundle) {
        try {
            val storageDir = File(requireNotNull(data.getString(KEY_STORAGE_DIR)))
            val dbFile = File(requireNotNull(data.getString(KEY_DB_PATH)))
            val backupDir = File(requireNotNull(data.getString(KEY_BACKUP_DIR)))
            val killStep = requireNotNull(data.getString(KEY_KILL_STEP))
            val tz = data.getString(KEY_TIME_ZONE) ?: "America/Chicago"
            val passStr = data.getString(KEY_BACKUP_PASSWORD) ?: "synthetic-test-pass-4b"

            storageDir.mkdirs()
            backupDir.mkdirs()
            NativeEngine.configureTempDirectory(applicationContext.cacheDir, overwrite = true)

            // 1. Seed real data, settings, sleep-times, score-revisions, leftover temp dir,
            //    BOTH AndroidKeyStore keys, AND one password-locked backup in backupDir.
            val tmpSample = File(storageDir, "sample-delete-probe.db")
            val seeded = RaavuSyncHost.engineClient.seedSampleDatabase(tmpSample.absolutePath, "2026-11-16")
            if (seeded is EngineResult.Failure) {
                sendReply(replyTo, errorBundle("seed failed: ${seeded.error}"))
                return
            }
            if (dbFile.exists()) dbFile.delete()
            tmpSample.renameTo(dbFile)

            val init = RaavuSyncHost.resetAndReconfigure(applicationContext, storageDir, dbFile)
            if (init is EngineResult.Failure) {
                sendReply(replyTo, errorBundle("configureSync failed: ${init.error}"))
                return
            }
            val idStatus = AndroidKeyStoreIdentity().status()
            if (idStatus !is PhoneIdentityStatus.Available) {
                sendReply(replyTo, errorBundle("Ring keystore unavailable: $idStatus"))
                return
            }

            // Write settings (with privacyMode=true so raavu-privacy-on exists too), sleep-times, score-revisions, temp copy.
            RaavuSyncHost.engineClient.updateSettings(storageDir.absolutePath, """{"privacyMode":true}""")
            File(storageDir, "sleep-times.json").writeText("""{"schema":1}""")
            File(storageDir, "score-revisions.json").writeText("""{"schema":1}""")
            val leftoverTemp = File(applicationContext.cacheDir, "phone-backup-probe-leftover").apply { mkdirs() }
            File(leftoverTemp, "partial.tmp").writeText("leftover")

            // Create real Keystore-wrapped backup key and save one locked backup into backupDir.
            val passChars = passStr.toCharArray()
            val unwrapped = try {
                BackupKeyStore().setNewPassword(storageDir, passChars)
            } finally {
                passChars.fill('\u0000')
            }
            val folderBridge = LocalDirBackupFolderBridge(backupDir)
            val checked = RaavuSyncHost.engineClient.checkBackupFolder(
                storageDir.absolutePath, dbFile.absolutePath,
                "file://${backupDir.absolutePath}", "Backups", tz, folderBridge
            )
            if (checked !is EngineResult.Success || !checked.data.accepted) {
                unwrapped.close()
                sendReply(replyTo, errorBundle("checkBackupFolder failed: $checked"))
                return
            }
            val backed = unwrapped.use { k ->
                RaavuSyncHost.engineClient.runBackup(
                    storageDir.absolutePath, dbFile.absolutePath,
                    "file://${backupDir.absolutePath}", tz, true, "en-US",
                    k.key, k.salt, k.rounds, folderBridge, JcaBackupSealerCallbacks()
                )
            }
            if (backed !is EngineResult.Success || !backed.data.saved) {
                sendReply(replyTo, errorBundle("runBackup failed: $backed"))
                return
            }

            // Initialize DeleteAllFlow in clean state (opened = true).
            val preStatus = DeleteAllHost.checkStatusSync(applicationContext, storageDir, dbFile.absolutePath)
            if (preStatus.state != "none") {
                sendReply(replyTo, errorBundle("Expected pre-delete state=none, got ${preStatus.state}"))
                return
            }

            // 2. Install debug erase step hook to kill this Linux process mid-erase when killStep != "close_raavu".
            var killedInHook = false
            if (killStep != "close_raavu") {
                DebugNativeEngine.nativeSetDeleteAllStepHook(object : DebugDeleteStepHook {
                    override fun onStep(stepName: String) {
                        if (stepName == killStep && !killedInHook) {
                            killedInHook = true
                            val markFile = File(storageDir, "delete-all-confirmed")
                            sendReply(replyTo, Bundle().apply {
                                putBoolean(KEY_OK, true)
                                putInt(KEY_PID, Process.myPid())
                                putBoolean(KEY_MARK_PRESENT, markFile.isFile && markFile.length() == 0L)
                            })
                            try {
                                Thread.sleep(80L)
                            } catch (_: InterruptedException) {
                            }
                            Process.killProcess(Process.myPid())
                        }
                    }
                })
            } else {
                DebugNativeEngine.nativeSetDeleteAllStepHook(null)
            }

            val callbacks = object : DeleteAllCallbacks {
                override fun confirmDeviceLock(): Int = LockConfirmOutcome.CONFIRMED.wireCode
                override fun erasePlatformData(): Boolean =
                    DeleteAllHost.eraseAndroidPlatformData(applicationContext, storageDir)
                override fun onStateChanged(statusJson: String) {}
            }
            val result = RaavuSyncHost.engineClient.deleteAllAction(
                storageDir = storageDir.absolutePath,
                dbPath = dbFile.absolutePath,
                cacheDir = applicationContext.cacheDir.absolutePath,
                action = "start",
                callbacks = callbacks
            )
            DebugNativeEngine.nativeSetDeleteAllStepHook(null)
            if (result !is EngineResult.Success || result.data.state != "close_raavu") {
                sendReply(replyTo, errorBundle("Expected close_raavu, got $result"))
                return
            }
            val markFile = File(storageDir, "delete-all-confirmed")
            sendReply(replyTo, Bundle().apply {
                putBoolean(KEY_OK, true)
                putInt(KEY_PID, Process.myPid())
                putBoolean(KEY_MARK_PRESENT, markFile.isFile && markFile.length() == 0L)
            })
            Handler(Looper.getMainLooper()).postDelayed({
                Process.killProcess(Process.myPid())
            }, 60L)
        } catch (t: Throwable) {
            sendReply(replyTo, errorBundle("Exception in killAtStep: ${t.javaClass.simpleName}: ${t.message}"))
        }
    }

    private fun handleDeleteAllFinishAfterRestart(data: Bundle): Bundle {
        return try {
            val storageDir = File(requireNotNull(data.getString(KEY_STORAGE_DIR)))
            val dbFile = File(requireNotNull(data.getString(KEY_DB_PATH)))
            val backupDir = File(requireNotNull(data.getString(KEY_BACKUP_DIR)))
            val tz = data.getString(KEY_TIME_ZONE) ?: "America/Chicago"
            val passStr = data.getString(KEY_BACKUP_PASSWORD) ?: "synthetic-test-pass-4b"

            NativeEngine.configureTempDirectory(applicationContext.cacheDir, overwrite = true)

            // 1. Fresh OS process inspects DeleteAllMark FIRST -> must be "finishing" and hide app!
            val statusAtLaunch = DeleteAllHost.checkStatusSync(applicationContext, storageDir, dbFile.absolutePath)
            if (statusAtLaunch.state != "finishing" || !statusAtLaunch.hidesApp || !statusAtLaunch.blocksWork) {
                return errorBundle("Expected finishing on restart, got $statusAtLaunch")
            }

            // 2. While finishing, DataGate MUST refuse opening DB, saving settings, or configuring sync!
            val todayBlocked = RaavuSyncHost.engineClient.todayPage(
                storageDir.absolutePath, dbFile.absolutePath, "", tz,
                1_794_841_200L, 1_794_841_200L
            )
            val settingsBlocked = RaavuSyncHost.engineClient.updateSettings(
                storageDir.absolutePath, """{"compactDashboard":true}"""
            )
            val blockedAll = (todayBlocked is EngineResult.Failure && todayBlocked.error.code == "deleting") &&
                (settingsBlocked is EngineResult.Failure)

            // 3. Run retry in this restarted process -> must finish erasing, remove Keystore keys, clear mark!
            val callbacks = object : DeleteAllCallbacks {
                override fun confirmDeviceLock(): Int = LockConfirmOutcome.CANCELLED.wireCode // must not ask lock again on restart!
                override fun erasePlatformData(): Boolean =
                    DeleteAllHost.eraseAndroidPlatformData(applicationContext, storageDir)
                override fun onStateChanged(statusJson: String) {}
            }
            val finished = RaavuSyncHost.engineClient.deleteAllAction(
                storageDir = storageDir.absolutePath,
                dbPath = dbFile.absolutePath,
                cacheDir = applicationContext.cacheDir.absolutePath,
                action = "retry",
                callbacks = callbacks
            )
            if (finished !is EngineResult.Success || finished.data.state != "none" || finished.data.blocksWork) {
                return errorBundle("Expected state=none after restart retry, got $finished")
            }

            // 4. Confirm EVERY app file, leftover temp dir, mark, AND BOTH Keystore keys are gone!
            val mustBeGone = listOf(
                dbFile,
                File(storageDir, "ring.db-wal"),
                File(storageDir, "ring.db-shm"),
                File(storageDir, "sleep-times.json"),
                File(storageDir, "score-revisions.json"),
                File(storageDir, "raavu-sync-state.json"),
                File(storageDir, "raavu-settings.json"),
                File(storageDir, "raavu-privacy-on"),
                File(storageDir, "raavu-backups.json"),
                File(storageDir, "raavu-backup-key.json"),
                File(storageDir, "delete-all-confirmed"),
                File(applicationContext.cacheDir, "phone-backup-probe-leftover")
            )
            val survivors = mustBeGone.filter { it.exists() }.map { it.name }
            if (survivors.isNotEmpty()) {
                return errorBundle("Files survived Delete All: $survivors")
            }
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            if (ks.containsAlias(AndroidKeyStoreIdentity.DEFAULT_KEY_ALIAS)) {
                return errorBundle("Ring Keystore alias survived Delete All")
            }
            if (ks.containsAlias(BackupKeyStore.DEFAULT_KEY_ALIAS)) {
                return errorBundle("Backup Keystore alias survived Delete All")
            }

            // 5. Next launch settings snapshot shows fresh Setup ("Do you have a ring?").
            val settingsAfter = RaavuSyncHost.engineClient.settingsSnapshot(
                storageDir.absolutePath, "0.7.5", "1", true, false, "en-US", tz
            )
            val setupShown = settingsAfter is EngineResult.Success && settingsAfter.data.setup.isShown

            // 6. Backup file in chosen folder STILL exists and STILL opens with the password!
            val backupFile = backupDir.listFiles()
                ?.firstOrNull { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") }
                ?: return errorBundle("Backup file missing from chosen folder after Delete All")
            val inspected = RaavuSyncHost.engineClient.inspectBackupFile(backupFile.absolutePath)
            if (inspected !is EngineResult.Success || inspected.data.status != "password_locked") {
                return errorBundle("Backup inspection failed after Delete All: $inspected")
            }
            val salt = android.util.Base64.decode(inspected.data.saltBase64!!, android.util.Base64.DEFAULT)
            val rounds = inspected.data.rounds!!
            val passChars = passStr.toCharArray()
            val key = try {
                BackupCrypto.deriveKey(passChars, salt, rounds)
            } finally {
                passChars.fill('\u0000')
            }
            val restored = try {
                RaavuSyncHost.engineClient.restoreBackup(
                    storageDir.absolutePath, dbFile.absolutePath, backupFile.absolutePath,
                    tz, key, JcaBackupSealerCallbacks()
                )
            } finally {
                key.fill(0)
            }
            val restoredOk = restored is EngineResult.Success && restored.data.restored && restored.data.rowsAdded > 0

            Bundle().apply {
                putBoolean(KEY_OK, true)
                putInt(KEY_PID, Process.myPid())
                putBoolean(KEY_BLOCKED_BEFORE_RETRY, blockedAll)
                putBoolean(KEY_SETUP_SHOWN_AFTER_DELETE, setupShown)
                putBoolean(KEY_RESTORED_AFTER_DELETE, restoredOk)
            }
        } catch (t: Throwable) {
            errorBundle("Exception in finishAfterRestart: ${t.javaClass.simpleName}: ${t.message}")
        }
    }

    private fun waitForStatus(timeoutMs: Long, predicate: (SyncStatus) -> Boolean): SyncStatus? {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            val res = RaavuSyncHost.engineClient.syncStatus()
            if (res is EngineResult.Success && predicate(res.data)) {
                return res.data
            }
            Thread.sleep(25L)
        }
        return null
    }

    private fun errorBundle(message: String): Bundle = Bundle().apply {
        putBoolean(KEY_OK, false)
        putInt(KEY_PID, Process.myPid())
        putString(KEY_ERROR, message)
    }
}
