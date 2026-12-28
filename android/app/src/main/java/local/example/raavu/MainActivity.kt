package local.example.raavu

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.widget.Button
import android.widget.CheckBox
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.DayScores
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.NativeEngineClient
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.SyncCandidate
import local.example.raavu.engine.SyncModeSupport
import local.example.raavu.engine.SyncStatus
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import kotlin.math.roundToInt

/**
 * Plain Part 2 test screen: connects the shared Swift engine + sync controller via JNI,
 * lets the user search for rings, choose/confirm a ring, sync now, cancel, forget the ring,
 * see live progress/result/wording from Swift (`RingDiaryCore`), and view Sleep, Readiness,
 * and Activity scores. No scoring, decoding, or wording logic lives in Kotlin, and no ring
 * names, addresses, or health readings are logged.
 */
class MainActivity : Activity() {
    private enum class PendingAction {
        NONE,
        SEARCH,
        SYNC
    }

    private val engineClient: NativeEngineClient get() = RaavuSyncHost.engineClient
    private val executor = Executors.newSingleThreadExecutor()

    val loadLatch = CountDownLatch(1)

    @Volatile
    var lastScores: DayScores? = null
        private set

    @Volatile
    var lastError: EngineError? = null
        private set

    @Volatile
    var loadDurationMs: Long = -1L
        private set

    @Volatile
    var lastSyncStatus: SyncStatus? = null
        private set

    @Volatile
    var lastSyncInitError: EngineError? = null
        private set

    private var lastRenderedRevision: Long = -1L
    private var lastRenderedCandidatesKey: String = ""
    private var lastLoadedDataGeneration: Int = -1
    private var lastConfirmingPeripheralId: String? = null
    internal var activeConfirmDialog: AlertDialog? = null
        private set
    private var pendingPermissionAction: PendingAction = PendingAction.NONE
    private var updatingTestModeCheckbox: Boolean = false

    private lateinit var dayLabel: TextView
    private lateinit var statusLabel: TextView
    private lateinit var testModeSwitch: CheckBox
    private lateinit var ringStatusLabel: TextView
    private lateinit var lastSyncLabel: TextView
    private lateinit var loggingSummaryLabel: TextView
    private lateinit var searchButton: Button
    private lateinit var syncButton: Button
    private lateinit var cancelButton: Button
    private lateinit var forgetButton: Button
    private lateinit var syncProgressBar: ProgressBar
    private lateinit var syncStageLabel: TextView
    private lateinit var syncMessageLabel: TextView
    private lateinit var candidatesHeader: TextView
    private lateinit var candidatesContainer: LinearLayout
    private lateinit var sleepScore: TextView
    private lateinit var sleepInsight: TextView
    private lateinit var readinessScore: TextView
    private lateinit var readinessInsight: TextView
    private lateinit var activityScore: TextView
    private lateinit var activityInsight: TextView

