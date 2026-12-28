package local.example.raavu

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.text.format.DateFormat
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.DayScores
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.NativeEngineClient
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayPageSnapshot
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.ui.AppTab
import local.example.raavu.ui.RaavuApp
import local.example.raavu.ui.TodayPageCoordinator
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

/**
 * Main Android entry point hosting Raavu's Jetpack Compose tabs (Today and Ring in Part 3a; Trends
 * joins in Part 3b). All scoring, decoding, wording, card order, fold state, and sync logic run in
 * the shared Swift engine (`android/engine` + `ios/RingKit` + `ios/RingDiaryCore`) off the main
 * thread; Kotlin lays out values and drives Android lifecycle, permissions, and broadcasts.
 */
class MainActivity : ComponentActivity() {
    private enum class PendingAction {
        NONE,
        SEARCH,
        SYNC
    }

    private val engineClient: NativeEngineClient get() = RaavuSyncHost.engineClient
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-today-worker").apply { isDaemon = true }
    }
    private val coordinator = TodayPageCoordinator()

    val loadLatch = CountDownLatch(1)

    @Volatile
    var lastScores: DayScores? = null
        private set

    @Volatile
    var lastTodaySnapshot: TodayPageSnapshot? = null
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

    private var selectedTab by mutableStateOf(AppTab.TODAY)
    private var todaySnapshotState by mutableStateOf<TodayPageSnapshot?>(null)
    private var isRefreshingToday by mutableStateOf(false)
    private var nightNumbersDay by mutableStateOf<String?>(null)
    private var morningOpen by mutableStateOf(false)
    private var syncStatusState by mutableStateOf<SyncStatus?>(null)
    private var syncInitErrorState by mutableStateOf<EngineError?>(null)

    private var selectedDayIso: String = ""
    private var activeDbPath: String = ""
    private var momentNowUnixSeconds: Long = 0L
    private var lastRenderedRevision: Long = -1L
    private var lastLoadedDataGeneration: Int = -1
    private var lastTodaySyncFingerprint: String = ""
    private var initialLoadDone: Boolean = false
    private var lastObservedTimeZoneId: String = ""
    private var lastObservedDayIso: String = ""
    private var lastObservedMoment: String? = null
    private var pendingPermissionAction: PendingAction = PendingAction.NONE
    private var clockReceiverRegistered: Boolean = false
    private var wentToBackground: Boolean = false

    private val syncStatusListener: (SyncStatus) -> Unit = { status ->
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                applySyncStatus(status)
            }
        }
    }

    private val clockAndZoneReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            when (action) {
                Intent.ACTION_DATE_CHANGED,
                Intent.ACTION_TIMEZONE_CHANGED,
                Intent.ACTION_TIME_CHANGED -> {
                    onClockOrZoneChanged(forceRefreshMoment = true)
                }
                Intent.ACTION_TIME_TICK -> {
                    onClockOrZoneChanged(forceRefreshMoment = false)
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        if (savedInstanceState != null) {
            val savedTab = savedInstanceState.getString(STATE_TAB)
            selectedTab = AppTab.visibleInPart3a.firstOrNull { it.name == savedTab } ?: AppTab.TODAY
            selectedDayIso = savedInstanceState.getString(STATE_SELECTED_DAY, "")
            nightNumbersDay = savedInstanceState.getString(STATE_NIGHT_NUMBERS_DAY)
            morningOpen = savedInstanceState.getBoolean(STATE_MORNING_OPEN, false)
        } else {
            selectedDayIso = TodayTestOverrides.initialDayOverride ?: ""
        }

        momentNowUnixSeconds = TodayTestOverrides.currentUnixSeconds()
        lastObservedTimeZoneId = TodayTestOverrides.currentTimeZoneId()

        setContent {
            RaavuApp(
                selectedTab = selectedTab,
                onSelectTab = { tab -> selectedTab = tab },
                todaySnapshot = todaySnapshotState,
                isRefreshingToday = isRefreshingToday,
                nightNumbersDay = nightNumbersDay,
                onSetNightNumbersDay = { nightNumbersDay = it },
                morningOpen = morningOpen,
                onSetMorningOpen = { morningOpen = it },
                onRefreshToday = { onPullToRefreshToday() },
                onSelectDay = { dayIso -> selectDay(dayIso) },
                onMoveDay = { delta -> moveDay(delta) },
                onToggleCardFold = { key -> toggleCardFold(key) },
                syncStatus = syncStatusState,
                syncInitError = syncInitErrorState,
                onSetTestMode = { enabled -> RaavuSyncHost.setTestMode(enabled) },
                onSearch = { onSearchClicked() },
                onSync = { onSyncClicked() },
                onCancel = { onCancelClicked() },
                onForget = { RaavuSyncHost.forgetRing() },
                onChooseCandidate = { id, confirmed -> RaavuSyncHost.chooseRing(id, confirmed) },
                onCancelChoosing = { RaavuSyncHost.cancelChoosing() },
                forceDarkOverride = TodayTestOverrides.forceDarkTheme
            )
        }

        val startMs = SystemClock.elapsedRealtime()
        val appCacheDir = cacheDir
        worker.execute {
            var initialSyncStatus: SyncStatus? = null
            var initSyncError: EngineError? = null

            val tempErr = NativeEngine.configureTempDirectory(appCacheDir, overwrite = true)
            if (tempErr != null) {
                runOnUiThread {
                    loadDurationMs = SystemClock.elapsedRealtime() - startMs
                    lastError = tempErr
                    loadLatch.countDown()
                }
                return@execute
            }

            when (val initSync = RaavuSyncHost.ensureInitialized(applicationContext)) {
                is EngineResult.Success -> initialSyncStatus = initSync.data
                is EngineResult.Failure -> initSyncError = initSync.error
            }

            val resolved = resolveDatabaseAndDay(initialSyncStatus, initSyncError)
            activeDbPath = resolved.dbPath
            val initialDay = selectedDayIso.ifBlank { resolved.defaultDayIso }
            val tzId = TodayTestOverrides.currentTimeZoneId()
            val nowSec = TodayTestOverrides.currentUnixSeconds()
            val reqId = coordinator.beginRequest()

            val todayResult = engineClient.todayPage(
                storageDir = filesDir.absolutePath,
                dbPath = resolved.dbPath,
                dayIso = initialDay,
                timeZoneId = tzId,
                nowUnixSeconds = nowSec,
                momentNowUnixSeconds = momentNowUnixSeconds,
                use24HourClock = resolveUse24HourClock(),
                useImperialUnits = resolveUseImperialUnits(),
                alwaysOpen = TodayTestOverrides.alwaysOpenCards
            )

            // Keep Part 1/2 `lastScores` populated for instrumentation contracts without extra I/O in Release.
            val scoresResult = if (todayResult is EngineResult.Success && todayResult.data.emptyState == null) {
                engineClient.dayScores(resolved.dbPath, todayResult.data.selectedIso, tzId)
            } else if (resolved.loadScoresFallback) {
                engineClient.dayScores(resolved.dbPath, initialDay, tzId)
            } else {
                null
            }

            val elapsedMs = SystemClock.elapsedRealtime() - startMs
            runOnUiThread {
                loadDurationMs = elapsedMs
                if (!isFinishing && !isDestroyed) {
                    if (selectedDayIso.isBlank() && resolved.defaultDayIso.isNotBlank()) {
                        selectedDayIso = resolved.defaultDayIso
                    }
                    if (initialSyncStatus != null) {
                        syncInitErrorState = null
                        lastSyncInitError = null
                        if (shouldApplyStatus(lastRenderedRevision, initialSyncStatus.revision)) {
                            lastLoadedDataGeneration = initialSyncStatus.dataGeneration
                            lastTodaySyncFingerprint = syncUiFingerprint(initialSyncStatus)
                            applySyncStatus(initialSyncStatus, reloadTodayOnGenerationChange = false)
                        } else {
                            lastLoadedDataGeneration = initialSyncStatus.dataGeneration
                            lastTodaySyncFingerprint = syncUiFingerprint(initialSyncStatus)
                        }
                    } else if (initSyncError != null) {
                        lastSyncInitError = initSyncError
                        syncInitErrorState = initSyncError
                    }
                    if (scoresResult is EngineResult.Success) {
                        lastScores = scoresResult.data
                    }
                    applyTodayResult(reqId, todayResult)
                    initialLoadDone = true
                    // If RaavuSyncHost advanced while initial load ran, reconcile once now.
                    val latest = RaavuSyncHost.latestStatus
                    if (latest != null && latest.revision > lastRenderedRevision) {
                        applySyncStatus(latest, reloadTodayOnGenerationChange = true)
                    } else if (latest != null && syncUiFingerprint(latest) != lastTodaySyncFingerprint) {
                        val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
                        if (latest.hasData && activeDbPath != syncDbPath && TodayTestOverrides.dbPathOverride == null) {
                            activeDbPath = syncDbPath
                            selectedDayIso = ""
                        }
                        lastLoadedDataGeneration = latest.dataGeneration
                        lastTodaySyncFingerprint = syncUiFingerprint(latest)
                        reloadTodayPage(explicitDayIso = selectedDayIso, updateMomentClock = false)
                    }
                }
                loadLatch.countDown()
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString(STATE_TAB, selectedTab.name)
        outState.putString(STATE_SELECTED_DAY, selectedDayIso)
        outState.putString(STATE_NIGHT_NUMBERS_DAY, nightNumbersDay)
        outState.putBoolean(STATE_MORNING_OPEN, morningOpen)
    }

    override fun onStart() {
        super.onStart()
        RaavuSyncHost.addListener(syncStatusListener)
        registerClockReceiver()
        if (wentToBackground) {
            wentToBackground = false
            // Leaving the app resets "Show today's numbers" and folded morning scores (mirrors TodayView.swift).
            nightNumbersDay = null
            morningOpen = false
            onClockOrZoneChanged(forceRefreshMoment = true)
        }
    }

    override fun onStop() {
        wentToBackground = true
        unregisterClockReceiver()
        // Detach UI observer only; never cancel an active sync when leaving the screen.
        RaavuSyncHost.removeListener(syncStatusListener)
        super.onStop()
    }

    override fun onDestroy() {
        unregisterClockReceiver()
        worker.shutdownNow()
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray
    ) {
        @Suppress("DEPRECATION")
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_BLUETOOTH_PERMISSIONS) return
        val action = pendingPermissionAction
        pendingPermissionAction = PendingAction.NONE
        when (action) {
            PendingAction.SEARCH -> RaavuSyncHost.startSearch()
            PendingAction.SYNC -> RaavuSyncHost.startSync()
            PendingAction.NONE -> RaavuSyncHost.refreshStatus()
        }
    }

    /**
     * Public refresh trigger called automatically on midnight, time-zone change, resume, or from
     * emulator tests advancing a controlled clock.
     */
    fun onClockOrZoneChanged(forceRefreshMoment: Boolean) {
        val nowSec = TodayTestOverrides.currentUnixSeconds()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val tzChanged = tzId != lastObservedTimeZoneId
        if (forceRefreshMoment || tzChanged) {
            momentNowUnixSeconds = nowSec
            lastObservedTimeZoneId = tzId
        }
        // If the user was looking at "today" before midnight/tz change, follow the new today automatically.
        val snap = todaySnapshotState
        val wasFollowingToday = snap == null || snap.isToday || selectedDayIso.isBlank()
        if ((tzChanged || forceRefreshMoment) && wasFollowingToday) {
            selectedDayIso = ""
        }
        reloadTodayPage(
            explicitDayIso = if (wasFollowingToday) "" else selectedDayIso,
            updateMomentClock = forceRefreshMoment || tzChanged
        )
    }

    internal companion object {
        private const val REQ_BLUETOOTH_PERMISSIONS = 4101
        private const val STATE_TAB = "raavu.tab"
        private const val STATE_SELECTED_DAY = "raavu.selectedDay"
        private const val STATE_NIGHT_NUMBERS_DAY = "raavu.nightNumbersDay"
        private const val STATE_MORNING_OPEN = "raavu.morningOpen"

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

    private data class ResolvedLaunchDb(
        val dbPath: String,
        val defaultDayIso: String,
        val loadScoresFallback: Boolean
    )

    private fun resolveDatabaseAndDay(status: SyncStatus?, initError: EngineError?): ResolvedLaunchDb {
        TodayTestOverrides.dbPathOverride?.let { overridePath ->
            return ResolvedLaunchDb(
                dbPath = overridePath,
                defaultDayIso = TodayTestOverrides.initialDayOverride ?: "",
                loadScoresFallback = false
            )
        }
        val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
        if (initError != null) {
            return ResolvedLaunchDb(syncDbPath, "", false)
        }
        if (status != null && (status.hasData || status.hasRing || status.syncProblemCode != null)) {
            return ResolvedLaunchDb(syncDbPath, "", false)
        }
        if (TodayTestOverrides.autoSampleEnabled) {
            val launch = SampleDataSupport.prepareLaunchDatabase(applicationContext, engineClient)
            if (launch is EngineResult.Success && launch.data.isSample) {
                return ResolvedLaunchDb(launch.data.path, launch.data.dayIso, true)
            }
        }
        return ResolvedLaunchDb(syncDbPath, "", false)
    }

    private fun resolveUse24HourClock(): Boolean =
        TodayTestOverrides.use24HourClockOverride ?: DateFormat.is24HourFormat(this)

    private fun resolveUseImperialUnits(): Boolean {
        TodayTestOverrides.useImperialUnitsOverride?.let { return it }
        val country = Locale.getDefault().country.uppercase(Locale.US)
        return country == "US"
    }

    private fun syncUiFingerprint(status: SyncStatus): String =
        listOf(
            status.dataGeneration,
            status.hasData,
            status.hasRing,
            status.isSyncing,
            status.syncProblemCode ?: "",
            status.syncStageLabel ?: "",
            status.lastSync?.atUnixSeconds?.toString() ?: "",
            status.ringName ?: ""
        ).joinToString("|")

    private fun applySyncStatus(status: SyncStatus, reloadTodayOnGenerationChange: Boolean = true) {
        if (!shouldApplyStatus(lastRenderedRevision, status.revision)) {
            return
        }
        lastRenderedRevision = status.revision
        lastSyncInitError = null
        syncInitErrorState = null
        lastSyncStatus = status
        syncStatusState = status

        if (!status.isSyncing && isRefreshingToday) {
            isRefreshingToday = false
        }

        if (!initialLoadDone || !reloadTodayOnGenerationChange) {
            return
        }

        val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
        val generationChanged = status.dataGeneration != lastLoadedDataGeneration
        val switchedToRealDb = status.hasData && activeDbPath != syncDbPath && TodayTestOverrides.dbPathOverride == null
        val fingerprint = syncUiFingerprint(status)
        val fingerprintChanged = fingerprint != lastTodaySyncFingerprint
        if (generationChanged || switchedToRealDb || fingerprintChanged) {
            if (switchedToRealDb) {
                activeDbPath = syncDbPath
                selectedDayIso = ""
            }
            lastLoadedDataGeneration = status.dataGeneration
            lastTodaySyncFingerprint = fingerprint
            reloadTodayPage(explicitDayIso = selectedDayIso, updateMomentClock = false)
        }
    }

    private fun reloadTodayPage(explicitDayIso: String, updateMomentClock: Boolean) {
        val dbPath = activeDbPath.ifBlank { RaavuSyncHost.syncDatabasePath(applicationContext) }
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val nowSec = TodayTestOverrides.currentUnixSeconds()
        if (updateMomentClock || momentNowUnixSeconds <= 0L) {
            momentNowUnixSeconds = nowSec
        }
        val momentSec = momentNowUnixSeconds
        val use24h = resolveUse24HourClock()
        val useImperial = resolveUseImperialUnits()
        val alwaysOpen = TodayTestOverrides.alwaysOpenCards
        val reqId = coordinator.beginRequest()

        worker.execute {
            val result = engineClient.todayPage(
                storageDir = filesDir.absolutePath,
                dbPath = dbPath,
                dayIso = explicitDayIso,
                timeZoneId = tzId,
                nowUnixSeconds = nowSec,
                momentNowUnixSeconds = momentSec,
                use24HourClock = use24h,
                useImperialUnits = useImperial,
                alwaysOpen = alwaysOpen
            )
            val scoresResult = if (result is EngineResult.Success && result.data.emptyState == null) {
                engineClient.dayScores(dbPath, result.data.selectedIso, tzId)
            } else {
                null
            }
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    if (scoresResult is EngineResult.Success) {
                        lastScores = scoresResult.data
                    }
                    applyTodayResult(reqId, result)
                    if (syncStatusState?.isSyncing != true) {
                        isRefreshingToday = false
                    }
                }
            }
        }
    }

    private fun applyTodayResult(requestId: Long, result: EngineResult<TodayPageSnapshot>) {
        when (result) {
            is EngineResult.Success -> {
                val snap = result.data
                if (!coordinator.shouldApply(requestId, snap)) return
                todaySnapshotState = snap
                lastTodaySnapshot = snap
                lastError = null
                val prevDay = lastObservedDayIso
                val prevMoment = lastObservedMoment
                lastObservedDayIso = snap.todayIso
                lastObservedMoment = snap.moment
                // If midnight rolled over or moment shifted on a live clock tick, hold the new moment cleanly.
                if (prevDay.isNotEmpty() && prevDay != snap.todayIso) {
                    nightNumbersDay = null
                    morningOpen = false
                } else if (prevMoment != null && prevMoment != snap.moment) {
                    morningOpen = false
                }
            }
            is EngineResult.Failure -> {
                if (!coordinator.shouldApplyError(requestId)) return
                lastError = result.error
            }
        }
    }

    private fun selectDay(dayIso: String) {
        selectedDayIso = dayIso
        morningOpen = false
        momentNowUnixSeconds = TodayTestOverrides.currentUnixSeconds()
        reloadTodayPage(explicitDayIso = dayIso, updateMomentClock = true)
    }

    private fun moveDay(delta: Int) {
        val snap = todaySnapshotState ?: return
        val days = snap.availableDays
        val idx = days.indexOfFirst { it.iso == snap.selectedIso }
        if (idx < 0) return
        val targetIdx = idx + delta
        if (targetIdx !in days.indices) return
        selectDay(days[targetIdx].iso)
    }

    private fun toggleCardFold(cardKey: String) {
        worker.execute {
            val toggled = engineClient.toggleCardFold(filesDir.absolutePath, cardKey)
            if (toggled is EngineResult.Success) {
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) {
                        reloadTodayPage(explicitDayIso = selectedDayIso, updateMomentClock = false)
                    }
                }
            }
        }
    }

    private fun onPullToRefreshToday() {
        isRefreshingToday = true
        val status = syncStatusState
        if (status?.hasRing == true && !status.isSyncing && !status.isFinding) {
            onSyncClicked()
        }
        onClockOrZoneChanged(forceRefreshMoment = true)
    }

    private fun onSearchClicked() {
        val status = syncStatusState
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
        val status = syncStatusState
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
        val status = syncStatusState
        if (status?.confirmingPeripheralId != null) {
            RaavuSyncHost.cancelChoosing()
        } else {
            RaavuSyncHost.cancelSync()
        }
    }

    private fun registerClockReceiver() {
        if (clockReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_DATE_CHANGED)
            addAction(Intent.ACTION_TIMEZONE_CHANGED)
            addAction(Intent.ACTION_TIME_CHANGED)
            addAction(Intent.ACTION_TIME_TICK)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(clockAndZoneReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(clockAndZoneReceiver, filter)
        }
        clockReceiverRegistered = true
    }

    private fun unregisterClockReceiver() {
        if (!clockReceiverRegistered) return
        try {
            unregisterReceiver(clockAndZoneReceiver)
        } catch (_: Exception) {
        }
        clockReceiverRegistered = false
    }
}
