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
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.PhoneIdentityStatus
import local.example.raavu.ble.RaavuSyncHost
import java.io.File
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

        const val KEY_STORAGE_DIR = "storageDir"
        const val KEY_DB_PATH = "dbPath"
        const val KEY_TIME_ZONE = "timeZone"

        const val KEY_OK = "ok"
        const val KEY_ERROR = "error"
        const val KEY_PID = "pid"
        const val KEY_BINDING_TAG = "bindingTag"
        const val KEY_DERIVED_UUID = "derivedUuid"
        const val KEY_STATUS_JSON = "statusJson"
        const val KEY_SCORES_JSON = "scoresJson"
        const val KEY_STATE_JSON = "stateJson"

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