    private val syncStatusListener: (SyncStatus) -> Unit = { status ->
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                renderSyncStatus(status)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        dayLabel = findViewById(R.id.day_label)
        statusLabel = findViewById(R.id.engine_status)
        testModeSwitch = findViewById(R.id.test_mode_switch)
        ringStatusLabel = findViewById(R.id.ring_status_label)
        lastSyncLabel = findViewById(R.id.last_sync_label)
        loggingSummaryLabel = findViewById(R.id.logging_summary_label)
        searchButton = findViewById(R.id.btn_search)
        syncButton = findViewById(R.id.btn_sync)
        cancelButton = findViewById(R.id.btn_cancel)
        forgetButton = findViewById(R.id.btn_forget)
        syncProgressBar = findViewById(R.id.sync_progress_bar)
        syncStageLabel = findViewById(R.id.sync_stage_label)
        syncMessageLabel = findViewById(R.id.sync_message_label)
        candidatesHeader = findViewById(R.id.candidates_header)
        candidatesContainer = findViewById(R.id.candidates_container)
        sleepScore = findViewById(R.id.sleep_score)
        sleepInsight = findViewById(R.id.sleep_insight)
        readinessScore = findViewById(R.id.readiness_score)
        readinessInsight = findViewById(R.id.readiness_insight)
        activityScore = findViewById(R.id.activity_score)
        activityInsight = findViewById(R.id.activity_insight)

        if (SyncModeSupport.IS_TEST_MODE_AVAILABLE) {
            testModeSwitch.text = SyncModeSupport.TEST_MODE_LABEL
            testModeSwitch.visibility = View.VISIBLE
            testModeSwitch.setOnCheckedChangeListener { _, isChecked ->
                if (!updatingTestModeCheckbox) {
                    RaavuSyncHost.setTestMode(isChecked)
                }
            }
        }

        searchButton.setOnClickListener { onSearchClicked() }
        syncButton.setOnClickListener { onSyncClicked() }
        cancelButton.setOnClickListener { onCancelClicked() }
        forgetButton.setOnClickListener { RaavuSyncHost.forgetRing() }

        val startMs = SystemClock.elapsedRealtime()
        val appCacheDir = cacheDir
        executor.execute {
            var initialSyncStatus: SyncStatus? = null
            var initSyncError: EngineError? = null
            val result = loadScoresAfterConfiguringTempDir(
                configureTempDir = { NativeEngine.configureTempDirectory(appCacheDir, overwrite = true) },
                loadScores = {
                    when (val initSync = RaavuSyncHost.ensureInitialized(applicationContext)) {
                        is EngineResult.Success -> initialSyncStatus = initSync.data
                        is EngineResult.Failure -> initSyncError = initSync.error
                    }
                    val syncStatus = initialSyncStatus
                    if (syncStatus != null && syncStatus.hasData) {
                        engineClient.dayScores(
                            RaavuSyncHost.syncDatabasePath(applicationContext),
                            "",
                            TimeZone.getDefault().id
                        )
                    } else {
                        when (val launchDb = SampleDataSupport.prepareLaunchDatabase(applicationContext, engineClient)) {
                            is EngineResult.Success -> engineClient.dayScores(
                                launchDb.data.path,
                                launchDb.data.dayIso,
                                TimeZone.getDefault().id
                            )
                            is EngineResult.Failure -> launchDb
                        }
                    }
                }
            )
            val elapsedMs = SystemClock.elapsedRealtime() - startMs

            runOnUiThread {
                loadDurationMs = elapsedMs
                if (!isFinishing && !isDestroyed) {
                    val syncStatus = initialSyncStatus
                    val syncErr = initSyncError
                    if (syncStatus != null) {
                        lastSyncInitError = null
                        if (shouldApplyStatus(lastRenderedRevision, syncStatus.revision)) {
                            lastLoadedDataGeneration = syncStatus.dataGeneration
                            renderSyncStatus(syncStatus)
                        }
                    } else if (syncErr != null) {
                        renderSyncInitError(syncErr)
                    }
                    renderResult(result)
                }
                loadLatch.countDown()
            }
        }
    }

    override fun onStart() {
        super.onStart()
        RaavuSyncHost.addListener(syncStatusListener)
        val current = RaavuSyncHost.latestStatus ?: lastSyncStatus
        if (shouldRestoreConfirmationDialog(current, lastRenderedRevision, activeConfirmDialog?.isShowing == true)) {
            renderConfirmationDialog(current!!)
        }
    }

    override fun onStop() {
        // Detach UI observer only; never cancel an active sync when leaving the screen.
        RaavuSyncHost.removeListener(syncStatusListener)
        dismissConfirmDialog()
        super.onStop()
    }

