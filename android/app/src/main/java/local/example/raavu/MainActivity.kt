package local.example.raavu

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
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
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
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

    private data class TodayLoadParams(
        val requestId: Long,
        val dbPath: String,
        val dayIso: String,
        val timeZoneId: String,
        val nowUnixSeconds: Long,
        val momentNowUnixSeconds: Long,
        val heldNeedMinutes: Int?,
        val use24HourClock: Boolean,
        val useImperialUnits: Boolean,
        val alwaysOpen: Boolean
    )

    private val engineClient: NativeEngineClient get() = RaavuSyncHost.engineClient
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-today-worker").apply { isDaemon = true }
    }
    private val coordinator = TodayPageCoordinator()
    private val reloadLock = Any()
    private var reloadRunning: Boolean = false
    private var pendingReload: TodayLoadParams? = null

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
    private var todayLoadErrorState by mutableStateOf<EngineError?>(null)
    private var isRefreshingToday by mutableStateOf(false)
    private var pendingDaySwitch by mutableStateOf(false)
    private var nightNumbersDay by mutableStateOf<String?>(null)
    private var morningOpen by mutableStateOf(false)
    private var syncStatusState by mutableStateOf<SyncStatus?>(null)
    private var syncInitErrorState by mutableStateOf<EngineError?>(null)

    /**
     * Explicit day asked for by the user, or `null` when following "Today" (Point 2 & 3).
     * Never saved as a date when on Today, so an overnight restart opens on the new day.
     */
    private var requestedDayIso: String? by mutableStateOf(null)
    private var activeDbPath: String = ""
    private var sampleClockUnixSeconds: Long? = null
    private var momentNowUnixSeconds: Long = 0L
    private var heldNeedDayIso: String? = null
    private var heldNeedMinutes: Int? = null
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

        val tzIdOnCreate = TodayTestOverrides.currentTimeZoneId()
        val nowOnCreate = TodayTestOverrides.currentUnixSeconds()
        val wallTodayOnCreate = wallDayIso(tzIdOnCreate, nowOnCreate)

        if (savedInstanceState != null) {
            val savedTab = savedInstanceState.getString(STATE_TAB)
            selectedTab = AppTab.visibleInPart3a.firstOrNull { it.name == savedTab } ?: AppTab.TODAY
            val savedToday = savedInstanceState.getString(STATE_SAVED_TODAY)
            if (savedToday != null && savedToday != wallTodayOnCreate) {
                // App was restored on a new calendar day (overnight): open on the new Today with
                // night numbers and morning scores closed (Point 3).
                requestedDayIso = null
                nightNumbersDay = null
                morningOpen = false
            } else {
                // Same day (e.g., rotation / configuration change): preserve day and open states.
                requestedDayIso = savedInstanceState.getString(STATE_REQUESTED_DAY)?.takeIf { it.isNotBlank() }
                nightNumbersDay = savedInstanceState.getString(STATE_NIGHT_NUMBERS_DAY)
                morningOpen = savedInstanceState.getBoolean(STATE_MORNING_OPEN, false)
            }
        } else {
            requestedDayIso = TodayTestOverrides.initialDayOverride?.takeIf { it.isNotBlank() }
        }

        momentNowUnixSeconds = nowOnCreate
        heldNeedDayIso = null
        heldNeedMinutes = null
        lastObservedTimeZoneId = tzIdOnCreate

        setContent {
            val isLoadingDifferentDay = pendingDaySwitch && todaySnapshotState != null
            RaavuApp(
                selectedTab = selectedTab,
                onSelectTab = { tab ->
                    val returningToToday = (tab == AppTab.TODAY && selectedTab != AppTab.TODAY)
                    selectedTab = tab
                    if (returningToToday) {
                        // Returning from Ring to Today re-reads the moment & sleep need (Point 4 / C3).
                        holdMoment(reload = true)
                    }
                },
                todaySnapshot = todaySnapshotState,
                todayLoadError = todayLoadErrorState,
                isRefreshingToday = isRefreshingToday,
                isLoadingDifferentDay = isLoadingDifferentDay,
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
        val initialRequestedDay = requestedDayIso ?: ""
        val use24h = resolveUse24HourClock()
        val useImperial = resolveUseImperialUnits()
        val alwaysOpen = TodayTestOverrides.alwaysOpenCards

        worker.execute {
            var initialSyncStatus: SyncStatus? = null
            var initSyncError: EngineError? = null
            var resolvedSampleClock: Long? = null

            val initialResult: EngineResult<TodayPageSnapshot> = runAfterConfiguringTempDir(
                configureTempDir = { NativeEngine.configureTempDirectory(appCacheDir, overwrite = true) },
                load = {
                    when (val initSync = RaavuSyncHost.ensureInitialized(applicationContext)) {
                        is EngineResult.Success -> initialSyncStatus = initSync.data
                        is EngineResult.Failure -> initSyncError = initSync.error
                    }

                    val resolved = resolveDatabaseAndDay(initialSyncStatus, initSyncError)
                    activeDbPath = resolved.dbPath
                    resolvedSampleClock = resolved.sampleClockUnixSeconds
                    val tzId = TodayTestOverrides.currentTimeZoneId()
                    val nowSec = effectiveNowUnixSeconds(resolvedSampleClock)
                    val initialMomentSec = if (resolvedSampleClock != null && TodayTestOverrides.overrideUnixSecondsOrNull() == null) {
                        resolvedSampleClock!!
                    } else {
                        momentNowUnixSeconds
                    }
                    val reqId = coordinator.beginRequest()
                    val res = engineClient.todayPage(
                        storageDir = filesDir.absolutePath,
                        dbPath = resolved.dbPath,
                        dayIso = initialRequestedDay,
                        timeZoneId = tzId,
                        nowUnixSeconds = nowSec,
                        momentNowUnixSeconds = initialMomentSec,
                        heldNeedMinutes = null,
                        use24HourClock = use24h,
                        useImperialUnits = useImperial,
                        alwaysOpen = alwaysOpen
                    )
                    InitialLoadPayload(reqId, initialMomentSec, res)
                }
            ).let { wrapper ->
                when (wrapper) {
                    is EngineResult.Success -> {
                        val payload = wrapper.data
                        val elapsedMs = SystemClock.elapsedRealtime() - startMs
                        runOnUiThread {
                            loadDurationMs = elapsedMs
                            if (!isFinishing && !isDestroyed) {
                                sampleClockUnixSeconds = resolvedSampleClock
                                momentNowUnixSeconds = payload.momentUnixSeconds
                                if (initialSyncStatus != null) {
                                    syncInitErrorState = null
                                    lastSyncInitError = null
                                    if (shouldApplyStatus(lastRenderedRevision, initialSyncStatus!!.revision)) {
                                        lastLoadedDataGeneration = initialSyncStatus!!.dataGeneration
                                        lastTodaySyncFingerprint = syncUiFingerprint(initialSyncStatus!!)
                                        applySyncStatus(initialSyncStatus!!, reloadTodayOnGenerationChange = false)
                                    } else {
                                        lastLoadedDataGeneration = initialSyncStatus!!.dataGeneration
                                        lastTodaySyncFingerprint = syncUiFingerprint(initialSyncStatus!!)
                                    }
                                } else if (initSyncError != null) {
                                    lastSyncInitError = initSyncError
                                    syncInitErrorState = initSyncError
                                }
                                applyTodayResult(payload.requestId, payload.result)
                                initialLoadDone = true
                                // If RaavuSyncHost advanced while initial load ran, reconcile once now.
                                val latest = RaavuSyncHost.latestStatus
                                if (latest != null && latest.revision > lastRenderedRevision) {
                                    applySyncStatus(latest, reloadTodayOnGenerationChange = true)
                                } else if (latest != null && syncUiFingerprint(latest) != lastTodaySyncFingerprint) {
                                    val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
                                    if (latest.hasData && activeDbPath != syncDbPath && TodayTestOverrides.dbPathOverride == null) {
                                        activeDbPath = syncDbPath
                                        sampleClockUnixSeconds = null
                                        requestedDayIso = null
                                    }
                                    lastLoadedDataGeneration = latest.dataGeneration
                                    lastTodaySyncFingerprint = syncUiFingerprint(latest)
                                    enqueueTodayReload()
                                }
                            }
                            loadLatch.countDown()
                        }
                        return@execute
                    }
                    is EngineResult.Failure -> wrapper
                }
            }

            val elapsedMs = SystemClock.elapsedRealtime() - startMs
            runOnUiThread {
                loadDurationMs = elapsedMs
                if (!isFinishing && !isDestroyed) {
                    val err = (initialResult as EngineResult.Failure).error
                    lastError = err
                    todayLoadErrorState = err
                }
                loadLatch.countDown()
            }
        }
    }

    private data class InitialLoadPayload(
        val requestId: Long,
        val momentUnixSeconds: Long,
        val result: EngineResult<TodayPageSnapshot>
    )

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString(STATE_TAB, selectedTab.name)
        // Save requestedDayIso ONLY when explicitly viewing an earlier day (`null` = Today, Point 3).
        outState.putString(STATE_REQUESTED_DAY, requestedDayIso)
        outState.putString(
            STATE_SAVED_TODAY,
            todaySnapshotState?.todayIso ?: wallDayIso(TodayTestOverrides.currentTimeZoneId(), effectiveNowUnixSeconds())
        )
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
     * Public refresh trigger called automatically on midnight, time-zone change, minute tick,
     * resume, or from emulator tests advancing a controlled clock.
     */
    fun onClockOrZoneChanged(forceRefreshMoment: Boolean) {
        val nowSec = effectiveNowUnixSeconds()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val tzChanged = tzId != lastObservedTimeZoneId
        val wallToday = wallDayIso(tzId, nowSec)
        val dayChanged = lastObservedDayIso.isNotEmpty() && wallToday != lastObservedDayIso

        if (forceRefreshMoment || tzChanged || dayChanged) {
            if (dayChanged || tzChanged) {
                nightNumbersDay = null
                morningOpen = false
            }
            // Note: never clobber an explicit `requestedDayIso` (earlier day); when `requestedDayIso`
            // is null ("Today"), it follows the new day automatically (Point 2 & 3).
            holdMoment(reload = true)
        } else {
            // Ordinary minute tick: keep `momentNowUnixSeconds` and `heldNeedMinutes` untouched
            // while refreshing timestamps and any new readings (Point 4 / C3).
            enqueueTodayReload()
        }
    }

    private fun holdMoment(reload: Boolean) {
        momentNowUnixSeconds = effectiveNowUnixSeconds()
        heldNeedDayIso = null
        heldNeedMinutes = null
        lastObservedTimeZoneId = TodayTestOverrides.currentTimeZoneId()
        if (reload) {
            enqueueTodayReload()
        }
    }

    internal companion object {
        private const val REQ_BLUETOOTH_PERMISSIONS = 4101
        private const val STATE_TAB = "raavu.tab"
        private const val STATE_REQUESTED_DAY = "raavu.requestedDay"
        private const val STATE_SAVED_TODAY = "raavu.savedToday"
        private const val STATE_NIGHT_NUMBERS_DAY = "raavu.nightNumbersDay"
        private const val STATE_MORNING_OPEN = "raavu.morningOpen"

        fun <T> runAfterConfiguringTempDir(
            configureTempDir: () -> EngineError?,
            load: () -> T
        ): EngineResult<T> {
            val tempDirError = configureTempDir()
            if (tempDirError != null) {
                return EngineResult.Failure(tempDirError)
            }
            return EngineResult.Success(load())
        }

        fun loadScoresAfterConfiguringTempDir(
            configureTempDir: () -> EngineError?,
            loadScores: () -> EngineResult<DayScores>
        ): EngineResult<DayScores> =
            when (val res = runAfterConfiguringTempDir(configureTempDir, loadScores)) {
                is EngineResult.Success -> res.data
                is EngineResult.Failure -> res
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

        fun wallDayIso(timeZoneId: String, unixSeconds: Long): String {
            val cal = Calendar.getInstance(TimeZone.getTimeZone(timeZoneId))
            cal.timeInMillis = unixSeconds * 1000L
            return String.format(
                Locale.US,
                "%04d-%02d-%02d",
                cal.get(Calendar.YEAR),
                cal.get(Calendar.MONTH) + 1,
                cal.get(Calendar.DAY_OF_MONTH)
            )
        }
    }

    private data class ResolvedLaunchDb(
        val dbPath: String,
        val sampleClockUnixSeconds: Long?
    )

    private fun resolveDatabaseAndDay(status: SyncStatus?, initError: EngineError?): ResolvedLaunchDb {
        TodayTestOverrides.dbPathOverride?.let { overridePath ->
            return ResolvedLaunchDb(dbPath = overridePath, sampleClockUnixSeconds = null)
        }
        val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
        if (initError != null) {
            return ResolvedLaunchDb(syncDbPath, null)
        }
        if (status != null && (status.hasData || status.hasRing || status.syncProblemCode != null)) {
            return ResolvedLaunchDb(syncDbPath, null)
        }
        if (TodayTestOverrides.autoSampleEnabled) {
            val launch = SampleDataSupport.prepareLaunchDatabase(applicationContext, engineClient)
            if (launch is EngineResult.Success && launch.data.isSample) {
                return ResolvedLaunchDb(launch.data.path, launch.data.sampleClockUnixSeconds)
            }
        }
        return ResolvedLaunchDb(syncDbPath, null)
    }

    private fun effectiveNowUnixSeconds(sampleClockOverride: Long? = sampleClockUnixSeconds): Long =
        TodayTestOverrides.overrideUnixSecondsOrNull()
            ?: sampleClockOverride
            ?: (System.currentTimeMillis() / 1000L)

    private fun resolveUse24HourClock(): Boolean =
        TodayTestOverrides.use24HourClockOverride ?: DateFormat.is24HourFormat(this)

    private fun resolveUseImperialUnits(): Boolean {
        TodayTestOverrides.useImperialUnitsOverride?.let { return it }
        val country = Locale.getDefault().country.uppercase(Locale.US)
        return country == "US"
    }

    /**
     * Tracks only the sync fields that actually change what Today renders (Point 7).
     * While `hasData` is true, `syncStageLabel` ticks are NOT shown on Today, so progress callbacks
     * only trigger a Today read when `dataGeneration` advances (e.g. `showsTodayEarly` or sync end)
     * or when `isSyncing` / `syncProblemCode` / `lastSync` changes.
     */
    private fun syncUiFingerprint(status: SyncStatus): String =
        listOf(
            status.dataGeneration,
            status.hasData,
            status.hasRing,
            status.isSyncing,
            status.syncProblemCode ?: "",
            if (!status.hasData && status.isSyncing) (status.syncStageLabel ?: "") else "",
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
                sampleClockUnixSeconds = null
                requestedDayIso = null
            }
            lastLoadedDataGeneration = status.dataGeneration
            lastTodaySyncFingerprint = fingerprint
            enqueueTodayReload()
        }
    }

    /**
     * Coalesces pending Today reads into a single pending slot (Point 7) while advancing the
     * monotonic `coordinator` request ID immediately so superseded in-flight reads are dropped as
     * soon as a newer request exists (Point 2 / C4).
     */
    private fun enqueueTodayReload() {
        val dbPath = activeDbPath.ifBlank { RaavuSyncHost.syncDatabasePath(applicationContext) }
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val nowSec = effectiveNowUnixSeconds()
        if (momentNowUnixSeconds <= 0L) {
            momentNowUnixSeconds = nowSec
        }
        val params = TodayLoadParams(
            requestId = coordinator.beginRequest(),
            dbPath = dbPath,
            dayIso = requestedDayIso ?: "",
            timeZoneId = tzId,
            nowUnixSeconds = nowSec,
            momentNowUnixSeconds = momentNowUnixSeconds,
            heldNeedMinutes = heldNeedMinutes,
            use24HourClock = resolveUse24HourClock(),
            useImperialUnits = resolveUseImperialUnits(),
            alwaysOpen = TodayTestOverrides.alwaysOpenCards
        )

        val shouldStartWorker: Boolean
        synchronized(reloadLock) {
            pendingReload = params
            if (reloadRunning) {
                shouldStartWorker = false
            } else {
                reloadRunning = true
                shouldStartWorker = true
            }
        }
        if (shouldStartWorker) {
            worker.execute { drainReloadQueue() }
        }
    }

    private fun drainReloadQueue() {
        while (true) {
            val next: TodayLoadParams = synchronized(reloadLock) {
                val p = pendingReload
                pendingReload = null
                if (p == null) {
                    reloadRunning = false
                    return
                }
                p
            }
            val delayMs = TodayTestOverrides.loadDelayMs
            if (delayMs > 0L) {
                try {
                    Thread.sleep(delayMs)
                } catch (_: InterruptedException) {
                }
            }
            val result = engineClient.todayPage(
                storageDir = filesDir.absolutePath,
                dbPath = next.dbPath,
                dayIso = next.dayIso,
                timeZoneId = next.timeZoneId,
                nowUnixSeconds = next.nowUnixSeconds,
                momentNowUnixSeconds = next.momentNowUnixSeconds,
                heldNeedMinutes = next.heldNeedMinutes,
                use24HourClock = next.use24HourClock,
                useImperialUnits = next.useImperialUnits,
                alwaysOpen = next.alwaysOpen
            )
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    applyTodayResult(next.requestId, result)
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
                pendingDaySwitch = false
                todayLoadErrorState = null
                todaySnapshotState = snap
                lastTodaySnapshot = snap
                lastError = null
                if (snap.emptyState == null) {
                    lastScores = snap.toDayScores()
                }
                // Capture the held sleep need once per appearance/day (Point 4 / C3).
                if (heldNeedDayIso != snap.todayIso) {
                    heldNeedDayIso = snap.todayIso
                    heldNeedMinutes = snap.momentSleepNeedMinutes
                }
                // If Swift fell back via DayNavigation.selection (e.g., requested day was in the future
                // or absent from availableDays), reconcile requestedDayIso cleanly (Point 3).
                if (requestedDayIso != null && snap.selectedIso != requestedDayIso) {
                    requestedDayIso = if (snap.isToday) null else snap.selectedIso
                }
                val prevDay = lastObservedDayIso
                val prevMoment = lastObservedMoment
                lastObservedDayIso = snap.todayIso
                lastObservedMoment = snap.moment
                if (prevDay.isNotEmpty() && prevDay != snap.todayIso) {
                    nightNumbersDay = null
                    morningOpen = false
                } else if (prevMoment != null && prevMoment != snap.moment) {
                    morningOpen = false
                }
            }
            is EngineResult.Failure -> {
                if (!coordinator.shouldApplyError(requestId)) return
                pendingDaySwitch = false
                lastError = result.error
                if (todaySnapshotState == null) {
                    todayLoadErrorState = result.error
                }
            }
        }
    }

    private fun selectDay(dayIso: String) {
        val snap = todaySnapshotState
        val normalized = if (dayIso.isBlank() || (snap != null && dayIso == snap.todayIso)) null else dayIso
        val targetIso = normalized ?: snap?.todayIso
        if (snap != null && targetIso != null && targetIso != snap.selectedIso) {
            pendingDaySwitch = true
        }
        requestedDayIso = normalized
        morningOpen = false
        holdMoment(reload = true)
    }

    private fun moveDay(delta: Int) {
        val snap = todaySnapshotState ?: return
        val days = snap.availableDays
        // Navigate from the requested day (not the last displayed day) so rapid swipes step cleanly (Point 2 / C4).
        val anchorIso = requestedDayIso ?: snap.selectedIso
        val idx = days.indexOfFirst { it.iso == anchorIso }
        if (idx < 0) return
        val targetIdx = idx + delta
        if (targetIdx !in days.indices) return
        selectDay(days[targetIdx].iso)
    }

    private fun toggleCardFold(cardKey: String) {
        // Flip the slot immediately on the UI thread with zero DB read (Point 7), then persist off-thread.
        val current = todaySnapshotState
        if (current != null) {
            val target = current.slots.firstOrNull { it.key == cardKey }
            if (target != null && target.foldable) {
                val updated = current.copy(
                    slots = current.slots.map { s ->
                        if (s.key == cardKey) s.copy(isOpen = !s.isOpen) else s
                    }
                )
                todaySnapshotState = updated
                lastTodaySnapshot = updated
            }
        }
        val storageDir = filesDir.absolutePath
        worker.execute {
            val toggled = engineClient.toggleCardFold(storageDir, cardKey)
            if (toggled is EngineResult.Failure) {
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) {
                        enqueueTodayReload()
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
        // Pull-to-refresh re-reads the moment & current readings without altering `requestedDayIso` (Point 2).
        holdMoment(reload = true)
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
