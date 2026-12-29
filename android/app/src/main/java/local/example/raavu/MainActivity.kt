package local.example.raavu

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.text.format.DateFormat
import android.util.Base64
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import local.example.raavu.backup.BackupCrypto
import local.example.raavu.backup.BackupKeyStore
import local.example.raavu.backup.DeleteAllHost
import local.example.raavu.backup.DeviceLockPrompt
import local.example.raavu.backup.JcaBackupSealerCallbacks
import local.example.raavu.backup.RestoreFileStaging
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.BackupInspectionResult
import local.example.raavu.engine.DayScores
import local.example.raavu.engine.DeleteAllStatusInfo
import local.example.raavu.engine.EarlyPrivacyModeReader
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.FeatureItem
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.NativeEngineClient
import local.example.raavu.engine.PrivacyCoverReason
import local.example.raavu.engine.RestoreResult
import local.example.raavu.engine.RingBatteryInfo
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.SettingsSnapshot
import local.example.raavu.engine.SleepTimeChoicesInfo
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayPageSnapshot
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.engine.TrendsPageSnapshot
import local.example.raavu.ui.AppTab
import local.example.raavu.ui.FoldPersistence
import local.example.raavu.ui.PendingFoldOverlay
import local.example.raavu.ui.RaavuApp
import local.example.raavu.ui.SettingsPersistence
import local.example.raavu.ui.SleepTimesPersistence
import local.example.raavu.ui.TodayPageCoordinator
import local.example.raavu.ui.TodayStateLogic
import local.example.raavu.ui.TrendsPageCoordinator
import org.json.JSONObject
import java.util.Calendar
import java.util.GregorianCalendar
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
    internal enum class PendingAction {
        NONE,
        SEARCH,
        SYNC,
        TURN_ON_LOGGING
    }

    private data class TodayLoadParams(
        val requestId: Long,
        val dbPath: String,
        val dayIso: String,
        val timeZoneId: String,
        val nowUnixSeconds: Long,
        val momentNowUnixSeconds: Long,
        val heldNeedMinutes: Int?,
        val holdEmptyNeed: Boolean,
        val use24HourClock: Boolean,
        val useImperialUnits: Boolean,
        val alwaysOpen: Boolean,
        val localeId: String,
        val isSampleData: Boolean,
        val installedBuild: String,
        val syncingAtEnqueue: Boolean = false,
        val dataGenerationAtEnqueue: Int = -1
    )

    private data class TrendsLoadParams(
        val requestId: Long,
        val dbPath: String,
        val rangeDays: Int,
        val timeZoneId: String,
        val nowUnixSeconds: Long,
        val use24HourClock: Boolean,
        val useImperialUnits: Boolean,
        val localeId: String,
        val isSampleData: Boolean
    )

    private val engineClient: NativeEngineClient get() = RaavuSyncHost.engineClient
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-today-worker").apply { isDaemon = true }
    }
    private val backupWorker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-backup-worker").apply { isDaemon = true }
    }
    private val coordinator = TodayPageCoordinator()
    private val trendsCoordinator = TrendsPageCoordinator()
    private val foldOverlay = PendingFoldOverlay()
    private val reloadLock = Any()
    private var reloadRunning: Boolean = false
    private var pendingReload: TodayLoadParams? = null
    private var trendsReloadRunning: Boolean = false
    private var pendingTrendsReload: TrendsLoadParams? = null
    private var startupInFlight: Boolean = false

    val loadLatch = CountDownLatch(1)

    @Volatile
    var lastScores: DayScores? = null
        private set

    @Volatile
    var lastTodaySnapshot: TodayPageSnapshot? = null
        private set

    @Volatile
    var lastTrendsSnapshot: TrendsPageSnapshot? = null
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

    @Volatile
    var lastSettingsSnapshot: SettingsSnapshot? = null
        private set

    private var selectedTab by mutableStateOf(AppTab.TODAY)
    private var todaySnapshotState by mutableStateOf<TodayPageSnapshot?>(null)
    private var todayLoadErrorState by mutableStateOf<EngineError?>(null)
    private var staleReadWarningState by mutableStateOf<String?>(null)
    private var isRefreshingToday by mutableStateOf(false)
    private var trendsRangeDays by mutableStateOf(7)
    private var trendsSnapshotState by mutableStateOf<TrendsPageSnapshot?>(null)
    private var trendsLoadErrorState by mutableStateOf<EngineError?>(null)
    private var trendsStaleWarningState by mutableStateOf<String?>(null)
    private var isRefreshingTrends by mutableStateOf(false)
    private var isRefreshingRing by mutableStateOf(false)
    private var pendingDaySwitch by mutableStateOf(false)
    private var nightNumbersDay by mutableStateOf<String?>(null)
    private var morningOpen by mutableStateOf(false)
    private var syncStatusState by mutableStateOf<SyncStatus?>(null)
    private var syncInitErrorState by mutableStateOf<EngineError?>(null)
    private var lastGoodRingBattery by mutableStateOf<RingBatteryInfo?>(null)
    private var latestRingBattery by mutableStateOf<RingBatteryInfo?>(null)
    private var latestLastSyncedText by mutableStateOf<String?>(null)
    private var ringBatteryRequestSeq: Long = 0L

    // Part 4a: Setup, Settings, Privacy mode, Feature news, and Sleep times state.
    private var settingsSnapshotState by mutableStateOf<SettingsSnapshot?>(null)
    private var settingsSaveErrorState by mutableStateOf<String?>(null)
    private var settingsSaveErrorOffersReset by mutableStateOf(false)
    private var settingsSaveErrorPrivacyFailed by mutableStateOf(false)
    private var privacyRetryInFlight by mutableStateOf(false)
    private var displayedSettingsFailureSeq: Long? = null
    private var privacyModeActive by mutableStateOf(false)
    private var privacyCoverReasonState by mutableStateOf(PrivacyCoverReason.NONE)
    private var showSettingsScreen by mutableStateOf(false)
    private var showFeatureListScreen by mutableStateOf(false)
    private var showExampleMorningSheet by mutableStateOf(false)
    private var showFeatureNewsSheet by mutableStateOf(false)
    private var featureNewsItems by mutableStateOf<List<FeatureItem>>(emptyList())
    private var restoredFeatureNewsIds: List<String> = emptyList()
    private var isActivityResumed by mutableStateOf(false)
    private var showSleepTimesSheet by mutableStateOf(false)
    private var sleepTimesDayIso by mutableStateOf<String?>(null)
    private var sleepTimesPickedStartIso by mutableStateOf<String?>(null)
    private var sleepTimesPickedEndIso by mutableStateOf<String?>(null)
    private var sleepTimeChoicesState by mutableStateOf<SleepTimeChoicesInfo?>(null)
    private var sleepTimesLoading by mutableStateOf(false)
    private var sleepTimesSaving by mutableStateOf(false)
    private var sleepTimesError by mutableStateOf<String?>(null)
    private var pendingSleepTimesSaveSeq: Long = -1L
    private var settingsRequestSeq: Long = 0L
    private var sleepTimesRequestSeq: Long = 0L
    private var lastSettingsSyncRevision: Long = -1L
    private var syncChangedDuringStartup: Boolean = false
    private var featureNewsCheckedOnLaunch: Boolean = false

    // Part 4b: Your backups, Restore, and Delete all my data state.
    private var deleteAllStatusState by mutableStateOf<DeleteAllStatusInfo?>(null)
    private var showDeleteAllPage by mutableStateOf(false)
    private var isDeviceSecureState by mutableStateOf(true)
    private var backupBusy by mutableStateOf(false)
    private var backupProblem by mutableStateOf<String?>(null)
    private var backupLastTextOverride by mutableStateOf<String?>(null)
    private var restoreBusy by mutableStateOf(false)
    private var restoreResult by mutableStateOf<RestoreResult?>(null)
    private var showBackupPasswordCreate by mutableStateOf(false)
    private var backupPasswordCreateError by mutableStateOf<String?>(null)
    private var showBackupPasswordReenter by mutableStateOf(false)
    private var backupPasswordReenterError by mutableStateOf<String?>(null)
    private var showRestorePassword by mutableStateOf(false)
    private var restorePasswordError by mutableStateOf<String?>(null)
    private var pendingBackupFolderUri: String? = null
    private var pendingRestoreStaged: RestoreFileStaging.StagedFile? = null
    private var pendingRestoreInspection: BackupInspectionResult? = null
    private var wasHidingForDeleteAll: Boolean = false

    private val anyPasswordDialogOpen: Boolean
        get() = showBackupPasswordCreate || showBackupPasswordReenter || showRestorePassword

    private val backupFolderPicker = registerForActivityResult(
        ActivityResultContracts.OpenDocumentTree()
    ) { uri ->
        if (uri != null) {
            handlePickedBackupFolder(uri)
        }
    }

    private val restoreFilePicker = registerForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            handlePickedRestoreFile(uri)
        }
    }

    private val deleteAllListener: (DeleteAllStatusInfo) -> Unit = { status ->
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                applyDeleteAllStatus(status)
            }
        }
    }

    internal val currentNightNumbersDay: String? get() = nightNumbersDay
    internal val isMorningOpen: Boolean get() = morningOpen
    internal val currentHeldNeedDayIso: String? get() = heldNeedDayIso
    internal val currentHeldNeedMinutes: Int? get() = heldNeedMinutes
    internal val isSyncInitialized: Boolean get() = syncInitialized
    internal val isInitialPageLoaded: Boolean get() = initialPageLoaded
    internal val isInitialLoadDone: Boolean get() = syncInitialized && initialPageLoaded
    internal var lastAppliedIsSyncing: Boolean = false
        private set
    internal var lastAppliedDataGeneration: Int = -1
        private set
    internal fun triggerPullToRefreshForTest() = onPullToRefreshToday()
    internal fun setPendingPermissionActionForTest(actionName: String) {
        pendingPermissionAction = parsePendingPermissionAction(actionName)
    }
    internal fun pendingPermissionActionNameForTest(): String = pendingPermissionAction.name
    internal fun dispatchBluetoothPermissionResultForTest(granted: Boolean = true) {
        val result = if (granted) {
            android.content.pm.PackageManager.PERMISSION_GRANTED
        } else {
            android.content.pm.PackageManager.PERMISSION_DENIED
        }
        @Suppress("DEPRECATION")
        onRequestPermissionsResult(
            REQ_BLUETOOTH_PERMISSIONS,
            arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT),
            intArrayOf(result, result)
        )
    }

    /**
     * Explicit day asked for by the user, or `null` when following "Today" (Point 2 & 3).
     * Never saved as a date when on Today, so an overnight restart opens on the new day.
     */
    private var requestedDayIso: String? by mutableStateOf(null)
    @Volatile
    private var activeDbPath: String = ""
    @Volatile
    private var isSampleDatabase: Boolean = false
    private var sampleClockUnixSeconds: Long? = null
    private var momentNowUnixSeconds: Long = 0L
    private var heldNeedDayIso: String? = null
    private var heldNeedMinutes: Int? = null
    private var lastRenderedRevision: Long = -1L
    private var lastLoadedDataGeneration: Int = -1
    private var lastTodaySyncFingerprint: String = ""
    private var lastTrendsLoadedDataGeneration: Int = -1
    private var lastTrendsSyncFingerprint: String = ""
    private var syncInitialized: Boolean = false
    private var initialPageLoaded: Boolean = false
    private var clockChangedDuringStartup: Boolean = false
    private var pendingClockRefreshAfterStartup: Boolean = false
    private var lastObservedTimeZoneId: String = ""
    private var lastObservedDayIso: String = ""
    private var lastObservedMoment: String? = null
    private var lastSyncedStatusFormatKey: String = ""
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

    private val settingsPersistenceListener: (SettingsPersistence.Outcome) -> Unit = { outcome ->
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                val applied = applySettingsPersistenceOutcome(outcome)
                if (applied && outcome.reloadPages) {
                    if (outcome.resetHeldMoment) {
                        holdMoment(reload = true)
                    } else {
                        enqueueTodayReload()
                    }
                    if (trendsSnapshotState != null || selectedTab == AppTab.TRENDS) {
                        enqueueTrendsReload()
                    }
                }
            }
        }
    }

    private val sleepTimesPersistenceListener: (SleepTimesPersistence.Outcome) -> Unit = { outcome ->
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                applySleepTimesPersistenceOutcome(outcome)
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
        TodayTestOverrides.onBeforeRestoreStateCallback?.invoke()

        // Promise D8: Check DeleteAllMark / DeleteAllFlow synchronously BEFORE opening any
        // database, sync controller, or settings file. When `hidesApp` is true, render only
        // DeleteAllBlockingScreen and start nothing else until deletion finishes cleanly.
        isDeviceSecureState = DeviceLockPrompt.isDeviceSecure(this)
        val launchDbPath = TodayTestOverrides.dbPathOverride ?: RaavuSyncHost.syncDatabasePath(applicationContext)
        val initialDeleteStatus = DeleteAllHost.checkStatusSync(this, filesDir, launchDbPath)
        deleteAllStatusState = initialDeleteStatus
        wasHidingForDeleteAll = initialDeleteStatus.hidesApp
        DeleteAllHost.addListener(deleteAllListener)

        // Promise P2 (Frame 1) & Round 3 Point 1: SettingsPersistence is the single source of truth
        // while the process lives. Restore from savedInstanceState ONLY when its processId differs
        // from this process (real process death), then arm FLAG_SECURE and recents protection
        // BEFORE setContent.
        if (!initialDeleteStatus.hidesApp && savedInstanceState != null) {
            val savedProcessId = savedInstanceState.getString(STATE_PERSISTENCE_PROCESS_ID)
            if (savedProcessId != null && savedProcessId != SettingsPersistence.currentProcessId()) {
                SettingsPersistence.restoreAfterProcessDeath(
                    storageDir = filesDir,
                    privacyUnsettled = savedInstanceState.getBoolean(STATE_PERSISTENCE_PRIVACY_UNSETTLED, false),
                    failuresJson = savedInstanceState.getString(STATE_PERSISTENCE_FAILURES_JSON)
                )
            }
        }
        val initialPrivacy = if (initialDeleteStatus.hidesApp) {
            false
        } else {
            refreshPrivacyProtectionFromDiskAndMemory()
        }
        syncFailureStateFromPersistence()
        SettingsPersistence.addListener(settingsPersistenceListener)
        SleepTimesPersistence.addListener(sleepTimesPersistenceListener)

        val tzIdOnCreate = TodayTestOverrides.currentTimeZoneId()
        val nowOnCreate = TodayTestOverrides.currentUnixSeconds()
        val wallTodayOnCreate = wallDayIso(tzIdOnCreate, nowOnCreate)

        if (!initialDeleteStatus.hidesApp && savedInstanceState != null) {
            val savedTab = savedInstanceState.getString(STATE_TAB)
            selectedTab = AppTab.allTabs.firstOrNull { it.name == savedTab } ?: AppTab.TODAY
            trendsRangeDays = if (savedInstanceState.getInt(STATE_TRENDS_RANGE_DAYS, 7) == 30) 30 else 7
            showSettingsScreen = savedInstanceState.getBoolean(STATE_SHOW_SETTINGS, false)
            showFeatureListScreen = savedInstanceState.getBoolean(STATE_SHOW_FEATURE_LIST, false)
            showDeleteAllPage = savedInstanceState.getBoolean(STATE_SHOW_DELETE_ALL, false)
            showExampleMorningSheet = !initialPrivacy && savedInstanceState.getBoolean(STATE_SHOW_EXAMPLE_SHEET, false)
            val savedFeatureNewsIds = savedInstanceState.getStringArrayList(STATE_FEATURE_NEWS_IDS)?.toList().orEmpty()
            if (!initialPrivacy &&
                savedInstanceState.getBoolean(STATE_SHOW_FEATURE_NEWS, false) &&
                savedFeatureNewsIds.isNotEmpty()
            ) {
                restoredFeatureNewsIds = savedFeatureNewsIds
                featureNewsCheckedOnLaunch = true
            }
            pendingPermissionAction = parsePendingPermissionAction(
                savedInstanceState.getString(STATE_PENDING_PERMISSION_ACTION)
            )
            val savedToday = savedInstanceState.getString(STATE_SAVED_TODAY)
            if (savedToday != null && savedToday != wallTodayOnCreate) {
                // App was restored on a new calendar day (overnight): open on the new Today with
                // night numbers and morning scores closed (Point 3).
                requestedDayIso = null
                nightNumbersDay = null
                morningOpen = false
                momentNowUnixSeconds = nowOnCreate
                heldNeedDayIso = null
                heldNeedMinutes = null
                showSleepTimesSheet = false
                sleepTimesDayIso = null
                sleepTimesPickedStartIso = null
                sleepTimesPickedEndIso = null
                pendingSleepTimesSaveSeq = -1L
            } else {
                // Same day (e.g., rotation / configuration change): preserve day, open states,
                // held moment clock, held sleep need, and open sleep times sheet + picked times (Point 15).
                requestedDayIso = savedInstanceState.getString(STATE_REQUESTED_DAY)?.takeIf { it.isNotBlank() }
                nightNumbersDay = savedInstanceState.getString(STATE_NIGHT_NUMBERS_DAY)
                morningOpen = savedInstanceState.getBoolean(STATE_MORNING_OPEN, false)
                val savedMoment = savedInstanceState.getLong(STATE_MOMENT_NOW_SEC, 0L)
                momentNowUnixSeconds = if (savedMoment > 0L) savedMoment else nowOnCreate
                heldNeedDayIso = savedInstanceState.getString(STATE_HELD_NEED_DAY)
                heldNeedMinutes = if (savedInstanceState.getBoolean(STATE_HELD_NEED_HAS_VALUE, false)) {
                    savedInstanceState.getInt(STATE_HELD_NEED_MINUTES)
                } else {
                    null
                }
                val savedSleepDay = savedInstanceState.getString(STATE_SLEEP_TIMES_DAY)?.takeIf { it.isNotBlank() }
                val savedSleepSeq = savedInstanceState.getLong(STATE_SLEEP_TIMES_SAVE_SEQ, -1L)
                if (!initialPrivacy && savedInstanceState.getBoolean(STATE_SHOW_SLEEP_TIMES, false) && savedSleepDay != null) {
                    val completedSave = if (savedSleepSeq > 0L) {
                        SleepTimesPersistence.completedOutcomeFor(savedSleepSeq)
                    } else {
                        null
                    }
                    if (completedSave != null &&
                        completedSave.result is EngineResult.Success &&
                        completedSave.result.data.saved
                    ) {
                        // Pending save already finished while recreating; close sheet cleanly and
                        // let startup load the freshly saved sleep times (Round 2 Addition C).
                        showSleepTimesSheet = false
                        sleepTimesDayIso = null
                        sleepTimesPickedStartIso = null
                        sleepTimesPickedEndIso = null
                        pendingSleepTimesSaveSeq = -1L
                    } else {
                        showSleepTimesSheet = true
                        sleepTimesDayIso = savedSleepDay
                        sleepTimesPickedStartIso = savedInstanceState.getString(STATE_SLEEP_TIMES_PICKED_START)
                        sleepTimesPickedEndIso = savedInstanceState.getString(STATE_SLEEP_TIMES_PICKED_END)
                        sleepTimesLoading = true
                        if (completedSave != null) {
                            pendingSleepTimesSaveSeq = -1L
                            sleepTimesSaving = false
                            when (val r = completedSave.result) {
                                is EngineResult.Success -> {
                                    r.data.refreshedChoices?.let {
                                        sleepTimeChoicesState = it
                                        sleepTimesLoading = false
                                    }
                                    sleepTimesError = r.data.errorMessage ?: "That didn't save. Try again."
                                }
                                is EngineResult.Failure -> {
                                    sleepTimesError = r.error.message.ifBlank { "That didn't save. Try again." }
                                }
                            }
                        } else if (savedSleepSeq > 0L) {
                            pendingSleepTimesSaveSeq = savedSleepSeq
                            sleepTimesSaving = true
                        }
                    }
                }
            }
        } else {
            requestedDayIso = TodayTestOverrides.initialDayOverride?.takeIf { it.isNotBlank() }
            momentNowUnixSeconds = nowOnCreate
            heldNeedDayIso = null
            heldNeedMinutes = null
        }

        lastObservedTimeZoneId = tzIdOnCreate
        lastObservedDayIso = wallTodayOnCreate
        lastSyncedStatusFormatKey = currentSyncStatusFormatKey(tzIdOnCreate, wallTodayOnCreate)

        setContent {
            val isLoadingDifferentDay = pendingDaySwitch && todaySnapshotState != null
            RaavuApp(
                selectedTab = selectedTab,
                onSelectTab = { tab ->
                    val returningToToday = (tab == AppTab.TODAY && selectedTab != AppTab.TODAY)
                    val enteringTrends = (tab == AppTab.TRENDS && selectedTab != AppTab.TRENDS)
                    val enteringRing = (tab == AppTab.RING && selectedTab != AppTab.RING)
                    if (tab == AppTab.TODAY || tab == AppTab.TRENDS) {
                        // Round 3 Point 2: Re-check disk protection BEFORE exposing cached Today/Trends.
                        refreshPrivacyProtectionFromDiskAndMemory()
                    }
                    selectedTab = tab
                    if (returningToToday) {
                        if (initialPageLoaded && !synchronized(reloadLock) { startupInFlight }) {
                            // Returning from Ring/Trends to Today re-reads the moment & sleep need (Point 4 / C3).
                            holdMoment(reload = true)
                        }
                    } else if (enteringTrends && !synchronized(reloadLock) { startupInFlight }) {
                        enqueueTrendsReload()
                    } else if (enteringRing && !synchronized(reloadLock) { startupInFlight }) {
                        // Leftovers #5 & #9: Directly refresh Ring battery & 12h/24h "Synced"
                        // header even if Today's first read failed (`initialPageLoaded == false`).
                        enqueueRingBatteryReload()
                        refreshSyncStatusIfFormatChanged()
                    }
                },
                todaySnapshot = todaySnapshotState,
                todayLoadError = todayLoadErrorState,
                staleReadWarning = staleReadWarningState,
                isRefreshingToday = isRefreshingToday,
                isLoadingDifferentDay = isLoadingDifferentDay,
                nightNumbersDay = nightNumbersDay,
                onSetNightNumbersDay = { day ->
                    if (day != null && refreshPrivacyProtectionFromDiskAndMemory()) {
                        nightNumbersDay = null
                    } else {
                        nightNumbersDay = day
                    }
                },
                morningOpen = morningOpen,
                onSetMorningOpen = { open ->
                    if (open && refreshPrivacyProtectionFromDiskAndMemory()) {
                        morningOpen = false
                    } else {
                        morningOpen = open
                    }
                },
                onRefreshToday = { onPullToRefreshToday() },
                onSelectDay = { dayIso -> selectDay(dayIso) },
                onMoveDay = { delta -> moveDay(delta) },
                onToggleCardFold = { key -> toggleCardFold(key) },
                trendsSnapshot = trendsSnapshotState,
                trendsLoadError = trendsLoadErrorState,
                trendsStaleReadWarning = trendsStaleWarningState,
                trendsRangeDays = trendsRangeDays,
                onSelectTrendsRange = { days ->
                    val clamped = if (days == 30) 30 else 7
                    if (trendsRangeDays != clamped) {
                        trendsRangeDays = clamped
                        enqueueTrendsReload()
                    }
                },
                isRefreshingTrends = isRefreshingTrends,
                onRefreshTrends = { onPullToRefreshTrends() },
                onMarkWeekSeen = { weekEnd -> markWeekSeen(weekEnd) },
                onCanRevealReadings = { !refreshPrivacyProtectionFromDiskAndMemory() },
                syncStatus = syncStatusState,
                syncInitError = syncInitErrorState,
                ringBattery = TodayStateLogic.resolveRingBattery(
                    lastGoodBattery = lastGoodRingBattery,
                    latestBattery = latestRingBattery,
                    todayBattery = todaySnapshotState?.ringBattery,
                    trendsBattery = trendsSnapshotState?.ringBattery,
                    latestLastSyncedText = latestLastSyncedText
                ),
                isRefreshingRing = isRefreshingRing,
                onRefreshRing = { onPullToRefreshRing() },
                onSetTestMode = { enabled -> RaavuSyncHost.setTestMode(enabled) },
                onSearch = { onSearchClicked() },
                onSync = { onSyncClicked() },
                onCancel = { onCancelClicked() },
                onForget = { RaavuSyncHost.forgetRing() },
                onChooseCandidate = { id, confirmed -> RaavuSyncHost.chooseRing(id, confirmed) },
                onCancelChoosing = { RaavuSyncHost.cancelChoosing() },
                onSetLoggingPreferences = { hr, spo2, stress ->
                    RaavuSyncHost.setLoggingPreferences(hr, spo2, stress)
                },
                onTurnOnLogging = { onTurnOnLoggingClicked() },
                settingsSnapshot = settingsSnapshotState,
                settingsSaveError = settingsSaveErrorState,
                settingsSaveErrorOffersReset = settingsSaveErrorOffersReset,
                settingsSaveErrorPrivacyFailed = settingsSaveErrorPrivacyFailed,
                privacyRetryInFlight = privacyRetryInFlight,
                onDismissSettingsError = { dismissSettingsSaveError() },
                onRetryPrivacyModeOn = { retryPrivacyModeOn() },
                onLeavePrivacyModeOff = { leavePrivacyModeOff() },
                onResetSettings = { keepSetupCompleted -> resetSettings(keepSetupCompleted) },
                privacyModeActive = privacyModeActive,
                privacyCoverReason = privacyCoverReasonState,
                showSettingsScreen = showSettingsScreen,
                showFeatureListScreen = showFeatureListScreen,
                onSetShowFeatureListScreen = { showFeatureListScreen = it },
                onOpenSettings = {
                    showFeatureListScreen = false
                    showSettingsScreen = true
                    enqueueSettingsReload()
                },
                onCloseSettings = {
                    // Round 3 Point 2: Re-check disk protection BEFORE closing Settings so a
                    // broken file can never expose cached Today/Trends readings during a slow reload.
                    refreshPrivacyProtectionFromDiskAndMemory()
                    showFeatureListScreen = false
                    showSettingsScreen = false
                },
                onSetWakeMinute = { minute ->
                    updateSettings(
                        patch = JSONObject().put("wakeMinute", minute),
                        reloadPages = true,
                        resetHeldMoment = true,
                        changeKind = SettingsPersistence.ChangeKind.WAKE_TIME
                    )
                },
                onSetOwnSleepNeed = { minutes ->
                    updateSettings(
                        patch = JSONObject().put("ownSleepNeedMinutes", minutes),
                        reloadPages = true,
                        resetHeldMoment = true,
                        changeKind = SettingsPersistence.ChangeKind.SLEEP_NEED
                    )
                },
                onSetUnits = { units ->
                    updateSettings(
                        patch = JSONObject().put("pickedUnits", units),
                        reloadPages = true,
                        changeKind = SettingsPersistence.ChangeKind.UNITS
                    )
                },
                onSetLook = { look ->
                    updateSettings(
                        patch = JSONObject().put("look", look),
                        reloadPages = true,
                        changeKind = SettingsPersistence.ChangeKind.LOOK
                    )
                },
                onSetCompactDashboard = { enabled ->
                    updateSettings(
                        patch = JSONObject().put("compactDashboard", enabled),
                        reloadPages = true,
                        changeKind = SettingsPersistence.ChangeKind.COMPACT_DASHBOARD
                    )
                },
                onSetFoldCards = { enabled ->
                    updateSettings(
                        patch = JSONObject().put("foldCards", enabled),
                        reloadPages = true,
                        changeKind = SettingsPersistence.ChangeKind.FOLD_CARDS
                    )
                },
                onSetSameOrderAllDay = { enabled ->
                    updateSettings(
                        patch = JSONObject().put("sameOrderAllDay", enabled),
                        reloadPages = true,
                        changeKind = SettingsPersistence.ChangeKind.SAME_ORDER
                    )
                },
                onSetHideStress = { enabled ->
                    updateSettings(
                        patch = JSONObject().put("hideStress", enabled),
                        reloadPages = true,
                        changeKind = SettingsPersistence.ChangeKind.HIDE_STRESS
                    )
                },
                onSetHideCalories = { enabled ->
                    updateSettings(
                        patch = JSONObject().put("hideCalories", enabled),
                        reloadPages = true,
                        changeKind = SettingsPersistence.ChangeKind.HIDE_CALORIES
                    )
                },
                onSetPrivacyMode = { enabled ->
                    if (settingsSnapshotState?.canSaveSettings != false) {
                        if (enabled) {
                            privacyCoverReasonState = PrivacyCoverReason.SAVING
                            privacyModeActive = true
                            applyPrivacyWindowProtection(true)
                            dismissSensitiveSheetsForPrivacy()
                        }
                        updateSettings(
                            patch = JSONObject().put("privacyMode", enabled),
                            reloadPages = true,
                            activatingPrivacy = enabled,
                            changeKind = if (enabled) {
                                SettingsPersistence.ChangeKind.PRIVACY_ON
                            } else {
                                SettingsPersistence.ChangeKind.PRIVACY_OFF
                            }
                        )
                    }
                },
                onSetupStartWithRing = {
                    updateSettings(
                        patch = JSONObject().put("action", "start_with_ring"),
                        reloadPages = false,
                        changeKind = SettingsPersistence.ChangeKind.SETUP
                    )
                },
                onSetupShowExample = {
                    updateSettings(
                        patch = JSONObject().put("action", "show_example"),
                        reloadPages = false,
                        changeKind = SettingsPersistence.ChangeKind.SETUP
                    )
                },
                onSetupBackToQuestion = {
                    updateSettings(
                        patch = JSONObject().put("action", "back_to_question"),
                        reloadPages = false,
                        changeKind = SettingsPersistence.ChangeKind.SETUP
                    )
                },
                onSetupKeepSavedRing = {
                    updateSettings(
                        patch = JSONObject().put("action", "keep_saved_ring"),
                        reloadPages = false,
                        changeKind = SettingsPersistence.ChangeKind.SETUP
                    )
                },
                onSetupLeave = {
                    updateSettings(
                        patch = JSONObject().put("action", "leave_setup"),
                        reloadPages = false,
                        changeKind = SettingsPersistence.ChangeKind.SETUP
                    )
                },
                onSetupFinish = {
                    updateSettings(
                        patch = JSONObject().put("action", "finish_setup"),
                        reloadPages = false,
                        changeKind = SettingsPersistence.ChangeKind.SETUP
                    )
                },
                onSetupTurnTourPage = { page ->
                    updateSettings(
                        patch = JSONObject()
                            .put("action", "turn_tour")
                            .put("tourPage", page),
                        reloadPages = false,
                        changeKind = SettingsPersistence.ChangeKind.SETUP
                    )
                },
                onOpenAppSettings = { openAndroidAppSettings() },
                showExampleMorningSheet = showExampleMorningSheet,
                onOpenExampleMorningSheet = {
                    if (!refreshPrivacyProtectionFromDiskAndMemory()) {
                        showExampleMorningSheet = true
                    }
                },
                onDismissExampleMorningSheet = { showExampleMorningSheet = false },
                showFeatureNewsSheet = showFeatureNewsSheet,
                featureNewsItems = featureNewsItems,
                isActivityResumed = isActivityResumed,
                onMarkFeatureNewsShown = {
                    updateSettings(
                        patch = JSONObject().put("action", "note_features_seen"),
                        reloadPages = false,
                        changeKind = SettingsPersistence.ChangeKind.SETUP
                    )
                },
                onDismissFeatureNewsSheet = {
                    showFeatureNewsSheet = false
                    featureNewsItems = emptyList()
                    restoredFeatureNewsIds = emptyList()
                },
                showSleepTimesSheet = showSleepTimesSheet,
                sleepTimeChoices = sleepTimeChoicesState,
                sleepTimesLoading = sleepTimesLoading,
                sleepTimesSaving = sleepTimesSaving,
                sleepTimesError = sleepTimesError,
                sleepTimesPickedStartIso = sleepTimesPickedStartIso,
                sleepTimesPickedEndIso = sleepTimesPickedEndIso,
                onSleepTimesSelectionChanged = { startIso, endIso ->
                    sleepTimesPickedStartIso = startIso
                    sleepTimesPickedEndIso = endIso
                },
                onOpenSleepTimes = { dayIso -> openSleepTimes(dayIso) },
                onSaveSleepTimes = { startIso, endIso -> saveSleepTimes(startIso, endIso) },
                onUseRingsSleepTimes = { useRingsSleepTimes() },
                onDismissSleepTimes = { closeSleepTimesSheet() },
                deleteAllStatus = deleteAllStatusState,
                isDeviceSecure = isDeviceSecureState,
                showDeleteAllPage = showDeleteAllPage,
                onSetShowDeleteAllPage = { show ->
                    isDeviceSecureState = DeviceLockPrompt.isDeviceSecure(this)
                    showDeleteAllPage = show
                },
                onStartDeleteAll = { startDeleteAllAction("start") },
                onRetryDeleteAll = { startDeleteAllAction("retry") },
                backupBusy = backupBusy,
                backupProblem = backupProblem,
                backupLastTextOverride = backupLastTextOverride,
                restoreBusy = restoreBusy,
                restoreResult = restoreResult,
                onChooseBackupFolder = { launchBackupFolderPicker() },
                onBackUpNow = { triggerBackUpNow() },
                onStopBackups = { stopBackupsNow() },
                onPickRestoreFile = { launchRestoreFilePicker() },
                showBackupPasswordCreate = showBackupPasswordCreate,
                backupPasswordCreateError = backupPasswordCreateError,
                onSubmitNewBackupPassword = { chars -> submitNewBackupPassword(chars) },
                onDismissBackupPasswordCreate = {
                    showBackupPasswordCreate = false
                    backupPasswordCreateError = null
                    pendingBackupFolderUri = null
                    updateWindowSecurityFlag()
                },
                showBackupPasswordReenter = showBackupPasswordReenter,
                backupPasswordReenterError = backupPasswordReenterError,
                onSubmitReenterBackupPassword = { chars -> submitReenterBackupPassword(chars) },
                onChooseNewBackupPasswordInstead = {
                    showBackupPasswordReenter = false
                    backupPasswordReenterError = null
                    showBackupPasswordCreate = true
                    backupPasswordCreateError = null
                    updateWindowSecurityFlag()
                },
                onDismissBackupPasswordReenter = {
                    showBackupPasswordReenter = false
                    backupPasswordReenterError = null
                    pendingBackupFolderUri = null
                    updateWindowSecurityFlag()
                },
                showRestorePassword = showRestorePassword,
                restorePasswordError = restorePasswordError,
                onSubmitRestorePassword = { chars -> submitRestorePassword(chars) },
                onDismissRestorePassword = { dismissRestorePasswordDialog() },
                forceDarkOverride = TodayTestOverrides.forceDarkTheme
            )
        }

        if (initialDeleteStatus.hidesApp) {
            loadLatch.countDown()
        } else {
            val preserveRestoredMoment = savedInstanceState != null && heldNeedDayIso != null
            runInitialStartup(isRetry = false, preserveHeldMoment = preserveRestoredMoment)
        }
    }

    /**
     * Runs app startup (TMPDIR configuration, sync host init, database resolution, Today page
     * read). Called from `onCreate` and retried on pull-to-refresh whenever either sync host init
     * (`syncInitialized`) or the initial Today page read (`initialPageLoaded`) has not succeeded
     * yet (Round 2 Point 10 & Round 3 Point 1). When `preserveHeldMoment` is true (a readable page
     * is already on screen), keeps the held moment clock and sleep need untouched and never blanks
     * the readable page on a transient error.
     */
    private fun runInitialStartup(isRetry: Boolean, preserveHeldMoment: Boolean) {
        synchronized(reloadLock) {
            if (startupInFlight) return
            startupInFlight = true
        }
        clockChangedDuringStartup = false
        pendingClockRefreshAfterStartup = false
        syncChangedDuringStartup = false
        val startMs = SystemClock.elapsedRealtime()
        val appCacheDir = cacheDir
        val initialRequestedDay = requestedDayIso ?: ""
        val use24h = resolveUse24HourClock()
        val useImperial = resolveUseImperialUnits()
        val alwaysOpen = TodayTestOverrides.alwaysOpenCards
        val localeId = TodayTestOverrides.currentLocaleId()
        val (appVersionName, appBuildNumber, installedBuild) = resolveAppVersionInfo()
        val priorHeldDayIso = if (preserveHeldMoment) heldNeedDayIso else null
        val priorHeldMinutes = if (preserveHeldMoment) heldNeedMinutes else null
        val priorMomentSec = momentNowUnixSeconds

        worker.execute {
            var initialSyncStatus: SyncStatus? = null
            var initSyncError: EngineError? = null
            var resolvedSampleClock: Long? = null
            var resolvedDbPath = ""
            var resolvedIsSample = false

            // Ensure any fold, settings, or sleep-times change queued right before recreation/close
            // finishes saving on disk before reading settings or Today (Addition A, Point 2, Addition C).
            FoldPersistence.awaitPending()
            SettingsPersistence.awaitPending()
            SleepTimesPersistence.awaitPending()

            val initialResult: EngineResult<InitialLoadPayload> = runAfterConfiguringTempDir(
                configureTempDir = {
                    if (TodayTestOverrides.consumeFailTempDirOnce()) {
                        EngineError("temp_dir_failed", "Simulated temporary directory failure")
                    } else {
                        NativeEngine.configureTempDirectory(appCacheDir, overwrite = true)
                    }
                },
                load = {
                    when (val initSync = RaavuSyncHost.ensureInitialized(applicationContext)) {
                        is EngineResult.Success -> initialSyncStatus = initSync.data
                        is EngineResult.Failure -> initSyncError = initSync.error
                    }

                    val settingsSeq = synchronized(reloadLock) {
                        settingsRequestSeq += 1L
                        settingsRequestSeq
                    }
                    val settingsBuiltAtSyncRev = initialSyncStatus?.revision
                        ?: RaavuSyncHost.latestStatus?.revision
                        ?: -1L
                    val settingsRes = engineClient.settingsSnapshot(
                        storageDir = filesDir.absolutePath,
                        appVersion = appVersionName,
                        buildNumber = appBuildNumber,
                        use24HourClock = use24h,
                        phoneUseImperial = useImperial,
                        localeId = localeId,
                        timeZoneId = TodayTestOverrides.currentTimeZoneId()
                    )

                    val resolved = resolveDatabaseAndDay(initialSyncStatus, initSyncError)
                    resolvedDbPath = resolved.dbPath
                    resolvedIsSample = resolved.isSample
                    activeDbPath = resolved.dbPath
                    isSampleDatabase = resolved.isSample
                    resolvedSampleClock = resolved.sampleClockUnixSeconds
                    val tzId = TodayTestOverrides.currentTimeZoneId()
                    val nowSec = effectiveNowUnixSeconds(resolvedSampleClock)
                    val switchedToSampleClock = resolvedSampleClock != null &&
                        sampleClockUnixSeconds == null &&
                        TodayTestOverrides.overrideUnixSecondsOrNull() == null
                    val initialMomentSec = if (switchedToSampleClock) {
                        resolvedSampleClock!!
                    } else if (preserveHeldMoment && priorMomentSec > 0L) {
                        priorMomentSec
                    } else if (resolvedSampleClock != null && TodayTestOverrides.overrideUnixSecondsOrNull() == null) {
                        resolvedSampleClock!!
                    } else {
                        momentNowUnixSeconds
                    }
                    val currentTodayIso = wallDayIso(tzId, nowSec)
                    val heldNeed = if (preserveHeldMoment) {
                        TodayStateLogic.resolveHeldNeed(priorHeldDayIso, priorHeldMinutes, currentTodayIso)
                    } else {
                        TodayStateLogic.HeldSleepNeed(minutes = null, holdEmptyNeed = false)
                    }
                    val reqId = coordinator.beginRequest()
                    val readStartFoldSeq = foldOverlay.captureReadFoldSeq()
                    val res = if (TodayTestOverrides.consumeFailTodayPageOnce()) {
                        EngineResult.Failure(EngineError("read_failed", "Simulated Today read failure"))
                    } else {
                        engineClient.todayPage(
                            storageDir = filesDir.absolutePath,
                            dbPath = resolved.dbPath,
                            dayIso = initialRequestedDay,
                            timeZoneId = tzId,
                            nowUnixSeconds = nowSec,
                            momentNowUnixSeconds = initialMomentSec,
                            heldNeedMinutes = heldNeed.minutes,
                            holdEmptyNeed = heldNeed.holdEmptyNeed,
                            use24HourClock = use24h,
                            useImperialUnits = useImperial,
                            alwaysOpen = alwaysOpen,
                            localeId = localeId,
                            isSampleData = resolved.isSample,
                            installedBuild = installedBuild
                        )
                    }
                    InitialLoadPayload(
                        requestId = reqId,
                        readStartFoldSeq = readStartFoldSeq,
                        momentUnixSeconds = initialMomentSec,
                        timeZoneId = tzId,
                        switchedToSampleClock = switchedToSampleClock,
                        result = res,
                        settingsSeq = settingsSeq,
                        settingsBuiltAtSyncRevision = settingsBuiltAtSyncRev,
                        settingsResult = settingsRes
                    )
                }
            )

            val elapsedMs = SystemClock.elapsedRealtime() - startMs
            // Keep `startupInFlight == true` until the UI callback finishes applying startup state,
            // so a tick arriving in this window can never supersede startup's read or read stale paths.
            TodayTestOverrides.onStartupBeforeUiCallback?.invoke()
            runOnUiThread {
                var runDeferredClockReload = false
                try {
                    loadDurationMs = elapsedMs
                    if (!isFinishing && !isDestroyed) {
                        when (initialResult) {
                            is EngineResult.Success -> {
                                val payload = initialResult.data
                                if (resolvedDbPath.isNotEmpty()) {
                                    activeDbPath = resolvedDbPath
                                    isSampleDatabase = resolvedIsSample
                                }
                                sampleClockUnixSeconds = resolvedSampleClock
                                if (!clockChangedDuringStartup) {
                                    momentNowUnixSeconds = payload.momentUnixSeconds
                                    if (payload.switchedToSampleClock && resolvedSampleClock != null) {
                                        lastObservedDayIso = wallDayIso(payload.timeZoneId, resolvedSampleClock!!)
                                    }
                                }
                                if (initialSyncStatus != null) {
                                    syncInitialized = true
                                    syncInitErrorState = null
                                    lastSyncInitError = null
                                    val initFingerprint = syncUiFingerprint(initialSyncStatus!!)
                                    if (shouldApplyStatus(lastRenderedRevision, initialSyncStatus!!.revision)) {
                                        lastLoadedDataGeneration = initialSyncStatus!!.dataGeneration
                                        lastTodaySyncFingerprint = initFingerprint
                                        lastTrendsLoadedDataGeneration = initialSyncStatus!!.dataGeneration
                                        lastTrendsSyncFingerprint = initFingerprint
                                        applySyncStatus(initialSyncStatus!!, reloadTodayOnGenerationChange = false)
                                    } else {
                                        lastLoadedDataGeneration = initialSyncStatus!!.dataGeneration
                                        lastTodaySyncFingerprint = initFingerprint
                                        lastTrendsLoadedDataGeneration = initialSyncStatus!!.dataGeneration
                                        lastTrendsSyncFingerprint = initFingerprint
                                    }
                                } else if (initSyncError != null) {
                                    syncInitialized = false
                                    lastSyncInitError = initSyncError
                                    syncInitErrorState = initSyncError
                                }
                                applySettingsResult(
                                    seq = payload.settingsSeq,
                                    result = payload.settingsResult,
                                    fromInitialLaunch = true,
                                    builtAtSyncRevision = payload.settingsBuiltAtSyncRevision
                                )
                                applyTodayResult(
                                    requestId = payload.requestId,
                                    readStartFoldSeq = payload.readStartFoldSeq,
                                    result = payload.result,
                                    reconcileSync = false,
                                    preserveClockSelection = clockChangedDuringStartup,
                                    syncingAtEnqueue = initialSyncStatus?.isSyncing == true,
                                    dataGenerationAtEnqueue = initialSyncStatus?.dataGeneration ?: -1
                                )
                                if (syncStatusState?.isSyncing != true) {
                                    isRefreshingToday = false
                                    isRefreshingRing = false
                                }
                            }
                            is EngineResult.Failure -> {
                                lastError = initialResult.error
                                if (todaySnapshotState == null) {
                                    todayLoadErrorState = initialResult.error
                                }
                                isRefreshingToday = false
                                isRefreshingRing = false
                            }
                        }
                    }
                    runDeferredClockReload = pendingClockRefreshAfterStartup &&
                        initialPageLoaded &&
                        !isFinishing &&
                        !isDestroyed
                    pendingClockRefreshAfterStartup = false
                    clockChangedDuringStartup = false
                } finally {
                    synchronized(reloadLock) {
                        startupInFlight = false
                    }
                    if (!isRetry) loadLatch.countDown()
                }
                // Point 12: If a search or sync status update arrived while startup was in flight,
                // reload the setup snapshot so returned candidates are never hidden behind "Looking".
                val latestHostRev = RaavuSyncHost.latestStatus?.revision ?: -1L
                val setupNeedsReload = settingsSnapshotState?.setup?.isShown == true &&
                    (syncChangedDuringStartup || latestHostRev > lastSettingsSyncRevision || lastRenderedRevision > lastSettingsSyncRevision)
                syncChangedDuringStartup = false
                if (setupNeedsReload && !isFinishing && !isDestroyed) {
                    enqueueSettingsReload()
                }
                if (runDeferredClockReload) {
                    enqueueTodayReload()
                } else if (initialPageLoaded && syncInitialized && !isFinishing && !isDestroyed) {
                    reconcileSyncStatusAfterInitialLoad()
                }
                if (selectedTab == AppTab.TRENDS && initialPageLoaded && !isFinishing && !isDestroyed) {
                    enqueueTrendsReload()
                } else if (selectedTab == AppTab.RING && !isFinishing && !isDestroyed) {
                    enqueueRingBatteryReload()
                }
                // Point 15: Reload restored SleepTimesSheet choices once activeDbPath is resolved.
                val restoredSleepDay = sleepTimesDayIso
                if (showSleepTimesSheet &&
                    restoredSleepDay != null &&
                    sleepTimeChoicesState == null &&
                    !privacyModeActive &&
                    !isFinishing &&
                    !isDestroyed
                ) {
                    openSleepTimes(restoredSleepDay, preservePicked = true)
                }
            }
        }
    }

    private fun reconcileSyncStatusAfterInitialLoad() {
        val latest = RaavuSyncHost.latestStatus ?: return
        if (latest.revision > lastRenderedRevision) {
            applySyncStatus(latest, reloadTodayOnGenerationChange = true)
        } else {
            if (settingsSnapshotState?.setup?.isShown == true && latest.revision > lastSettingsSyncRevision) {
                enqueueSettingsReload()
            }
            if (syncUiFingerprint(latest) != lastTodaySyncFingerprint) {
                val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
                if (latest.hasData && activeDbPath != syncDbPath && TodayTestOverrides.dbPathOverride == null) {
                    activeDbPath = syncDbPath
                    isSampleDatabase = false
                    sampleClockUnixSeconds = null
                    requestedDayIso = null
                    lastGoodRingBattery = null
                    latestRingBattery = null
                    latestLastSyncedText = null
                }
                lastLoadedDataGeneration = latest.dataGeneration
                lastTodaySyncFingerprint = syncUiFingerprint(latest)
                enqueueTodayReload()
            }
        }
    }

    private data class InitialLoadPayload(
        val requestId: Long,
        val readStartFoldSeq: Long,
        val momentUnixSeconds: Long,
        val timeZoneId: String,
        val switchedToSampleClock: Boolean,
        val result: EngineResult<TodayPageSnapshot>,
        val settingsSeq: Long,
        val settingsBuiltAtSyncRevision: Long,
        val settingsResult: EngineResult<SettingsSnapshot>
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
        outState.putLong(STATE_MOMENT_NOW_SEC, momentNowUnixSeconds)
        outState.putString(STATE_HELD_NEED_DAY, heldNeedDayIso)
        outState.putBoolean(STATE_HELD_NEED_HAS_VALUE, heldNeedMinutes != null)
        heldNeedMinutes?.let { outState.putInt(STATE_HELD_NEED_MINUTES, it) }
        outState.putInt(STATE_TRENDS_RANGE_DAYS, trendsRangeDays)
        outState.putBoolean(STATE_SHOW_SETTINGS, showSettingsScreen)
        outState.putBoolean(STATE_SHOW_FEATURE_LIST, showFeatureListScreen)
        outState.putBoolean(STATE_SHOW_DELETE_ALL, showDeleteAllPage)
        outState.putBoolean(STATE_SHOW_EXAMPLE_SHEET, showExampleMorningSheet)
        // Round 3 Point 1: Save SettingsPersistence's live state (waiting OR failed Privacy-ON,
        // open failures list, and per-process ID) instead of what the page happens to show.
        val persisted = SettingsPersistence.currentState()
        outState.putString(STATE_PERSISTENCE_PROCESS_ID, persisted.processId)
        outState.putBoolean(STATE_PERSISTENCE_PRIVACY_UNSETTLED, persisted.privacyUnsettled)
        outState.putString(STATE_PERSISTENCE_FAILURES_JSON, SettingsPersistence.encodeFailuresJson(persisted.openFailures))
        val activeNewsIds = if (featureNewsItems.isNotEmpty()) {
            featureNewsItems.map { it.id }
        } else {
            restoredFeatureNewsIds
        }
        val keepNewsOpen = (showFeatureNewsSheet || restoredFeatureNewsIds.isNotEmpty()) && activeNewsIds.isNotEmpty()
        outState.putBoolean(STATE_SHOW_FEATURE_NEWS, keepNewsOpen)
        outState.putStringArrayList(STATE_FEATURE_NEWS_IDS, ArrayList(activeNewsIds))
        outState.putBoolean(STATE_SHOW_SLEEP_TIMES, showSleepTimesSheet)
        outState.putString(STATE_SLEEP_TIMES_DAY, sleepTimesDayIso)
        outState.putString(STATE_SLEEP_TIMES_PICKED_START, sleepTimesPickedStartIso)
        outState.putString(STATE_SLEEP_TIMES_PICKED_END, sleepTimesPickedEndIso)
        outState.putLong(STATE_SLEEP_TIMES_SAVE_SEQ, pendingSleepTimesSaveSeq)
        outState.putString(STATE_PENDING_PERMISSION_ACTION, pendingPermissionAction.name)
    }

    override fun onResume() {
        super.onResume()
        isActivityResumed = true
        isDeviceSecureState = DeviceLockPrompt.isDeviceSecure(this)
    }

    override fun onPause() {
        isActivityResumed = false
        super.onPause()
    }

    override fun onStart() {
        super.onStart()
        if (deleteAllStatusState?.hidesApp == true) {
            return
        }
        val startFormatKey = "${resolveUse24HourClock()}|${TodayTestOverrides.currentLocaleId()}|${TodayTestOverrides.currentTimeZoneId()}"
        RaavuSyncHost.addListener(syncStatusListener, expectedFormatKey = startFormatKey)
        registerClockReceiver()
        if (wentToBackground) {
            wentToBackground = false
            // Round 3 Point 2: Re-check disk protection immediately on return from background
            // before cached Today/Trends pages draw.
            refreshPrivacyProtectionFromDiskAndMemory()
            syncFailureStateFromPersistence()
            // Leaving the app resets "Show today's numbers" and folded morning scores (mirrors TodayView.swift).
            nightNumbersDay = null
            morningOpen = false
            onClockOrZoneChanged(forceRefreshMoment = true)
            // Point 7: Returning from Android Settings after granting Nearby devices must recheck
            // permissions in Swift (not wait for a Bluetooth adapter event) before refreshing Setup.
            val shouldRecheckSync = settingsSnapshotState?.setup?.isShown == true ||
                syncStatusState?.syncProblemCode == "bluetoothNotAllowed" ||
                syncStatusState?.syncProblemCode == "bluetoothOff" ||
                syncStatusState?.choiceMessage != null
            if (shouldRecheckSync) {
                RaavuSyncHost.refreshStatus(
                    use24HourClock = resolveUse24HourClock(),
                    localeId = TodayTestOverrides.currentLocaleId(),
                    timeZoneId = TodayTestOverrides.currentTimeZoneId()
                ) {
                    runOnUiThread {
                        if (!isFinishing && !isDestroyed) {
                            enqueueSettingsReload()
                        }
                    }
                }
            } else {
                enqueueSettingsReload()
            }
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
        DeleteAllHost.removeListener(deleteAllListener)
        SettingsPersistence.removeListener(settingsPersistenceListener)
        SleepTimesPersistence.removeListener(sleepTimesPersistenceListener)
        pendingRestoreStaged?.cleanup()
        pendingRestoreStaged = null
        pendingRestoreInspection = null
        // Graceful shutdown for read workers; fold, settings & sleep-times writes run on process-scoped executors.
        worker.shutdown()
        backupWorker.shutdown()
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
        if (grantResults.isEmpty()) {
            RaavuSyncHost.refreshStatus()
            return
        }
        when (action) {
            PendingAction.SEARCH -> RaavuSyncHost.startSearch()
            PendingAction.SYNC -> RaavuSyncHost.startSync()
            PendingAction.TURN_ON_LOGGING -> RaavuSyncHost.turnOnLogging()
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
        val dayChanged = TodayStateLogic.shouldResetSelectionForNewDay(lastObservedDayIso, wallToday)
        val inFlight = synchronized(reloadLock) { startupInFlight }

        when (
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = inFlight,
                initialPageLoaded = initialPageLoaded,
                forceRefreshMoment = forceRefreshMoment,
                tzChanged = tzChanged,
                dayChanged = dayChanged
            )
        ) {
            TodayStateLogic.ClockChangeAction.IGNORE -> {
                // Leftover #5: Even if Today's first read failed (`initialPageLoaded == false`),
                // keep already-loaded Trends and Ring battery/Synced header fresh on clock ticks
                // without ever triggering a Today reload.
                refreshTrendsAndRingIfTodayUnloaded(inFlight)
                return
            }
            TodayStateLogic.ClockChangeAction.DEFER_UNTIL_STARTUP_COMPLETES -> {
                if (dayChanged) {
                    requestedDayIso = null
                    pendingDaySwitch = false
                }
                if (dayChanged || tzChanged) {
                    nightNumbersDay = null
                    morningOpen = false
                }
                momentNowUnixSeconds = nowSec
                heldNeedDayIso = null
                heldNeedMinutes = null
                lastObservedTimeZoneId = tzId
                lastObservedDayIso = wallToday
                clockChangedDuringStartup = true
                pendingClockRefreshAfterStartup = true
            }
            TodayStateLogic.ClockChangeAction.UPDATE_CLOCK_STATE_ONLY -> {
                if (dayChanged) {
                    requestedDayIso = null
                    pendingDaySwitch = false
                }
                if (dayChanged || tzChanged) {
                    nightNumbersDay = null
                    morningOpen = false
                }
                momentNowUnixSeconds = nowSec
                heldNeedDayIso = null
                heldNeedMinutes = null
                lastObservedTimeZoneId = tzId
                lastObservedDayIso = wallToday
                // Leftover #5: Refresh Trends / Ring header after a failed Today start.
                refreshTrendsAndRingIfTodayUnloaded(inFlight)
            }
            TodayStateLogic.ClockChangeAction.HOLD_MOMENT_AND_RELOAD -> {
                if (dayChanged) {
                    // Point 9 & Addition F: a new calendar date (midnight or time-zone crossing) returns
                    // to the new Today, matching DashboardModel.swift:54-57.
                    requestedDayIso = null
                    pendingDaySwitch = false
                }
                if (dayChanged || tzChanged) {
                    nightNumbersDay = null
                    morningOpen = false
                }
                lastObservedDayIso = wallToday
                holdMoment(reload = true)
                if (selectedTab == AppTab.TRENDS || trendsSnapshotState != null) {
                    enqueueTrendsReload()
                }
                if (selectedTab == AppTab.RING || syncStatusState?.lastSync != null) {
                    enqueueRingBatteryReload()
                    refreshSyncStatusIfFormatChanged(tzId, wallToday)
                }
            }
            TodayStateLogic.ClockChangeAction.RELOAD_KEEPING_MOMENT -> {
                // Ordinary minute tick: keep `momentNowUnixSeconds` and held sleep need untouched
                // while refreshing timestamps and any new readings (Point 4 / C3).
                enqueueTodayReload()
                if (selectedTab == AppTab.TRENDS || trendsSnapshotState != null) {
                    enqueueTrendsReload()
                }
                if (selectedTab == AppTab.RING) {
                    enqueueRingBatteryReload()
                    refreshSyncStatusIfFormatChanged(tzId, wallToday)
                }
            }
        }
    }

    private fun currentSyncStatusFormatKey(tzId: String, wallToday: String): String =
        "${resolveUse24HourClock()}|${TodayTestOverrides.currentLocaleId()}|$tzId|$wallToday"

    private fun refreshSyncStatusIfFormatChanged(
        tzId: String = TodayTestOverrides.currentTimeZoneId(),
        wallToday: String = wallDayIso(tzId, effectiveNowUnixSeconds())
    ) {
        val key = currentSyncStatusFormatKey(tzId, wallToday)
        if (key != lastSyncedStatusFormatKey) {
            lastSyncedStatusFormatKey = key
            RaavuSyncHost.refreshStatus(
                use24HourClock = resolveUse24HourClock(),
                localeId = TodayTestOverrides.currentLocaleId(),
                timeZoneId = tzId
            )
        }
    }

    private fun refreshTrendsAndRingIfTodayUnloaded(startupInFlight: Boolean) {
        if (TodayStateLogic.shouldRefreshTrendsOnClockWhenTodayUnloaded(
                startupInFlight = startupInFlight,
                initialPageLoaded = initialPageLoaded,
                onTrendsOrHasSnapshot = selectedTab == AppTab.TRENDS || trendsSnapshotState != null
            )
        ) {
            enqueueTrendsReload()
        }
        if (TodayStateLogic.shouldRefreshRingOnClockWhenTodayUnloaded(
                startupInFlight = startupInFlight,
                initialPageLoaded = initialPageLoaded,
                onRingOrHasSyncOrBattery = selectedTab == AppTab.RING ||
                    lastGoodRingBattery != null ||
                    latestRingBattery != null ||
                    syncStatusState?.lastSync != null
            )
        ) {
            enqueueRingBatteryReload()
            refreshSyncStatusIfFormatChanged()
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
        private const val STATE_MOMENT_NOW_SEC = "raavu.momentNowSec"
        private const val STATE_HELD_NEED_DAY = "raavu.heldNeedDay"
        private const val STATE_HELD_NEED_HAS_VALUE = "raavu.heldNeedHasValue"
        private const val STATE_HELD_NEED_MINUTES = "raavu.heldNeedMinutes"
        private const val STATE_TRENDS_RANGE_DAYS = "raavu.trendsRangeDays"
        private const val STATE_SHOW_SETTINGS = "raavu.showSettings"
        private const val STATE_SHOW_FEATURE_LIST = "raavu.showFeatureList"
        private const val STATE_SHOW_DELETE_ALL = "raavu.showDeleteAll"
        private const val STATE_SHOW_EXAMPLE_SHEET = "raavu.showExampleSheet"
        private const val STATE_PERSISTENCE_PROCESS_ID = "raavu.persistenceProcessId"
        private const val STATE_PERSISTENCE_PRIVACY_UNSETTLED = "raavu.persistencePrivacyUnsettled"
        private const val STATE_PERSISTENCE_FAILURES_JSON = "raavu.persistenceFailuresJson"
        private const val STATE_SHOW_FEATURE_NEWS = "raavu.showFeatureNews"
        private const val STATE_FEATURE_NEWS_IDS = "raavu.featureNewsIds"
        private const val STATE_SHOW_SLEEP_TIMES = "raavu.showSleepTimes"
        private const val STATE_SLEEP_TIMES_DAY = "raavu.sleepTimesDay"
        private const val STATE_SLEEP_TIMES_PICKED_START = "raavu.sleepTimesPickedStart"
        private const val STATE_SLEEP_TIMES_PICKED_END = "raavu.sleepTimesPickedEnd"
        private const val STATE_SLEEP_TIMES_SAVE_SEQ = "raavu.sleepTimesSaveSeq"
        private const val STATE_PENDING_PERMISSION_ACTION = "raavu.pendingPermissionAction"

        internal fun parsePendingPermissionAction(savedName: String?): PendingAction =
            PendingAction.entries.firstOrNull { it.name == savedName } ?: PendingAction.NONE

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
            when (error.code) {
                "newer_format", "dataFromNewerVersion" ->
                    "Your ring history was saved by a newer version of Raavu. Update Raavu to open it. Nothing was changed."
                "storage_unwritable", "temp_dir_failed" ->
                    "Raavu couldn't reach its storage folder on this phone. Pull down to try again."
                else ->
                    "Raavu couldn't start your ring settings just now. Pull down to try again."
            }

        /**
         * Tracks the sync fields that require a Today page read (Point 3, Point 7, Addition C).
         * While `hasData` is true, `syncStageLabel` ticks are NOT included (Today's header reads the
         * live stage directly from `SyncStatus` with zero extra DB reads), whereas `syncProblemText`
         * IS included so a changed banner sentence still reaches Today even with the same problem code.
         */
        fun syncUiFingerprint(status: SyncStatus): String =
            listOf(
                status.dataGeneration,
                status.hasData,
                status.hasRing,
                status.isSyncing,
                status.syncProblemCode ?: "",
                status.syncProblemText ?: "",
                if (!status.hasData && status.isSyncing) (status.syncStageLabel ?: "") else "",
                status.lastSync?.atUnixSeconds?.toString() ?: "",
                status.ringName ?: ""
            ).joinToString("|")

        fun wallDayIso(timeZoneId: String, unixSeconds: Long): String {
            val cal = GregorianCalendar(TimeZone.getTimeZone(timeZoneId), Locale.US)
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
        val sampleClockUnixSeconds: Long?,
        val isSample: Boolean
    )

    private fun resolveDatabaseAndDay(status: SyncStatus?, initError: EngineError?): ResolvedLaunchDb {
        TodayTestOverrides.dbPathOverride?.let { overridePath ->
            return ResolvedLaunchDb(dbPath = overridePath, sampleClockUnixSeconds = null, isSample = false)
        }
        val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
        if (initError != null) {
            return ResolvedLaunchDb(syncDbPath, null, false)
        }
        if (status != null && (status.hasData || status.hasRing || status.syncProblemCode != null)) {
            return ResolvedLaunchDb(syncDbPath, null, false)
        }
        if (TodayTestOverrides.autoSampleEnabled) {
            val launch = SampleDataSupport.prepareLaunchDatabase(applicationContext, engineClient)
            if (launch is EngineResult.Success && launch.data.isSample) {
                return ResolvedLaunchDb(launch.data.path, launch.data.sampleClockUnixSeconds, true)
            }
        }
        return ResolvedLaunchDb(syncDbPath, null, false)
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

    private fun applySyncStatus(status: SyncStatus, reloadTodayOnGenerationChange: Boolean = true) {
        if (!shouldApplyStatus(lastRenderedRevision, status.revision)) {
            return
        }
        lastRenderedRevision = status.revision
        syncInitialized = true
        lastSyncInitError = null
        syncInitErrorState = null
        lastSyncStatus = status
        syncStatusState = status

        if (status.wakeCopyMatchesSettings &&
            RaavuSyncHost.latestStatus?.wakeCopyMatchesSettings != false &&
            SettingsPersistence.clearWakeSyncSaveFailure()
        ) {
            syncFailureStateFromPersistence()
        }

        if (!status.isSyncing && isRefreshingToday) {
            isRefreshingToday = false
        }
        if (!status.isSyncing && isRefreshingTrends) {
            isRefreshingTrends = false
        }
        if (!status.isSyncing && isRefreshingRing) {
            isRefreshingRing = false
        }

        if (!reloadTodayOnGenerationChange || synchronized(reloadLock) { startupInFlight }) {
            if (synchronized(reloadLock) { startupInFlight }) {
                syncChangedDuringStartup = true
            }
            return
        }

        if (settingsSnapshotState?.setup?.isShown == true) {
            enqueueSettingsReload()
        }

        val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
        val switchedToRealDb = status.hasData && activeDbPath != syncDbPath && TodayTestOverrides.dbPathOverride == null
        val fingerprint = syncUiFingerprint(status)

        if (initialPageLoaded) {
            val generationChanged = status.dataGeneration != lastLoadedDataGeneration
            val fingerprintChanged = fingerprint != lastTodaySyncFingerprint
            if (generationChanged || switchedToRealDb || fingerprintChanged) {
                if (switchedToRealDb) {
                    activeDbPath = syncDbPath
                    isSampleDatabase = false
                    sampleClockUnixSeconds = null
                    requestedDayIso = null
                    lastGoodRingBattery = null
                    latestRingBattery = null
                    latestLastSyncedText = null
                }
                lastLoadedDataGeneration = status.dataGeneration
                lastTodaySyncFingerprint = fingerprint
                enqueueTodayReload()
                if (selectedTab == AppTab.TRENDS || trendsSnapshotState != null) {
                    lastTrendsLoadedDataGeneration = status.dataGeneration
                    lastTrendsSyncFingerprint = fingerprint
                    enqueueTrendsReload()
                }
                if (selectedTab == AppTab.RING) {
                    enqueueRingBatteryReload()
                }
            }
        } else {
            // Round 2 Small #4 & Leftover #5: Even when Today's first read failed
            // (`initialPageLoaded == false`), a sync that updates or finishes must still reload
            // Trends and Ring battery without touching Today's failed-start state.
            val trendsSyncChanged =
                status.dataGeneration != lastTrendsLoadedDataGeneration ||
                    switchedToRealDb ||
                    fingerprint != lastTrendsSyncFingerprint
            if (TodayStateLogic.shouldReloadTrendsOnSyncStatus(
                    reloadOnGenerationChange = reloadTodayOnGenerationChange,
                    startupInFlight = false,
                    onTrendsOrHasSnapshot = selectedTab == AppTab.TRENDS || trendsSnapshotState != null,
                    trendsSyncChanged = trendsSyncChanged
                )
            ) {
                if (switchedToRealDb) {
                    activeDbPath = syncDbPath
                    isSampleDatabase = false
                    sampleClockUnixSeconds = null
                    lastGoodRingBattery = null
                    latestRingBattery = null
                    latestLastSyncedText = null
                }
                lastTrendsLoadedDataGeneration = status.dataGeneration
                lastTrendsSyncFingerprint = fingerprint
                enqueueTrendsReload()
            }
            if (selectedTab == AppTab.RING && trendsSyncChanged) {
                if (switchedToRealDb) {
                    activeDbPath = syncDbPath
                    isSampleDatabase = false
                    sampleClockUnixSeconds = null
                    lastGoodRingBattery = null
                    latestRingBattery = null
                    latestLastSyncedText = null
                }
                enqueueRingBatteryReload()
            }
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
        val currentTodayIso = todaySnapshotState?.todayIso ?: wallDayIso(tzId, nowSec)
        val heldNeed = TodayStateLogic.resolveHeldNeed(
            heldNeedDayIso = heldNeedDayIso,
            heldNeedMinutes = heldNeedMinutes,
            currentTodayIso = currentTodayIso
        )
        val params = TodayLoadParams(
            requestId = coordinator.beginRequest(),
            dbPath = dbPath,
            dayIso = requestedDayIso ?: "",
            timeZoneId = tzId,
            nowUnixSeconds = nowSec,
            momentNowUnixSeconds = momentNowUnixSeconds,
            heldNeedMinutes = heldNeed.minutes,
            holdEmptyNeed = heldNeed.holdEmptyNeed,
            use24HourClock = resolveUse24HourClock(),
            useImperialUnits = resolveUseImperialUnits(),
            alwaysOpen = TodayTestOverrides.alwaysOpenCards,
            localeId = TodayTestOverrides.currentLocaleId(),
            isSampleData = isSampleDatabase,
            installedBuild = resolveAppVersionInfo().third,
            syncingAtEnqueue = syncStatusState?.isSyncing == true,
            dataGenerationAtEnqueue = syncStatusState?.dataGeneration ?: lastLoadedDataGeneration
        )
        // Clear an old read error only when a new Today request begins (Codex comment 8192414414),
        // never from an unrelated settings reload finishing after a failed page read.
        if (!privacyModeActive && todaySnapshotState?.emptyState == "privacy_mode") {
            todayLoadErrorState = null
            staleReadWarningState = null
        }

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
            val readStartFoldSeq = foldOverlay.captureReadFoldSeq()
            val delayMs = TodayTestOverrides.loadDelayMs
            if (delayMs > 0L) {
                try {
                    Thread.sleep(delayMs)
                } catch (_: InterruptedException) {
                }
            }
            SleepTimesPersistence.awaitPending()
            val result = engineClient.todayPage(
                storageDir = filesDir.absolutePath,
                dbPath = next.dbPath,
                dayIso = next.dayIso,
                timeZoneId = next.timeZoneId,
                nowUnixSeconds = next.nowUnixSeconds,
                momentNowUnixSeconds = next.momentNowUnixSeconds,
                heldNeedMinutes = next.heldNeedMinutes,
                holdEmptyNeed = next.holdEmptyNeed,
                use24HourClock = next.use24HourClock,
                useImperialUnits = next.useImperialUnits,
                alwaysOpen = next.alwaysOpen,
                localeId = next.localeId,
                isSampleData = next.isSampleData,
                installedBuild = next.installedBuild
            )
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    applyTodayResult(
                        requestId = next.requestId,
                        readStartFoldSeq = readStartFoldSeq,
                        result = result,
                        syncingAtEnqueue = next.syncingAtEnqueue,
                        dataGenerationAtEnqueue = next.dataGenerationAtEnqueue
                    )
                    if (syncStatusState?.isSyncing != true) {
                        isRefreshingToday = false
                        isRefreshingRing = false
                    }
                }
            }
        }
    }

    private fun applyTodayResult(
        requestId: Long,
        readStartFoldSeq: Long,
        result: EngineResult<TodayPageSnapshot>,
        reconcileSync: Boolean = true,
        preserveClockSelection: Boolean = false,
        syncingAtEnqueue: Boolean = syncStatusState?.isSyncing == true,
        dataGenerationAtEnqueue: Int = syncStatusState?.dataGeneration ?: lastLoadedDataGeneration
    ): Boolean {
        when (result) {
            is EngineResult.Success -> {
                val rawSnap = result.data
                if (!coordinator.shouldApply(requestId, rawSnap)) return false
                // Round 4 Point 1 & Round 5 Point 2: Re-check disk + persistence protection before
                // applying Today; if disk already says Privacy is off, drop a stale privacy_mode
                // read so it cannot re-cover the screen, while still taking its fresher "Synced"
                // text and clearing pendingDaySwitch so Today does not stay dimmed.
                val coveredNow = refreshPrivacyProtectionFromDiskAndMemory()
                // Leftover #7: Always capture the freshest "Synced" timestamp even when Today is
                // dropped (stale privacy_mode) or retained on a read error so Ring's header updates.
                rawSnap.ringBattery?.lastSyncedText?.let { latestLastSyncedText = it }
                if (!coveredNow && rawSnap.emptyState == "privacy_mode") {
                    pendingDaySwitch = false
                    return false
                }
                if (TodayStateLogic.shouldRetainReadablePageOnReadError(todaySnapshotState, rawSnap)) {
                    pendingDaySwitch = false
                    staleReadWarningState = rawSnap.syncProblemText
                        ?: rawSnap.emptyMessage
                        ?: "Couldn't read your ring data just now. Showing your last loaded page."
                    return false
                }
                // Point 2: Overlay any pending fold tap not yet seen by this read, respecting forced-open cards.
                val snap = foldOverlay.applyToSnapshot(rawSnap, readStartFoldSeq)
                val wasInitialPageLoaded = initialPageLoaded
                initialPageLoaded = true
                lastAppliedIsSyncing = syncingAtEnqueue
                lastAppliedDataGeneration = dataGenerationAtEnqueue
                pendingDaySwitch = false
                todayLoadErrorState = null
                staleReadWarningState = null
                todaySnapshotState = snap
                lastTodaySnapshot = snap
                lastGoodRingBattery = TodayStateLogic.updateLastGoodRingBattery(
                    currentLastGood = lastGoodRingBattery,
                    incomingEmptyState = snap.emptyState,
                    incomingBattery = snap.ringBattery
                )
                snap.ringBattery?.let { latestRingBattery = it }
                lastError = null
                if (snap.emptyState == null) {
                    lastScores = snap.toDayScores()
                }
                // Capture the held sleep need (including "none" = null!) once per appearance/day (Point 4),
                // but NEVER from a stale pre-midnight startup result when clock/day already changed (Small S5).
                if (TodayStateLogic.shouldCaptureHeldNeed(
                        preserveClockSelection = preserveClockSelection,
                        emptyState = snap.emptyState,
                        heldNeedDayIso = heldNeedDayIso,
                        snapTodayIso = snap.todayIso
                    )
                ) {
                    heldNeedDayIso = snap.todayIso
                    heldNeedMinutes = snap.momentSleepNeedMinutes
                }
                if (!preserveClockSelection) {
                    // Normalize requestedDayIso so viewing Today is ALWAYS stored as null (Point 3 & Addition F).
                    requestedDayIso = TodayStateLogic.normalizeRequestedDayAfterLoad(
                        requestedDayIso = requestedDayIso,
                        snapTodayIso = snap.todayIso,
                        snapSelectedIso = snap.selectedIso
                    )
                    val prevDay = lastObservedDayIso
                    val prevMoment = lastObservedMoment
                    lastObservedDayIso = snap.todayIso
                    lastObservedMoment = snap.moment
                    if (prevDay.isNotEmpty() && prevDay != snap.todayIso) {
                        nightNumbersDay = null
                        morningOpen = false
                        if (!snap.isToday) {
                            requestedDayIso = null
                            enqueueTodayReload()
                        }
                    } else if (prevMoment != null && prevMoment != snap.moment) {
                        morningOpen = false
                    }
                }
                if (reconcileSync && !wasInitialPageLoaded && syncInitialized) {
                    reconcileSyncStatusAfterInitialLoad()
                }
                return true
            }
            is EngineResult.Failure -> {
                if (!coordinator.shouldApplyError(requestId)) return false
                pendingDaySwitch = false
                lastError = result.error
                if (todaySnapshotState == null || todaySnapshotState?.emptyState == "privacy_mode") {
                    todayLoadErrorState = result.error
                }
                return false
            }
        }
    }

    private fun selectDay(dayIso: String) {
        val snap = todaySnapshotState
        val normalized = if (dayIso.isBlank() || (snap != null && dayIso == snap.todayIso)) null else dayIso
        val targetIso = normalized ?: snap?.todayIso
        pendingDaySwitch = (snap != null && targetIso != null && targetIso != snap.selectedIso)
        requestedDayIso = normalized
        morningOpen = false
        holdMoment(reload = true)
    }

    private fun moveDay(delta: Int) {
        val snap = todaySnapshotState ?: return
        val days = snap.availableDays
        // Point 1: requestedDayIso == null means Today was asked for, so even while Today is still
        // loading over an earlier day, swiping back counts from todayIso rather than skipping a day!
        val anchorIso = TodayStateLogic.resolveSwipeAnchorIso(
            requestedDayIso = requestedDayIso,
            todayIso = snap.todayIso,
            selectedIso = snap.selectedIso,
            availableDayIsos = days.map { it.iso }
        )
        val idx = days.indexOfFirst { it.iso == anchorIso }
        if (idx < 0) return
        val targetIdx = idx + delta
        if (targetIdx !in days.indices) return
        selectDay(days[targetIdx].iso)
    }

    private fun toggleCardFold(cardKey: String) {
        // Flip the slot immediately on the UI thread with zero DB read (Point 7), track it in
        // `foldOverlay` so an in-flight read cannot undo it (Point 2), and persist on process-scoped
        // `FoldPersistence` so closing/rotating the Activity never drops the save (Addition A).
        val current = todaySnapshotState ?: return
        val target = current.slots.firstOrNull { it.key == cardKey }
        if (target == null || !target.foldable) return
        val desiredOpen = !target.isOpen
        if (desiredOpen && refreshPrivacyProtectionFromDiskAndMemory()) {
            return
        }
        val toggleId = foldOverlay.recordToggle(cardKey, desiredOpen)
        val updated = current.copy(
            slots = current.slots.map { s ->
                if (s.key == cardKey) s.copy(isOpen = desiredOpen) else s
            }
        )
        todaySnapshotState = updated
        lastTodaySnapshot = updated

        val storageDir = filesDir.absolutePath
        val client = engineClient
        FoldPersistence.submit {
            val toggled = client.toggleCardFold(storageDir, cardKey)
            if (toggled is EngineResult.Success) {
                val targetOpen = foldOverlay.latestDesiredOpen(cardKey) ?: desiredOpen
                if (TodayStateLogic.needsFoldReconciliation(toggled.data.isOpen, targetOpen)) {
                    // An earlier write failed on disk so flipping landed on the opposite boolean;
                    // toggle once more to reconcile disk truth with the user's latest intent.
                    val reconciled = client.toggleCardFold(storageDir, cardKey)
                    if (reconciled is EngineResult.Success && reconciled.data.isOpen == targetOpen) {
                        foldOverlay.markPersisted(cardKey, toggleId)
                    } else {
                        foldOverlay.markFailed(cardKey, toggleId)
                        runOnUiThread {
                            if (!isFinishing && !isDestroyed) {
                                enqueueTodayReload()
                            }
                        }
                    }
                } else {
                    foldOverlay.markPersisted(cardKey, toggleId)
                }
            } else {
                foldOverlay.markFailed(cardKey, toggleId)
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
        val plan = TodayStateLogic.planPullToRefresh(
            syncInitialized = syncInitialized,
            initialPageLoaded = initialPageLoaded
        )
        if (plan.retryStartup) {
            // Round 2 Point 10 & Round 3 Point 1: If either sync init or the initial page read
            // failed, pull retries startup while keeping any readable page & held moment intact.
            runInitialStartup(isRetry = true, preserveHeldMoment = plan.preserveHeldMoment)
            return
        }
        val status = syncStatusState
        if (status?.hasRing == true && !status.isSyncing && !status.isFinding) {
            onSyncClicked()
        }
        // Point 4: Pull to refresh keeps the held moment clock and sleep need untouched (matches TodayView.swift).
        enqueueTodayReload()
    }

    private fun onPullToRefreshTrends() {
        isRefreshingTrends = true
        val plan = TodayStateLogic.planPullToRefresh(
            syncInitialized = syncInitialized,
            initialPageLoaded = initialPageLoaded
        )
        if (plan.retryStartup) {
            runInitialStartup(isRetry = true, preserveHeldMoment = plan.preserveHeldMoment)
            return
        }
        val status = syncStatusState
        if (status?.hasRing == true && !status.isSyncing && !status.isFinding) {
            onSyncClicked()
        }
        enqueueTrendsReload()
    }

    private fun onPullToRefreshRing() {
        isRefreshingRing = true
        val plan = TodayStateLogic.planPullToRefresh(
            syncInitialized = syncInitialized,
            initialPageLoaded = initialPageLoaded
        )
        if (plan.retryStartup) {
            runInitialStartup(isRetry = true, preserveHeldMoment = plan.preserveHeldMoment)
            return
        }
        val status = syncStatusState
        if (status?.canSync == true) {
            onSyncClicked()
        }
        enqueueTodayReload()
        enqueueRingBatteryReload()
        if (trendsSnapshotState != null) {
            enqueueTrendsReload()
        }
    }

    private fun enqueueTrendsReload() {
        val dbPath = activeDbPath.ifBlank { RaavuSyncHost.syncDatabasePath(applicationContext) }
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val nowSec = effectiveNowUnixSeconds()
        val params = TrendsLoadParams(
            requestId = trendsCoordinator.beginRequest(),
            dbPath = dbPath,
            rangeDays = trendsRangeDays,
            timeZoneId = tzId,
            nowUnixSeconds = nowSec,
            use24HourClock = resolveUse24HourClock(),
            useImperialUnits = resolveUseImperialUnits(),
            localeId = TodayTestOverrides.currentLocaleId(),
            isSampleData = isSampleDatabase
        )
        // Clear an old read error only when a new Trends request begins (Codex comment 8192414414),
        // never from an unrelated settings reload finishing after a failed page read.
        if (!privacyModeActive && trendsSnapshotState?.emptyState == "privacy_mode") {
            trendsLoadErrorState = null
            trendsStaleWarningState = null
        }
        val shouldStartWorker: Boolean
        synchronized(reloadLock) {
            pendingTrendsReload = params
            if (trendsReloadRunning) {
                shouldStartWorker = false
            } else {
                trendsReloadRunning = true
                shouldStartWorker = true
            }
        }
        if (shouldStartWorker) {
            worker.execute { drainTrendsReloadQueue() }
        }
    }

    private fun drainTrendsReloadQueue() {
        while (true) {
            val next: TrendsLoadParams = synchronized(reloadLock) {
                val p = pendingTrendsReload
                pendingTrendsReload = null
                if (p == null) {
                    trendsReloadRunning = false
                    return
                }
                p
            }
            SleepTimesPersistence.awaitPending()
            val result = engineClient.trendsPage(
                storageDir = filesDir.absolutePath,
                dbPath = next.dbPath,
                rangeDays = next.rangeDays,
                timeZoneId = next.timeZoneId,
                nowUnixSeconds = next.nowUnixSeconds,
                use24HourClock = next.use24HourClock,
                useImperialUnits = next.useImperialUnits,
                localeId = next.localeId,
                isSampleData = next.isSampleData
            )
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    applyTrendsResult(next.requestId, result)
                    if (syncStatusState?.isSyncing != true) {
                        isRefreshingTrends = false
                    }
                }
            }
        }
    }

    private fun applyTrendsResult(requestId: Long, result: EngineResult<TrendsPageSnapshot>) {
        when (result) {
            is EngineResult.Success -> {
                val snap = result.data
                if (!trendsCoordinator.shouldApply(requestId, snap)) return
                // Round 4 Point 1 & Round 5 Point 2: Re-check disk + persistence protection before
                // applying Trends; if disk already says Privacy is off, drop a stale privacy_mode
                // read so it cannot re-cover the screen, while still capturing its "Synced" text.
                val coveredNow = refreshPrivacyProtectionFromDiskAndMemory()
                // Leftover #7: Always capture the freshest "Synced" timestamp even when Trends is
                // dropped or retained on busy/cannot_open_data so Ring's header updates past midnight.
                snap.ringBattery?.lastSyncedText?.let { latestLastSyncedText = it }
                if (!coveredNow && snap.emptyState == "privacy_mode") {
                    return
                }
                if (TodayStateLogic.shouldRetainReadableTrendsOnBusy(trendsSnapshotState, snap)) {
                    // Round 2 Small #3: StoreError.busy must not replace a readable Trends page.
                    return
                }
                if (TodayStateLogic.shouldRetainReadableTrendsOnReadError(trendsSnapshotState, snap)) {
                    trendsStaleWarningState = snap.syncProblemText
                        ?: snap.emptyMessage
                        ?: "Couldn't read your ring data just now. Showing your last loaded trends."
                    return
                }
                trendsLoadErrorState = null
                trendsStaleWarningState = null
                trendsSnapshotState = snap
                lastTrendsSnapshot = snap
                lastGoodRingBattery = TodayStateLogic.updateLastGoodRingBattery(
                    currentLastGood = lastGoodRingBattery,
                    incomingEmptyState = snap.emptyState,
                    incomingBattery = snap.ringBattery
                )
                snap.ringBattery?.let { latestRingBattery = it }
            }
            is EngineResult.Failure -> {
                if (!trendsCoordinator.shouldApplyError(requestId)) return
                if (trendsSnapshotState == null || trendsSnapshotState?.emptyState == "privacy_mode") {
                    trendsLoadErrorState = result.error
                    trendsStaleWarningState = null
                } else {
                    trendsStaleWarningState = "Couldn't read your ring data just now. Pull down to try again."
                }
            }
        }
    }

    private fun enqueueRingBatteryReload() {
        val dbPath = activeDbPath.ifBlank { RaavuSyncHost.syncDatabasePath(applicationContext) }
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val nowSec = effectiveNowUnixSeconds()
        val use24h = resolveUse24HourClock()
        val localeId = TodayTestOverrides.currentLocaleId()
        val storageDir = filesDir.absolutePath
        val seq = synchronized(reloadLock) {
            ringBatteryRequestSeq += 1L
            ringBatteryRequestSeq
        }
        val client = engineClient
        worker.execute {
            val result = client.ringBattery(
                storageDir = storageDir,
                dbPath = dbPath,
                timeZoneId = tzId,
                nowUnixSeconds = nowSec,
                use24HourClock = use24h,
                localeId = localeId
            )
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    val isLatest = synchronized(reloadLock) { seq == ringBatteryRequestSeq }
                    if (isLatest && result is EngineResult.Success) {
                        val batt = result.data
                        latestLastSyncedText = batt.lastSyncedText
                        lastGoodRingBattery = TodayStateLogic.updateLastGoodRingBattery(
                            currentLastGood = lastGoodRingBattery,
                            incomingEmptyState = if (batt.fromDatabase) null else "cannot_open_data",
                            incomingBattery = batt
                        )
                        latestRingBattery = batt
                    }
                    if (syncStatusState?.isSyncing != true) {
                        isRefreshingRing = false
                    }
                }
            }
        }
    }

    private fun markWeekSeen(weekEnd: String) {
        val storageDir = filesDir.absolutePath
        val client = engineClient
        worker.execute {
            client.markWeekSeen(storageDir, weekEnd)
        }
    }

    private fun resolveAppVersionInfo(): Triple<String, String, String> {
        return try {
            val info = packageManager.getPackageInfo(packageName, 0)
            val versionName = info.versionName?.takeIf { it.isNotBlank() } ?: "0.7.5"
            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            val installed = TodayTestOverrides.installedBuildOverride
                ?: "$versionName-$versionCode-${info.lastUpdateTime}"
            Triple(versionName, versionCode.toString(), installed)
        } catch (_: Exception) {
            val installed = TodayTestOverrides.installedBuildOverride ?: "0.7.5-1"
            Triple("0.7.5", "1", installed)
        }
    }

    private fun applyPrivacyWindowProtection(enabled: Boolean) {
        val secure = enabled || anyPasswordDialogOpen
        if (secure) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(!secure)
        }
    }

    private fun updateWindowSecurityFlag() {
        applyPrivacyWindowProtection(privacyModeActive)
    }

    private fun dismissSensitiveSheetsForPrivacy() {
        showSleepTimesSheet = false
        sleepTimesDayIso = null
        sleepTimesPickedStartIso = null
        sleepTimesPickedEndIso = null
        sleepTimeChoicesState = null
        sleepTimesLoading = false
        sleepTimesSaving = false
        sleepTimesError = null
        showExampleMorningSheet = false
        showFeatureNewsSheet = false
        featureNewsItems = emptyList()
        restoredFeatureNewsIds = emptyList()
    }

    private fun enqueueSettingsReload() {
        val storageDir = filesDir.absolutePath
        val (versionName, buildNumber, _) = resolveAppVersionInfo()
        val use24h = resolveUse24HourClock()
        val useImperial = resolveUseImperialUnits()
        val localeId = TodayTestOverrides.currentLocaleId()
        val seq = synchronized(reloadLock) {
            settingsRequestSeq += 1L
            settingsRequestSeq
        }
        val client = engineClient
        worker.execute {
            SettingsPersistence.awaitPending()
            val builtAtRev = RaavuSyncHost.latestStatus?.revision ?: -1L
            val res = client.settingsSnapshot(
                storageDir = storageDir,
                appVersion = versionName,
                buildNumber = buildNumber,
                use24HourClock = use24h,
                phoneUseImperial = useImperial,
                localeId = localeId,
                timeZoneId = TodayTestOverrides.currentTimeZoneId()
            )
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    applySettingsResult(
                        seq = seq,
                        result = res,
                        fromInitialLaunch = false,
                        builtAtSyncRevision = builtAtRev
                    )
                }
            }
        }
    }

    private fun resetSettings(keepSetupCompleted: Boolean) {
        updateSettings(
            patch = JSONObject()
                .put("action", "reset_settings")
                .put("keepSetupCompleted", keepSetupCompleted),
            reloadPages = true,
            resetHeldMoment = true,
            isResetAction = true,
            changeKind = SettingsPersistence.ChangeKind.RESET
        )
    }

    /**
     * Checks the settings file on disk plus live `SettingsPersistence` state (NEVER the cached
     * `settingsSnapshotState?.privacyMode`) and immediately arms/updates `FLAG_SECURE`, recents
     * protection, and sheet dismissal before any cached page can draw (Round 3 Point 2).
     */
    private fun refreshPrivacyProtectionFromDiskAndMemory(): Boolean {
        val reason = SettingsPersistence.effectiveInitialPrivacyReason(filesDir)
        privacyCoverReasonState = reason
        val effectivePrivacy = reason.isCovered
        privacyModeActive = effectivePrivacy
        applyPrivacyWindowProtection(effectivePrivacy)
        if (effectivePrivacy) {
            dismissSensitiveSheetsForPrivacy()
        }
        return effectivePrivacy
    }

    private fun resolveEffectivePrivacyReason(persistedPrivacy: Boolean): PrivacyCoverReason = when {
        SettingsPersistence.isPrivacyActivationPending() -> PrivacyCoverReason.SAVING
        SettingsPersistence.isPrivacyActivationFailed() -> PrivacyCoverReason.SAVE_FAILED
        else -> {
            val diskReason = EarlyPrivacyModeReader.readPrivacyCoverReasonSync(filesDir)
            if (diskReason.isCovered) {
                diskReason
            } else if (persistedPrivacy) {
                PrivacyCoverReason.ENABLED
            } else {
                PrivacyCoverReason.NONE
            }
        }
    }

    private fun syncFailureStateFromPersistence(
        state: SettingsPersistence.PersistenceSnapshot = SettingsPersistence.currentState()
    ) {
        settingsSaveErrorState = state.displayMessage
        settingsSaveErrorOffersReset = state.offersReset
        settingsSaveErrorPrivacyFailed = state.privacyActivationFailed
        privacyRetryInFlight = SettingsPersistence.isPrivacyActivationPending()
        displayedSettingsFailureSeq = if (state.latestFailureSeq > 0L) state.latestFailureSeq else null
    }

    private fun dismissSettingsSaveError() {
        SettingsPersistence.clearDismissibleFailures(upToSeq = displayedSettingsFailureSeq)
        syncFailureStateFromPersistence()
    }

    private fun retryPrivacyModeOn() {
        if (privacyRetryInFlight || SettingsPersistence.isPrivacyActivationPending()) return
        privacyRetryInFlight = true
        privacyCoverReasonState = PrivacyCoverReason.SAVING
        privacyModeActive = true
        applyPrivacyWindowProtection(true)
        dismissSensitiveSheetsForPrivacy()
        updateSettings(
            patch = JSONObject().put("privacyMode", true),
            reloadPages = true,
            activatingPrivacy = true,
            changeKind = SettingsPersistence.ChangeKind.PRIVACY_ON
        )
    }

    private fun leavePrivacyModeOff() {
        if (privacyRetryInFlight || SettingsPersistence.isPrivacyActivationPending()) return
        SettingsPersistence.clearPrivacyActivationFailure()
        EarlyPrivacyModeReader.clearPrivacyMarkerIfSettingsAllowUncovered(filesDir)
        syncFailureStateFromPersistence()
        // Round 3 Point 2: Always check the settings file on disk, NEVER cached settingsSnapshotState!
        refreshPrivacyProtectionFromDiskAndMemory()
        enqueueSettingsReload()
        enqueueTodayReload()
        if (trendsSnapshotState != null || selectedTab == AppTab.TRENDS) {
            enqueueTrendsReload()
        }
    }

    private fun updateSettings(
        patch: JSONObject,
        reloadPages: Boolean,
        resetHeldMoment: Boolean = false,
        activatingPrivacy: Boolean = false,
        isResetAction: Boolean = false,
        changeKind: SettingsPersistence.ChangeKind = when {
            isResetAction -> SettingsPersistence.ChangeKind.RESET
            activatingPrivacy -> SettingsPersistence.ChangeKind.PRIVACY_ON
            else -> SettingsPersistence.ChangeKind.OTHER
        }
    ) {
        val storageDir = filesDir.absolutePath
        val (versionName, buildNumber, _) = resolveAppVersionInfo()
        val use24h = resolveUse24HourClock()
        val useImperial = resolveUseImperialUnits()
        val localeId = TodayTestOverrides.currentLocaleId()
        patch.put("appVersion", versionName)
        patch.put("buildNumber", buildNumber)
        patch.put("use24HourClock", use24h)
        patch.put("phoneUseImperial", useImperial)
        patch.put("localeId", localeId)
        patch.put("timeZoneId", TodayTestOverrides.currentTimeZoneId())
        val patchJson = patch.toString()
        synchronized(reloadLock) {
            settingsRequestSeq += 1L
        }
        val client = engineClient
        // Points 2, 14 & Round 3 Points 1 & 5: Persist off the Activity's read worker on
        // process-scoped SettingsPersistence (the single source of truth while the process lives).
        SettingsPersistence.submitUpdate(
            activatingPrivacy = activatingPrivacy,
            reloadPages = reloadPages,
            resetHeldMoment = resetHeldMoment,
            isResetAction = isResetAction,
            changeKind = changeKind
        ) {
            client.updateSettings(storageDir = storageDir, patchJson = patchJson)
        }
    }

    private fun applySettingsPersistenceOutcome(outcome: SettingsPersistence.Outcome): Boolean {
        var appliedSuccess = false
        when (val res = outcome.result) {
            is EngineResult.Success -> {
                appliedSuccess = applySettingsResult(
                    seq = -1L,
                    result = res,
                    fromInitialLaunch = false,
                    fromPersistence = true,
                    persistenceState = outcome.persistenceState
                )
            }
            is EngineResult.Failure -> {
                outcome.latestSuccessSnapshot?.let { prevSnap ->
                    appliedSuccess = applySettingsResult(
                        seq = -1L,
                        result = EngineResult.Success(prevSnap),
                        fromInitialLaunch = false,
                        fromPersistence = true,
                        persistenceState = outcome.persistenceState
                    )
                }
                applySettingsResult(
                    seq = -1L,
                    result = res,
                    fromInitialLaunch = false,
                    fromPersistence = true,
                    persistenceState = outcome.persistenceState,
                    wakeSyncReloadNeeded = outcome.wakeSyncReloadNeeded
                )
            }
        }
        // Round 3 Point 5: Even when a later edit in the same burst succeeded or failed with another
        // code, never drop a wake_sync_save_failed reload!
        if (outcome.wakeSyncReloadNeeded && outcome.result is EngineResult.Success) {
            enqueueSettingsReload()
            holdMoment(reload = true)
            if (trendsSnapshotState != null || selectedTab == AppTab.TRENDS) {
                enqueueTrendsReload()
            }
        }
        return appliedSuccess
    }

    private fun applySettingsResult(
        seq: Long,
        result: EngineResult<SettingsSnapshot>,
        fromInitialLaunch: Boolean,
        fromPersistence: Boolean = false,
        builtAtSyncRevision: Long? = null,
        persistenceState: SettingsPersistence.PersistenceSnapshot? = null,
        wakeSyncReloadNeeded: Boolean = false
    ): Boolean {
        if (fromPersistence) {
            synchronized(reloadLock) {
                settingsRequestSeq += 1L
            }
        } else {
            val isLatest = synchronized(reloadLock) { seq == settingsRequestSeq }
            if (!isLatest) return false
        }
        val livePersistence = persistenceState ?: SettingsPersistence.currentState()
        when (result) {
            is EngineResult.Success -> {
                val snap = result.data
                val wasShowingSetup = settingsSnapshotState?.setup?.isShown == true
                syncFailureStateFromPersistence(livePersistence)
                settingsSnapshotState = snap
                lastSettingsSnapshot = snap
                if (builtAtSyncRevision != null) {
                    lastSettingsSyncRevision = builtAtSyncRevision
                } else if (fromPersistence) {
                    lastSettingsSyncRevision = RaavuSyncHost.latestStatus?.revision ?: lastSettingsSyncRevision
                }
                val effectiveReason = resolveEffectivePrivacyReason(snap.privacyMode)
                privacyCoverReasonState = effectiveReason
                val effectivePrivacy = effectiveReason.isCovered
                privacyModeActive = effectivePrivacy
                applyPrivacyWindowProtection(effectivePrivacy)
                if (effectivePrivacy) {
                    dismissSensitiveSheetsForPrivacy()
                }
                if (restoredFeatureNewsIds.isNotEmpty()) {
                    val idsToRestore = restoredFeatureNewsIds
                    restoredFeatureNewsIds = emptyList()
                    featureNewsCheckedOnLaunch = true
                    if (!snap.setup.isShown && !effectivePrivacy && snap.settingsProblemCode == null) {
                        val byId = snap.tour.pages.flatMap { it.features }.associateBy { it.id }
                        val resolved = idsToRestore.mapNotNull { byId[it] }
                        if (resolved.isNotEmpty()) {
                            featureNewsItems = resolved
                            showFeatureNewsSheet = true
                        }
                    }
                } else if (fromInitialLaunch && !featureNewsCheckedOnLaunch) {
                    featureNewsCheckedOnLaunch = true
                    if (!snap.setup.isShown &&
                        !effectivePrivacy &&
                        snap.settingsProblemCode == null &&
                        snap.tour.unseenFeatures.isNotEmpty()
                    ) {
                        featureNewsItems = snap.tour.unseenFeatures
                        showFeatureNewsSheet = true
                    }
                }
                if (wasShowingSetup && !snap.setup.isShown) {
                    // Leaving Setup for the main tabs: switch to ring.db if sync produced data and reload Today.
                    val syncDbPath = RaavuSyncHost.syncDatabasePath(applicationContext)
                    if (syncStatusState?.hasData == true &&
                        activeDbPath != syncDbPath &&
                        TodayTestOverrides.dbPathOverride == null
                    ) {
                        activeDbPath = syncDbPath
                        isSampleDatabase = false
                        sampleClockUnixSeconds = null
                        requestedDayIso = null
                    }
                    holdMoment(reload = true)
                    if (selectedTab == AppTab.TRENDS || trendsSnapshotState != null) {
                        enqueueTrendsReload()
                    }
                }
                return true
            }
            is EngineResult.Failure -> {
                // Round 3 Points 1, 2 & 5: Always project live SettingsPersistence failures and
                // recheck protection directly from the settings file on disk (never cached
                // settingsSnapshotState) BEFORE any cached page can draw!
                if (livePersistence.hasFailures) {
                    syncFailureStateFromPersistence(livePersistence)
                } else {
                    settingsSaveErrorState = result.error.message.ifBlank {
                        "That change couldn't be saved. Try again."
                    }
                    settingsSaveErrorOffersReset = SettingsPersistence.isResetEligibleCode(result.error.code)
                }
                val effectivePrivacy = refreshPrivacyProtectionFromDiskAndMemory()
                if (wakeSyncReloadNeeded || result.error.code == "wake_sync_save_failed") {
                    enqueueSettingsReload()
                    holdMoment(reload = true)
                    if (trendsSnapshotState != null || selectedTab == AppTab.TRENDS) {
                        enqueueTrendsReload()
                    }
                } else if (effectivePrivacy || SettingsPersistence.isResetEligibleCode(result.error.code)) {
                    // Refresh cached Today/Trends pages in the background while disk-backed cover is already up.
                    enqueueTodayReload()
                    if (trendsSnapshotState != null || selectedTab == AppTab.TRENDS) {
                        enqueueTrendsReload()
                    }
                }
                return false
            }
        }
    }

    private fun openAndroidAppSettings() {
        try {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", packageName, null)
            )
            startActivity(intent)
        } catch (_: Exception) {
            // Best-effort handoff to Android's app details screen.
        }
    }

    private fun openSleepTimes(dayIso: String, preservePicked: Boolean = false) {
        if (refreshPrivacyProtectionFromDiskAndMemory()) return
        val dbPath = activeDbPath.ifBlank { RaavuSyncHost.syncDatabasePath(applicationContext) }
        val storageDir = filesDir.absolutePath
        val use24h = resolveUse24HourClock()
        sleepTimesDayIso = dayIso
        if (!preservePicked) {
            sleepTimesPickedStartIso = null
            sleepTimesPickedEndIso = null
        }
        sleepTimeChoicesState = null
        sleepTimesError = null
        sleepTimesSaving = false
        sleepTimesLoading = true
        showSleepTimesSheet = true
        val seq = synchronized(reloadLock) {
            sleepTimesRequestSeq += 1L
            sleepTimesRequestSeq
        }
        val client = engineClient
        worker.execute {
            SleepTimesPersistence.awaitPending()
            val res = client.sleepTimeChoices(
                storageDir = storageDir,
                dbPath = dbPath,
                dayIso = dayIso,
                use24HourClock = use24h
            )
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    val isLatest = synchronized(reloadLock) { seq == sleepTimesRequestSeq }
                    if (isLatest && showSleepTimesSheet) {
                        // Round 4 Point 1: Re-check disk + persistence before accepting a late
                        // sleep times result; if covered, drop it, close sheet, and secure window.
                        if (refreshPrivacyProtectionFromDiskAndMemory()) {
                            return@runOnUiThread
                        }
                        sleepTimesLoading = false
                        when (res) {
                            is EngineResult.Success -> {
                                sleepTimeChoicesState = res.data
                                sleepTimesError = null
                            }
                            is EngineResult.Failure -> {
                                sleepTimeChoicesState = null
                                sleepTimesError = res.error.message
                            }
                        }
                    }
                }
            }
        }
    }

    private fun saveSleepTimes(startIso: String, endIso: String) {
        if (sleepTimesSaving || refreshPrivacyProtectionFromDiskAndMemory()) return
        val dayIso = sleepTimesDayIso ?: return
        val dbPath = activeDbPath.ifBlank { RaavuSyncHost.syncDatabasePath(applicationContext) }
        val storageDir = filesDir.absolutePath
        val use24h = resolveUse24HourClock()
        sleepTimesSaving = true
        sleepTimesError = null
        synchronized(reloadLock) {
            sleepTimesRequestSeq += 1L
        }
        val client = engineClient
        // Round 2 Addition C: Persist sleep times off the Activity's read worker so rotating or
        // closing the screen never drops the save, and a recreated page waits for it before reading.
        pendingSleepTimesSaveSeq = SleepTimesPersistence.submitCorrection(
            dayIso = dayIso,
            resetToRing = false
        ) {
            client.correctSleepTimes(
                storageDir = storageDir,
                dbPath = dbPath,
                dayIso = dayIso,
                startIso = startIso,
                endIso = endIso,
                resetToRing = false,
                use24HourClock = use24h
            )
        }
    }

    private fun useRingsSleepTimes() {
        if (sleepTimesSaving || refreshPrivacyProtectionFromDiskAndMemory()) return
        val dayIso = sleepTimesDayIso ?: return
        val dbPath = activeDbPath.ifBlank { RaavuSyncHost.syncDatabasePath(applicationContext) }
        val storageDir = filesDir.absolutePath
        val use24h = resolveUse24HourClock()
        sleepTimesSaving = true
        sleepTimesError = null
        synchronized(reloadLock) {
            sleepTimesRequestSeq += 1L
        }
        val client = engineClient
        pendingSleepTimesSaveSeq = SleepTimesPersistence.submitCorrection(
            dayIso = dayIso,
            resetToRing = true
        ) {
            client.correctSleepTimes(
                storageDir = storageDir,
                dbPath = dbPath,
                dayIso = dayIso,
                startIso = null,
                endIso = null,
                resetToRing = true,
                use24HourClock = use24h
            )
        }
    }

    private fun applySleepTimesPersistenceOutcome(outcome: SleepTimesPersistence.Outcome) {
        val coveredNow = refreshPrivacyProtectionFromDiskAndMemory()
        val matchesPending = pendingSleepTimesSaveSeq == outcome.seq
        if (matchesPending) {
            pendingSleepTimesSaveSeq = -1L
            sleepTimesSaving = false
        }
        if (coveredNow) {
            closeSleepTimesSheet()
            if (outcome.result is EngineResult.Success && outcome.result.data.saved) {
                enqueueTodayReload()
                if (trendsSnapshotState != null || selectedTab == AppTab.TRENDS) {
                    enqueueTrendsReload()
                }
            }
            return
        }
        when (val res = outcome.result) {
            is EngineResult.Success -> {
                val payload = res.data
                if (payload.saved) {
                    if (matchesPending || (showSleepTimesSheet && sleepTimesDayIso == outcome.dayIso)) {
                        closeSleepTimesSheet()
                    }
                    enqueueTodayReload()
                    if (trendsSnapshotState != null || selectedTab == AppTab.TRENDS) {
                        enqueueTrendsReload()
                    }
                } else if (matchesPending) {
                    payload.refreshedChoices?.let { sleepTimeChoicesState = it }
                    sleepTimesError = payload.errorMessage
                        ?: "That didn't save. Try again."
                }
            }
            is EngineResult.Failure -> {
                if (matchesPending) {
                    sleepTimesError = res.error.message.ifBlank { "That didn't save. Try again." }
                }
            }
        }
    }

    private fun closeSleepTimesSheet() {
        showSleepTimesSheet = false
        sleepTimesDayIso = null
        sleepTimesPickedStartIso = null
        sleepTimesPickedEndIso = null
        sleepTimeChoicesState = null
        sleepTimesLoading = false
        sleepTimesSaving = false
        sleepTimesError = null
        pendingSleepTimesSaveSeq = -1L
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

    private fun onTurnOnLoggingClicked() {
        val status = syncStatusState
        if (status != null && (status.isSyncing || status.isFinding)) return
        if (status?.pretendRingEnabled == true || RaavuSyncHost.hasBluetoothPermissions(this)) {
            RaavuSyncHost.turnOnLogging()
        } else {
            pendingPermissionAction = PendingAction.TURN_ON_LOGGING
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

    // MARK: - Part 4b Your backups, Restore & Delete all my data handlers

    private fun currentBackupDbPath(): String =
        TodayTestOverrides.dbPathOverride ?: RaavuSyncHost.syncDatabasePath(applicationContext)

    private fun applyDeleteAllStatus(status: DeleteAllStatusInfo) {
        val wasHiding = wasHidingForDeleteAll
        deleteAllStatusState = status
        wasHidingForDeleteAll = status.hidesApp
        if (status.hidesApp) {
            // Clear UI state while deletion hides the app so nothing stale remains in memory.
            showSettingsScreen = false
            showFeatureListScreen = false
            showDeleteAllPage = false
            showBackupPasswordCreate = false
            showBackupPasswordReenter = false
            showRestorePassword = false
            dismissSensitiveSheetsForPrivacy()
            todaySnapshotState = null
            trendsSnapshotState = null
            backupProblem = null
            backupLastTextOverride = null
            restoreResult = null
            pendingRestoreStaged?.cleanup()
            pendingRestoreStaged = null
            pendingRestoreInspection = null
            updateWindowSecurityFlag()
        } else if (wasHiding && status.state == "none") {
            // A restarted process just finished deleting everything and cleared the erase mark.
            // Reset UI state and run a clean fresh startup into Setup ("Do you have a ring?").
            selectedTab = AppTab.TODAY
            requestedDayIso = null
            nightNumbersDay = null
            morningOpen = false
            todaySnapshotState = null
            todayLoadErrorState = null
            trendsSnapshotState = null
            trendsLoadErrorState = null
            settingsSnapshotState = null
            syncStatusState = null
            syncInitErrorState = null
            lastGoodRingBattery = null
            latestRingBattery = null
            latestLastSyncedText = null
            syncInitialized = false
            initialPageLoaded = false
            coordinator.reset()
            refreshPrivacyProtectionFromDiskAndMemory()
            syncFailureStateFromPersistence()
            val startFormatKey = "${resolveUse24HourClock()}|${TodayTestOverrides.currentLocaleId()}|${TodayTestOverrides.currentTimeZoneId()}"
            RaavuSyncHost.addListener(syncStatusListener, expectedFormatKey = startFormatKey)
            registerClockReceiver()
            runInitialStartup(isRetry = false, preserveHeldMoment = false)
        }
    }

    private fun startDeleteAllAction(action: String) {
        val section = settingsSnapshotState?.deleteAll
        val unlockTitle = section?.title ?: "Delete all my data"
        val unlockSubtitle = section?.unlockReason ?: "Confirm that you want to delete all your data in Raavu."
        DeleteAllHost.performAction(
            context = applicationContext,
            activityProvider = { this },
            storageDir = filesDir,
            dbPath = currentBackupDbPath(),
            action = action,
            unlockTitle = unlockTitle,
            unlockSubtitle = unlockSubtitle
        )
    }

    private fun launchBackupFolderPicker() {
        val testUri = TodayTestOverrides.pickedBackupFolderUriOverride?.invoke()
        if (testUri != null) {
            handlePickedBackupFolder(testUri)
            return
        }
        backupFolderPicker.launch(null)
    }

    private fun handlePickedBackupFolder(uri: Uri) {
        if (deleteAllStatusState?.blocksWork == true || backupBusy) return
        if (uri.scheme == "content") {
            try {
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            } catch (_: SecurityException) {
            }
        }
        val appCtx = applicationContext
        val storageDir = filesDir.absolutePath
        val dbPath = currentBackupDbPath()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val allowLocal = TodayTestOverrides.allowLocalBackupFileUris
        backupBusy = true
        backupProblem = null
        backupWorker.execute {
            val folderName = RestoreFileStaging.folderDisplayName(appCtx, uri)
            val bridge = RestoreFileStaging.folderBridgeForUri(appCtx, uri.toString(), allowLocal)
            if (bridge == null) {
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) {
                        backupBusy = false
                        backupProblem = "Raavu can't reach that folder. Choose the folder again, or make a new one."
                    }
                }
                return@execute
            }
            val check = engineClient.checkBackupFolder(
                storageDir = storageDir,
                dbPath = dbPath,
                folderUri = uri.toString(),
                folderName = folderName,
                timeZoneId = tzId,
                folderHost = bridge
            )
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                when (check) {
                    is EngineResult.Failure -> {
                        backupBusy = false
                        backupProblem = check.error.message
                    }
                    is EngineResult.Success -> {
                        val payload = check.data
                        if (!payload.accepted) {
                            backupBusy = false
                            backupProblem = payload.problemMessage
                            return@runOnUiThread
                        }
                        backupLastTextOverride = null
                        enqueueSettingsReload()
                        if (!payload.readyForBackup) {
                            backupBusy = false
                            backupProblem = payload.problemMessage
                            return@runOnUiThread
                        }
                        if (!payload.hasRingData) {
                            backupBusy = false
                            backupProblem = "There's nothing to back up yet. Back up now works after this phone's first ring sync."
                            return@runOnUiThread
                        }
                        backupBusy = false
                        startBackupFlow(uri.toString())
                    }
                }
            }
        }
    }

    private fun triggerBackUpNow() {
        val folderUri = settingsSnapshotState?.backups?.folderUri
        if (folderUri.isNullOrBlank()) return
        startBackupFlow(folderUri)
    }

    private fun startBackupFlow(folderUriString: String) {
        if (deleteAllStatusState?.blocksWork == true || backupBusy || restoreBusy) return
        val appCtx = applicationContext
        val storageFile = filesDir
        val dbPath = currentBackupDbPath()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val use24h = resolveUse24HourClock()
        val localeId = TodayTestOverrides.currentLocaleId()
        val allowLocal = TodayTestOverrides.allowLocalBackupFileUris
        backupBusy = true
        backupProblem = null
        backupWorker.execute {
            val keyStore = BackupKeyStore()
            when (keyStore.status(storageFile)) {
                is BackupKeyStore.KeyStatus.NotSet -> {
                    runOnUiThread {
                        if (!isFinishing && !isDestroyed) {
                            backupBusy = false
                            pendingBackupFolderUri = folderUriString
                            backupPasswordCreateError = null
                            showBackupPasswordCreate = true
                            updateWindowSecurityFlag()
                        }
                    }
                    return@execute
                }
                is BackupKeyStore.KeyStatus.NeedsPasswordReentry -> {
                    runOnUiThread {
                        if (!isFinishing && !isDestroyed) {
                            backupBusy = false
                            pendingBackupFolderUri = folderUriString
                            backupPasswordReenterError = null
                            showBackupPasswordReenter = true
                            updateWindowSecurityFlag()
                        }
                    }
                    return@execute
                }
                is BackupKeyStore.KeyStatus.Ready -> {
                    when (val unwrappedRes = keyStore.unwrapForBackup(storageFile)) {
                        is BackupKeyStore.UnwrapResult.Success -> {
                            unwrappedRes.key.use { unwrapped ->
                                executeBackupWithKey(
                                    appCtx = appCtx,
                                    storageDir = storageFile.absolutePath,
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
                            runOnUiThread {
                                if (!isFinishing && !isDestroyed) {
                                    backupBusy = false
                                    pendingBackupFolderUri = folderUriString
                                    backupPasswordCreateError = null
                                    showBackupPasswordCreate = true
                                    updateWindowSecurityFlag()
                                }
                            }
                        }
                        is BackupKeyStore.UnwrapResult.NeedsPasswordReentry -> {
                            runOnUiThread {
                                if (!isFinishing && !isDestroyed) {
                                    backupBusy = false
                                    pendingBackupFolderUri = folderUriString
                                    backupPasswordReenterError = null
                                    showBackupPasswordReenter = true
                                    updateWindowSecurityFlag()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private fun executeBackupWithKey(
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
        val bridge = RestoreFileStaging.folderBridgeForUri(appCtx, folderUriString, allowLocal)
        if (bridge == null) {
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    backupBusy = false
                    backupProblem = "Raavu can't reach your backups folder. Tap Choose another folder and pick it again."
                }
            }
            return
        }
        val res = engineClient.runBackup(
            storageDir = storageDir,
            dbPath = dbPath,
            timeZoneId = tzId,
            use24HourClock = use24h,
            localeId = localeId,
            keyBytes = keyBytes,
            saltBytes = saltBytes,
            rounds = rounds,
            folderHost = bridge,
            sealerHost = JcaBackupSealerCallbacks()
        )
        runOnUiThread {
            if (isFinishing || isDestroyed) return@runOnUiThread
            backupBusy = false
            when (res) {
                is EngineResult.Failure -> {
                    backupProblem = res.error.message
                }
                is EngineResult.Success -> {
                    val data = res.data
                    if (data.saved) {
                        backupProblem = null
                        backupLastTextOverride = data.lastBackupText
                    } else {
                        backupProblem = data.problemMessage
                    }
                    enqueueSettingsReload()
                }
            }
        }
    }

    private fun submitNewBackupPassword(passwordChars: CharArray) {
        val folderUri = pendingBackupFolderUri ?: settingsSnapshotState?.backups?.folderUri
        if (folderUri.isNullOrBlank()) {
            passwordChars.fill('\u0000')
            showBackupPasswordCreate = false
            updateWindowSecurityFlag()
            return
        }
        val appCtx = applicationContext
        val storageFile = filesDir
        val dbPath = currentBackupDbPath()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val use24h = resolveUse24HourClock()
        val localeId = TodayTestOverrides.currentLocaleId()
        val allowLocal = TodayTestOverrides.allowLocalBackupFileUris
        val saveFailedText = settingsSnapshotState?.backups?.passwordSaveFailed
            ?: "Raavu couldn't lock the backup key in Android's keystore just now. Nothing was saved. Try again."
        backupBusy = true
        backupPasswordCreateError = null
        backupWorker.execute {
            val unwrapped = try {
                BackupKeyStore().setNewPassword(storageFile, passwordChars)
            } catch (_: Throwable) {
                null
            } finally {
                passwordChars.fill('\u0000')
            }
            if (unwrapped == null) {
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) {
                        backupBusy = false
                        backupPasswordCreateError = saveFailedText
                    }
                }
                return@execute
            }
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    showBackupPasswordCreate = false
                    backupPasswordCreateError = null
                    pendingBackupFolderUri = null
                    updateWindowSecurityFlag()
                }
            }
            unwrapped.use { key ->
                executeBackupWithKey(
                    appCtx = appCtx,
                    storageDir = storageFile.absolutePath,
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

    private fun submitReenterBackupPassword(passwordChars: CharArray) {
        val folderUri = pendingBackupFolderUri ?: settingsSnapshotState?.backups?.folderUri
        if (folderUri.isNullOrBlank()) {
            passwordChars.fill('\u0000')
            showBackupPasswordReenter = false
            updateWindowSecurityFlag()
            return
        }
        val appCtx = applicationContext
        val storageFile = filesDir
        val dbPath = currentBackupDbPath()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val use24h = resolveUse24HourClock()
        val localeId = TodayTestOverrides.currentLocaleId()
        val allowLocal = TodayTestOverrides.allowLocalBackupFileUris
        val wrongText = settingsSnapshotState?.backups?.passwordReenterWrong
            ?: "That password doesn't match the backup password saved earlier. Try again, or choose a new password for future backups."
        val saveFailedText = settingsSnapshotState?.backups?.passwordSaveFailed
            ?: "Raavu couldn't lock the backup key in Android's keystore just now. Nothing was saved. Try again."
        backupBusy = true
        backupPasswordReenterError = null
        backupWorker.execute {
            val outcome = try {
                BackupKeyStore().reenterExistingPassword(storageFile, passwordChars)
            } finally {
                passwordChars.fill('\u0000')
            }
            when (outcome) {
                is BackupKeyStore.ReentryResult.Success -> {
                    runOnUiThread {
                        if (!isFinishing && !isDestroyed) {
                            showBackupPasswordReenter = false
                            backupPasswordReenterError = null
                            pendingBackupFolderUri = null
                            updateWindowSecurityFlag()
                        }
                    }
                    outcome.key.use { key ->
                        executeBackupWithKey(
                            appCtx = appCtx,
                            storageDir = storageFile.absolutePath,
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
                    runOnUiThread {
                        if (!isFinishing && !isDestroyed) {
                            backupBusy = false
                            backupPasswordReenterError = wrongText
                        }
                    }
                }
                is BackupKeyStore.ReentryResult.Failed -> {
                    runOnUiThread {
                        if (!isFinishing && !isDestroyed) {
                            backupBusy = false
                            backupPasswordReenterError = outcome.message.ifBlank { saveFailedText }
                        }
                    }
                }
            }
        }
    }

    private fun stopBackupsNow() {
        if (deleteAllStatusState?.blocksWork == true || backupBusy) return
        val storageDir = filesDir.absolutePath
        backupBusy = true
        backupWorker.execute {
            val res = engineClient.stopBackups(storageDir)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                backupBusy = false
                if (res is EngineResult.Success && res.data.stopped) {
                    backupProblem = null
                    backupLastTextOverride = null
                    enqueueSettingsReload()
                } else if (res is EngineResult.Success && res.data.message != null) {
                    backupProblem = res.data.message
                }
            }
        }
    }

    private fun launchRestoreFilePicker() {
        val testUri = TodayTestOverrides.pickedRestoreFileUriOverride?.invoke()
        if (testUri != null) {
            handlePickedRestoreFile(testUri)
            return
        }
        restoreFilePicker.launch(arrayOf("*/*"))
    }

    private fun handlePickedRestoreFile(uri: Uri) {
        if (deleteAllStatusState?.blocksWork == true || restoreBusy || backupBusy) return
        val appCtx = applicationContext
        val storageDir = filesDir.absolutePath
        val dbPath = currentBackupDbPath()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        val backupsWording = settingsSnapshotState?.backups
        val unlockTitle = backupsWording?.restoreButtonTitle ?: "Restore from a backup"
        val unlockReason = backupsWording?.restoreUnlockReason ?: "Confirm that you want to restore a backup into Raavu."
        val notConfirmedText = backupsWording?.restoreNotConfirmed ?: "Not confirmed, so nothing was changed."
        val promptUnavailableText = backupsWording?.restorePromptUnavailable
            ?: "Android couldn't show the screen-lock prompt just now, so nothing was changed. Try again."
        val copyFailedText = backupsWording?.restoreCopyFailed ?: "Raavu couldn't read that backup file. Nothing was changed. Try again."

        restoreBusy = true
        restoreResult = null
        backupWorker.execute {
            val confirmOutcome = DeviceLockPrompt.confirmBlocking(
                activityProvider = { this },
                context = appCtx,
                title = unlockTitle,
                subtitle = unlockReason
            )
            if (confirmOutcome != local.example.raavu.backup.LockConfirmOutcome.CONFIRMED) {
                val isUnavailable = (confirmOutcome == local.example.raavu.backup.LockConfirmOutcome.UNAVAILABLE)
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) {
                        restoreBusy = false
                        restoreResult = RestoreResult(
                            restored = false,
                            alreadyImported = false,
                            wrongPassword = false,
                            rowsAdded = 0,
                            title = if (isUnavailable) promptUnavailableText else notConfirmedText,
                            lines = emptyList(),
                            errorCode = if (isUnavailable) "prompt_unavailable" else "not_confirmed"
                        )
                    }
                }
                return@execute
            }

            when (val stagedOutcome = RestoreFileStaging.copyPickedBackupToTemp(appCtx, uri)) {
                RestoreFileStaging.StageOutcome.TooLarge -> {
                    runOnUiThread {
                        if (!isFinishing && !isDestroyed) {
                            restoreBusy = false
                            restoreResult = RestoreResult(
                                restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                                title = "That backup is larger than the 4 GiB import limit. Nothing was changed.",
                                lines = emptyList(), errorCode = "too_large"
                            )
                        }
                    }
                    return@execute
                }
                RestoreFileStaging.StageOutcome.Failed -> {
                    runOnUiThread {
                        if (!isFinishing && !isDestroyed) {
                            restoreBusy = false
                            restoreResult = RestoreResult(
                                restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                                title = copyFailedText, lines = emptyList(), errorCode = "copy_failed"
                            )
                        }
                    }
                    return@execute
                }
                is RestoreFileStaging.StageOutcome.Ready -> {
                    val staged = stagedOutcome.staged
                    val inspected = engineClient.inspectBackupFile(staged.file.absolutePath)
                    if (inspected is EngineResult.Failure) {
                        staged.cleanup()
                        runOnUiThread {
                            if (!isFinishing && !isDestroyed) {
                                restoreBusy = false
                                restoreResult = RestoreResult(
                                    restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                                    title = inspected.error.message, lines = emptyList(), errorCode = inspected.error.code
                                )
                            }
                        }
                        return@execute
                    }
                    val info = (inspected as EngineResult.Success).data
                    if (info.status == "password_locked") {
                        runOnUiThread {
                            if (isFinishing || isDestroyed) {
                                staged.cleanup()
                                return@runOnUiThread
                            }
                            pendingRestoreStaged?.cleanup()
                            pendingRestoreStaged = staged
                            pendingRestoreInspection = info
                            restoreBusy = false
                            restorePasswordError = null
                            showRestorePassword = true
                            updateWindowSecurityFlag()
                        }
                        return@execute
                    }
                    if (info.status != "unlocked") {
                        staged.cleanup()
                        runOnUiThread {
                            if (!isFinishing && !isDestroyed) {
                                restoreBusy = false
                                restoreResult = RestoreResult(
                                    restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                                    title = info.message ?: copyFailedText,
                                    lines = emptyList(), errorCode = info.status
                                )
                            }
                        }
                        return@execute
                    }

                    // Plain unlocked backup (or non-backup file): delegate directly to Swift importHistory.
                    val res = engineClient.restoreBackup(
                        storageDir = storageDir,
                        dbPath = dbPath,
                        sourcePath = staged.file.absolutePath,
                        timeZoneId = tzId,
                        keyBytes = null,
                        sealerHost = null
                    )
                    staged.cleanup()
                    finishRestoreOnUi(res)
                }
            }
        }
    }

    private fun submitRestorePassword(passwordChars: CharArray) {
        val staged = pendingRestoreStaged
        val info = pendingRestoreInspection
        if (staged == null || info == null || info.saltBase64 == null || info.rounds == null) {
            passwordChars.fill('\u0000')
            dismissRestorePasswordDialog()
            return
        }
        val storageDir = filesDir.absolutePath
        val dbPath = currentBackupDbPath()
        val tzId = TodayTestOverrides.currentTimeZoneId()
        restoreBusy = true
        restorePasswordError = null
        backupWorker.execute {
            val key: ByteArray? = try {
                val salt = Base64.decode(info.saltBase64, Base64.DEFAULT)
                BackupCrypto.deriveKey(passwordChars, salt, info.rounds)
            } catch (_: Throwable) {
                null
            } finally {
                passwordChars.fill('\u0000')
            }
            if (key == null) {
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) {
                        restoreBusy = false
                        restorePasswordError = "That backup file didn't pass its check. Nothing was changed. Try another backup."
                    }
                }
                return@execute
            }
            val res = try {
                engineClient.restoreBackup(
                    storageDir = storageDir,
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
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) {
                        restoreBusy = false
                        restorePasswordError = res.data.title
                    }
                }
                return@execute
            }
            staged.cleanup()
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    pendingRestoreStaged = null
                    pendingRestoreInspection = null
                    showRestorePassword = false
                    restorePasswordError = null
                    updateWindowSecurityFlag()
                }
            }
            finishRestoreOnUi(res)
        }
    }

    private fun dismissRestorePasswordDialog() {
        pendingRestoreStaged?.cleanup()
        pendingRestoreStaged = null
        pendingRestoreInspection = null
        showRestorePassword = false
        restorePasswordError = null
        updateWindowSecurityFlag()
    }

    private fun finishRestoreOnUi(res: EngineResult<RestoreResult>) {
        runOnUiThread {
            if (isFinishing || isDestroyed) return@runOnUiThread
            restoreBusy = false
            when (res) {
                is EngineResult.Failure -> {
                    restoreResult = RestoreResult(
                        restored = false, alreadyImported = false, wrongPassword = false, rowsAdded = 0,
                        title = res.error.message, lines = emptyList(), errorCode = res.error.code
                    )
                }
                is EngineResult.Success -> {
                    restoreResult = res.data
                    if (res.data.restored) {
                        enqueueSettingsReload()
                        RaavuSyncHost.refreshStatus(
                            use24HourClock = resolveUse24HourClock(),
                            localeId = TodayTestOverrides.currentLocaleId(),
                            timeZoneId = TodayTestOverrides.currentTimeZoneId()
                        )
                        enqueueTodayReload()
                        if (trendsSnapshotState != null || selectedTab == AppTab.TRENDS) {
                            enqueueTrendsReload()
                        }
                    }
                }
            }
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