    override fun onDestroy() {
        dismissConfirmDialog()
        executor.shutdownNow()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_BLUETOOTH_PERMISSIONS) return
        val action = pendingPermissionAction
        pendingPermissionAction = PendingAction.NONE
        val allGranted = grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        when (action) {
            PendingAction.SEARCH -> {
                if (allGranted) {
                    RaavuSyncHost.startSearch()
                } else {
                    // Let Swift report RingWording's Bluetooth-permission message.
                    RaavuSyncHost.startSearch()
                }
            }
            PendingAction.SYNC -> {
                if (allGranted) {
                    RaavuSyncHost.startSync()
                } else {
                    RaavuSyncHost.startSync()
                }
            }
            PendingAction.NONE -> RaavuSyncHost.refreshStatus()
        }
    }

    internal companion object {
        private const val REQ_BLUETOOTH_PERMISSIONS = 4101

        fun loadScoresAfterConfiguringTempDir(
            configureTempDir: () -> EngineError?,
            loadScores: () -> EngineResult<DayScores>
        ): EngineResult<DayScores> {
            val tempDirError = configureTempDir()
            if (tempDirError != null) {
                return EngineResult.Failure(tempDirError)
            }
            return loadScores()
        }

        fun shouldApplyStatus(lastRenderedRevision: Long, incomingRevision: Long): Boolean =
            incomingRevision > lastRenderedRevision

        fun shouldRestoreConfirmationDialog(
            status: SyncStatus?,
            lastRenderedRevision: Long,
            isDialogShowing: Boolean
        ): Boolean =
            status != null &&
                status.revision == lastRenderedRevision &&
                status.confirmingPeripheralId != null &&
                !isDialogShowing

        fun formatSyncInitError(error: EngineError): String =
            "${error.code}: ${error.message}"
    }

    private fun onSearchClicked() {
        val status = lastSyncStatus
        if (status != null && (status.isFinding || status.isSyncing)) return
        if (status?.pretendRingEnabled == true || RaavuSyncHost.hasBluetoothPermissions(this)) {
            RaavuSyncHost.startSearch()
        } else {
            pendingPermissionAction = PendingAction.SEARCH
            requestPermissions(
                arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT),
                REQ_BLUETOOTH_PERMISSIONS
            )
        }
    }

    private fun onSyncClicked() {
        val status = lastSyncStatus
        if (status != null && (status.isSyncing || status.isFinding)) return
        if (status?.pretendRingEnabled == true || RaavuSyncHost.hasBluetoothPermissions(this)) {
            RaavuSyncHost.startSync()
        } else {
            pendingPermissionAction = PendingAction.SYNC
            requestPermissions(
                arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT),
                REQ_BLUETOOTH_PERMISSIONS
            )
        }
    }

    private fun onCancelClicked() {
        val status = lastSyncStatus
        if (status?.confirmingPeripheralId != null) {
            RaavuSyncHost.cancelChoosing()
        } else {
            RaavuSyncHost.cancelSync()
        }
    }

    private fun renderSyncInitError(error: EngineError) {
        lastSyncInitError = error
        searchButton.isEnabled = false
        syncButton.isEnabled = false
        cancelButton.isEnabled = false
        forgetButton.isEnabled = false
        syncProgressBar.visibility = View.GONE
        syncStageLabel.visibility = View.GONE
        syncMessageLabel.visibility = View.VISIBLE
        syncMessageLabel.text = formatSyncInitError(error)
    }

    private fun renderSyncStatus(status: SyncStatus) {
        if (!shouldApplyStatus(lastRenderedRevision, status.revision)) {
            return
        }
        lastRenderedRevision = status.revision
        lastSyncInitError = null
        lastSyncStatus = status

        if (SyncModeSupport.IS_TEST_MODE_AVAILABLE && testModeSwitch.isChecked != status.pretendRingEnabled) {
            updatingTestModeCheckbox = true
            testModeSwitch.isChecked = status.pretendRingEnabled
            updatingTestModeCheckbox = false
        }

        val busy = status.isFinding || status.isSyncing
        searchButton.isEnabled = !busy
        syncButton.isEnabled = !busy && status.hasRing
        cancelButton.isEnabled = busy || status.confirmingPeripheralId != null
        forgetButton.isEnabled = !busy && status.hasRing

        ringStatusLabel.text = if (status.hasRing) {
            val base = status.ringName?.takeIf { it.isNotBlank() } ?: getString(R.string.ring_section_title)
            if (status.pairedToThisPhone) {
                base + getString(R.string.ring_paired_suffix)
            } else {
                base
            }
        } else {
            getString(R.string.ring_none_chosen)
        }

        val lastSync = status.lastSync
        if (lastSync != null) {
            lastSyncLabel.visibility = View.VISIBLE
            lastSyncLabel.text = if (lastSync.battery != null) {
                getString(R.string.last_sync_summary_with_battery, lastSync.rows, lastSync.battery)
            } else {
                getString(R.string.last_sync_summary_no_battery, lastSync.rows)
            }
        } else {
            lastSyncLabel.visibility = View.GONE
        }

        if (!status.loggingSummary.isNullOrBlank()) {
            loggingSummaryLabel.visibility = View.VISIBLE
            loggingSummaryLabel.text = status.loggingSummary
        } else {
            loggingSummaryLabel.visibility = View.GONE
        }

        if (busy) {
            syncProgressBar.visibility = View.VISIBLE
            val fraction = status.syncFraction
            if (fraction != null) {
                syncProgressBar.isIndeterminate = false
                syncProgressBar.progress = (fraction.coerceIn(0.0, 1.0) * 100.0).roundToInt()
            } else {
                syncProgressBar.isIndeterminate = true
            }
            val stageText = status.syncStageLabel
                ?: status.connectingMessage
                ?: if (status.isFinding) getString(R.string.btn_search_rings) else ""
            if (stageText.isNotBlank()) {
                syncStageLabel.visibility = View.VISIBLE
                syncStageLabel.text = stageText
            } else {
                syncStageLabel.visibility = View.GONE
            }
        } else {
            syncProgressBar.visibility = View.GONE
            syncStageLabel.visibility = View.GONE
        }

        val msgParts = listOfNotNull(
            status.syncProblemText?.takeIf { it.isNotBlank() },
            status.choiceMessage?.takeIf { it.isNotBlank() },
            status.message?.takeIf { it.isNotBlank() },
            status.nothingFoundText?.takeIf { it.isNotBlank() }
        ).distinct()
        if (msgParts.isNotEmpty()) {
            syncMessageLabel.visibility = View.VISIBLE
            syncMessageLabel.text = msgParts.joinToString("\n")
        } else {
            syncMessageLabel.visibility = View.GONE
        }

        renderCandidates(status.candidates, status.tapYourRingText, busy)
        renderConfirmationDialog(status)

        if (status.hasData && status.dataGeneration != lastLoadedDataGeneration) {
            lastLoadedDataGeneration = status.dataGeneration
            reloadSyncedScores()
        }
    }

    private fun renderCandidates(candidates: List<SyncCandidate>, headerText: String, busy: Boolean) {
        val key = buildString {
            append(busy)
            for (c in candidates) {
                append('|').append(c.peripheralId).append(':').append(c.displayName)
                    .append(':').append(c.subtitle.orEmpty()).append(':').append(c.mustBeAlone)
            }
        }
        if (key == lastRenderedCandidatesKey) return
        lastRenderedCandidatesKey = key

        candidatesContainer.removeAllViews()
        if (candidates.isEmpty()) {
            candidatesHeader.visibility = View.GONE
            return
        }

        candidatesHeader.visibility = View.VISIBLE
        candidatesHeader.text = headerText
        for (candidate in candidates) {
            val button = Button(this).apply {
                isAllCaps = false
                text = if (!candidate.subtitle.isNullOrBlank()) {
                    "${candidate.displayName}\n${candidate.subtitle}"
                } else {
                    candidate.displayName
                }
                tag = candidate.peripheralId
                isEnabled = !busy && !candidate.mustBeAlone
                setOnClickListener {
                    RaavuSyncHost.chooseRing(candidate.peripheralId, confirmed = false)
                }
            }
            candidatesContainer.addView(button)
        }
    }

    private fun renderConfirmationDialog(status: SyncStatus) {
        val confirmId = status.confirmingPeripheralId
        if (confirmId == null) {
            lastConfirmingPeripheralId = null
            dismissConfirmDialog()
            return
        }
        if (confirmId == lastConfirmingPeripheralId && activeConfirmDialog?.isShowing == true) {
            return
        }
        dismissConfirmDialog()
        lastConfirmingPeripheralId = confirmId
        val title = status.confirmTitle ?: getString(R.string.ring_section_title)
        val body = status.confirmMessage ?: ""
        val positive = status.confirmActionLabel ?: getString(android.R.string.ok)
        activeConfirmDialog = AlertDialog.Builder(this)
            .setTitle(title)
            .setMessage(body)
            .setPositiveButton(positive) { _, _ ->
                lastConfirmingPeripheralId = null
                RaavuSyncHost.chooseRing(confirmId, confirmed = true)
            }
            .setNegativeButton(getString(R.string.btn_cancel)) { _, _ ->
                lastConfirmingPeripheralId = null
                RaavuSyncHost.cancelChoosing()
            }
            .setOnCancelListener {
                lastConfirmingPeripheralId = null
                RaavuSyncHost.cancelChoosing()
            }
            .show()
    }

    private fun dismissConfirmDialog() {
        try {
            activeConfirmDialog?.dismiss()
        } catch (_: Exception) {
        }
        activeConfirmDialog = null
    }

    private fun reloadSyncedScores() {
        val dbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
        val tzId = TimeZone.getDefault().id
        executor.execute {
            val result = engineClient.dayScores(dbPath, "", tzId)
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    renderResult(result)
                }
            }
        }
    }

    private fun renderResult(result: EngineResult<DayScores>) {
        when (result) {
            is EngineResult.Success -> {
                val scores = result.data
                lastScores = scores
                lastError = null
                dayLabel.text = scores.day
                sleepScore.text = formatScore(scores.sleep)
                sleepInsight.text = scores.sleepInsight
                readinessScore.text = formatScore(scores.readiness)
                readinessInsight.text = scores.readinessInsight
                activityScore.text = formatScore(scores.activity)
                activityInsight.text = scores.activityInsight
                statusLabel.text = if (scores.hasData) {
                    "SQLite ${scores.sqliteVersion}"
                } else {
                    getString(R.string.status_no_data)
                }
            }
            is EngineResult.Failure -> {
                lastScores = null
                lastError = result.error
                statusLabel.text = "${result.error.code}: ${result.error.message}"
            }
        }
    }

    private fun formatScore(score: Int?): String =
        score?.toString() ?: getString(R.string.score_placeholder)
}
