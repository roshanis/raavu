package local.example.raavu.ui

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import local.example.raavu.engine.DeleteAllStatusInfo
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.FeatureItem
import local.example.raavu.engine.PrivacyCoverInfo
import local.example.raavu.engine.PrivacyCoverReason
import local.example.raavu.engine.RestoreResult
import local.example.raavu.engine.SettingsSnapshot
import local.example.raavu.engine.SleepTimeChoicesInfo
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayPageSnapshot

/**
 * Top-level tab model matching iOS `AppTab` (Today, Trends, Ring).
 */
enum class AppTab(val label: String, val symbol: String, val tag: String) {
    TODAY("Today", "sun.max", "tab_today"),
    TRENDS("Trends", "chart.line.uptrend.xyaxis", "tab_trends"),
    RING("Ring", "ring", "tab_ring");

    companion object {
        val allTabs: List<AppTab> = listOf(TODAY, TRENDS, RING)
    }
}

private val PRIVACY_ON_PENDING_COVER = PrivacyCoverInfo(
    title = "Readings hidden",
    detail = "Privacy mode is on, so your readings are hidden.",
    symbol = "eye.slash"
)

/**
 * Selects the PrivacyCover text from the current disk/persistence reason first, then the Settings
 * snapshot's text when it matches a file problem or disables editing, and never points to the
 * Privacy switch unless editable settings have loaded (Round 4 Point 3 & Round 5 Point 3).
 */
internal fun resolvePrivacyCover(
    reason: PrivacyCoverReason,
    settingsSnapshot: SettingsSnapshot?
): PrivacyCoverInfo = when (reason) {
    PrivacyCoverReason.SAVE_FAILED -> PrivacyCoverInfo(
        title = "Readings hidden",
        detail = "Privacy mode couldn't be saved, so Raavu is keeping your readings hidden. Use Try again or Leave it off above.",
        symbol = "eye.slash"
    )
    PrivacyCoverReason.FILE_UNREADABLE ->
        settingsSnapshot?.takeIf {
            it.settingsProblemCode != null &&
                !it.privacyCover.detail.startsWith("Privacy mode is on")
        }?.privacyCover ?: PrivacyCoverInfo(
            title = "Readings hidden",
            detail = "Your settings file couldn't be read, so Raavu is keeping your readings hidden to be safe. Open Ring tab > Settings to start with fresh settings.",
            symbol = "eye.slash"
        )
    PrivacyCoverReason.SAVING -> when {
        settingsSnapshot == null ||
            settingsSnapshot.settingsProblemCode != null ||
            !settingsSnapshot.canSaveSettings -> PRIVACY_ON_PENDING_COVER
        else -> PrivacyCoverInfo()
    }
    PrivacyCoverReason.ENABLED -> when {
        settingsSnapshot == null ||
            settingsSnapshot.settingsProblemCode == "privacy_marker_only" ||
            settingsSnapshot.settingsProblemCode == "unreadable" ->
            PRIVACY_ON_PENDING_COVER
        settingsSnapshot.settingsProblemCode != null || !settingsSnapshot.canSaveSettings ->
            settingsSnapshot.privacyCover
        else -> PrivacyCoverInfo()
    }
    PrivacyCoverReason.NONE ->
        settingsSnapshot?.privacyCover ?: PrivacyCoverInfo()
}

@Composable
fun RaavuApp(
    selectedTab: AppTab,
    onSelectTab: (AppTab) -> Unit,
    todaySnapshot: TodayPageSnapshot?,
    todayLoadError: EngineError?,
    staleReadWarning: String? = null,
    isRefreshingToday: Boolean,
    isLoadingDifferentDay: Boolean,
    nightNumbersDay: String?,
    onSetNightNumbersDay: (String?) -> Unit,
    morningOpen: Boolean,
    onSetMorningOpen: (Boolean) -> Unit,
    onRefreshToday: () -> Unit,
    onSelectDay: (String) -> Unit,
    onMoveDay: (Int) -> Unit,
    onToggleCardFold: (String) -> Unit,
    trendsSnapshot: local.example.raavu.engine.TrendsPageSnapshot? = null,
    trendsLoadError: EngineError? = null,
    trendsStaleReadWarning: String? = null,
    trendsRangeDays: Int = 7,
    onSelectTrendsRange: (Int) -> Unit = {},
    isRefreshingTrends: Boolean = false,
    onRefreshTrends: () -> Unit = {},
    onMarkWeekSeen: (String) -> Unit = {},
    onCanRevealReadings: () -> Boolean = { true },
    syncStatus: SyncStatus?,
    syncInitError: EngineError?,
    ringBattery: local.example.raavu.engine.RingBatteryInfo? = null,
    isRefreshingRing: Boolean = false,
    onRefreshRing: () -> Unit = {},
    onSetTestMode: (Boolean) -> Unit,
    onSearch: () -> Unit,
    onSync: () -> Unit,
    onCancel: () -> Unit,
    onForget: () -> Unit,
    onChooseCandidate: (String, Boolean) -> Unit,
    onCancelChoosing: () -> Unit,
    onSetLoggingPreferences: (Int?, Boolean?, Boolean?) -> Unit = { _, _, _ -> },
    onTurnOnLogging: () -> Unit = {},
    settingsSnapshot: SettingsSnapshot? = null,
    settingsSaveError: String? = null,
    settingsSaveErrorOffersReset: Boolean = false,
    settingsSaveErrorPrivacyFailed: Boolean = false,
    privacyRetryInFlight: Boolean = false,
    onDismissSettingsError: () -> Unit = {},
    onRetryPrivacyModeOn: () -> Unit = {},
    onLeavePrivacyModeOff: () -> Unit = {},
    onResetSettings: (keepSetupCompleted: Boolean) -> Unit = {},
    privacyModeActive: Boolean = false,
    privacyCoverReason: PrivacyCoverReason = PrivacyCoverReason.NONE,
    showSettingsScreen: Boolean = false,
    showFeatureListScreen: Boolean = false,
    onSetShowFeatureListScreen: (Boolean) -> Unit = {},
    onOpenSettings: () -> Unit = {},
    onCloseSettings: () -> Unit = {},
    onSetWakeMinute: (Int) -> Unit = {},
    onSetOwnSleepNeed: (Int) -> Unit = {},
    onSetUnits: (String) -> Unit = {},
    onSetLook: (String) -> Unit = {},
    onSetCompactDashboard: (Boolean) -> Unit = {},
    onSetFoldCards: (Boolean) -> Unit = {},
    onSetSameOrderAllDay: (Boolean) -> Unit = {},
    onSetHideStress: (Boolean) -> Unit = {},
    onSetHideCalories: (Boolean) -> Unit = {},
    onSetPrivacyMode: (Boolean) -> Unit = {},
    onSetupStartWithRing: () -> Unit = {},
    onSetupShowExample: () -> Unit = {},
    onSetupBackToQuestion: () -> Unit = {},
    onSetupKeepSavedRing: () -> Unit = {},
    onSetupLeave: () -> Unit = {},
    onSetupFinish: () -> Unit = {},
    onSetupTurnTourPage: (Int) -> Unit = {},
    onOpenAppSettings: () -> Unit = {},
    showExampleMorningSheet: Boolean = false,
    onOpenExampleMorningSheet: () -> Unit = {},
    onDismissExampleMorningSheet: () -> Unit = {},
    showFeatureNewsSheet: Boolean = false,
    featureNewsItems: List<FeatureItem> = emptyList(),
    isActivityResumed: Boolean = true,
    onMarkFeatureNewsShown: () -> Unit = {},
    onDismissFeatureNewsSheet: () -> Unit = {},
    showSleepTimesSheet: Boolean = false,
    sleepTimeChoices: SleepTimeChoicesInfo? = null,
    sleepTimesLoading: Boolean = false,
    sleepTimesSaving: Boolean = false,
    sleepTimesError: String? = null,
    sleepTimesPickedStartIso: String? = null,
    sleepTimesPickedEndIso: String? = null,
    onSleepTimesSelectionChanged: (String?, String?) -> Unit = { _, _ -> },
    onOpenSleepTimes: (String) -> Unit = {},
    onSaveSleepTimes: (String, String) -> Unit = { _, _ -> },
    onUseRingsSleepTimes: () -> Unit = {},
    onDismissSleepTimes: () -> Unit = {},
    deleteAllStatus: DeleteAllStatusInfo? = null,
    isDeviceSecure: Boolean = true,
    showDeleteAllPage: Boolean = false,
    onSetShowDeleteAllPage: (Boolean) -> Unit = {},
    onStartDeleteAll: () -> Unit = {},
    onRetryDeleteAll: () -> Unit = {},
    onCloseApp: () -> Unit = {},
    backupBusy: Boolean = false,
    backupSaving: Boolean = false,
    backupProblem: String? = null,
    backupNote: String? = null,
    backupLastTextOverride: String? = null,
    restoreBusy: Boolean = false,
    restoreResult: RestoreResult? = null,
    onChooseBackupFolder: () -> Unit = {},
    onBackUpNow: () -> Unit = {},
    onStopBackups: () -> Unit = {},
    onResetBackupConfig: () -> Unit = {},
    onPickRestoreFile: () -> Unit = {},
    showBackupPasswordCreate: Boolean = false,
    backupPasswordCreateKeyCorrupt: Boolean = false,
    backupPasswordCreateError: String? = null,
    onSubmitNewBackupPassword: (CharArray) -> Unit = {},
    onDismissBackupPasswordCreate: () -> Unit = {},
    showBackupPasswordReenter: Boolean = false,
    backupPasswordReenterError: String? = null,
    onSubmitReenterBackupPassword: (CharArray) -> Unit = {},
    onChooseNewBackupPasswordInstead: () -> Unit = {},
    onDismissBackupPasswordReenter: () -> Unit = {},
    showRestorePassword: Boolean = false,
    restorePasswordError: String? = null,
    onSubmitRestorePassword: (CharArray) -> Unit = {},
    onDismissRestorePassword: () -> Unit = {},
    forceDarkOverride: Boolean? = null
) {
    val deleteAllHidesApp = deleteAllStatus?.hidesApp == true
    val showingSetup = !deleteAllHidesApp && settingsSnapshot?.setup?.isShown == true
    val effectivePrivacy = privacyModeActive || settingsSnapshot?.privacyMode == true
    val effectivePrivacyReason = if (settingsSaveErrorPrivacyFailed) {
        PrivacyCoverReason.SAVE_FAILED
    } else {
        privacyCoverReason
    }
    val resolvedPrivacyCover = resolvePrivacyCover(effectivePrivacyReason, settingsSnapshot)
    val showingNightPage = !deleteAllHidesApp &&
        !showingSetup &&
        !showSettingsScreen &&
        !effectivePrivacy &&
        selectedTab == AppTab.TODAY &&
        todaySnapshot != null &&
        todaySnapshot.emptyState == null &&
        todaySnapshot.nightPageDefault &&
        nightNumbersDay != todaySnapshot.selectedIso

    val effectiveDark = if (showingNightPage) true else (forceDarkOverride ?: isSystemInDarkTheme())
    val view = LocalView.current
    SideEffect {
        // Point 20: Keep system status & navigation bar icons readable (light icons on dark
        // Good night page even when the phone itself is in light mode).
        val window = (view.context as? Activity)?.window
        if (window != null) {
            val controller = WindowCompat.getInsetsController(window, view)
            controller.isAppearanceLightStatusBars = !effectiveDark
            controller.isAppearanceLightNavigationBars = !effectiveDark
        }
    }

    RaavuTheme(forceDark = if (showingNightPage) true else forceDarkOverride) {
        val colors = LocalRaavuColors.current
        if (deleteAllStatus != null && deleteAllStatus.hidesApp) {
            DeleteAllBlockingScreen(
                status = deleteAllStatus,
                isResumed = isActivityResumed,
                onRetry = onRetryDeleteAll,
                onCloseApp = onCloseApp
            )
            return@RaavuTheme
        }
        val pageBg = if (showingNightPage) colors.nightGround else colors.page

        Column(
            modifier = Modifier
                .fillMaxSize()
                .background(pageBg)
        ) {
            // Round 2 Point 3: Show any settings save failure fixed at the top of whichever page
            // is open (without scrolling) until the person explicitly closes or resolves it.
            val showingErrorBar = !settingsSaveError.isNullOrBlank()
            if (showingErrorBar) {
                SettingsSaveErrorBar(
                    message = settingsSaveError!!,
                    privacyActivationFailed = settingsSaveErrorPrivacyFailed,
                    privacyRetryInFlight = privacyRetryInFlight,
                    onRetryPrivacy = onRetryPrivacyModeOn,
                    onLeavePrivacyOff = onLeavePrivacyModeOff,
                    onDismiss = onDismissSettingsError
                )
            }

            // Consume top status-bar inset for the page below while the fixed error bar already
            // occupies it, avoiding a double gap above Setup, Settings, or main tabs.
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .then(
                        if (showingErrorBar) {
                            Modifier.consumeWindowInsets(WindowInsets.statusBars)
                        } else {
                            Modifier
                        }
                    )
            ) {
                if (showingSetup) {
                    SetupScreen(
                        settings = settingsSnapshot!!,
                        syncStatus = syncStatus,
                        settingsSaveError = settingsSaveError,
                        settingsSaveErrorOffersReset = settingsSaveErrorOffersReset,
                        onResetSettings = { onResetSettings(false) },
                        onStartWithRing = onSetupStartWithRing,
                        onShowExample = onSetupShowExample,
                        onBackToQuestion = onSetupBackToQuestion,
                        onKeepSavedRing = onSetupKeepSavedRing,
                        onLeaveSetup = onSetupLeave,
                        onFinishSetup = onSetupFinish,
                        onTurnTourPage = onSetupTurnTourPage,
                        onSearch = onSearch,
                        onChooseCandidate = onChooseCandidate,
                        onCancelChoosing = onCancelChoosing,
                        onSync = onSync,
                        onOpenAppSettings = onOpenAppSettings
                    )
                } else if (showSettingsScreen && settingsSnapshot != null) {
                    SettingsScreen(
                        settings = settingsSnapshot,
                        settingsSaveError = settingsSaveError,
                        settingsSaveErrorOffersReset = settingsSaveErrorOffersReset,
                        onResetSettings = { onResetSettings(true) },
                        onBack = onCloseSettings,
                        onSetWakeMinute = onSetWakeMinute,
                        onSetOwnSleepNeed = onSetOwnSleepNeed,
                        onSetUnits = onSetUnits,
                        onSetLook = onSetLook,
                        onSetCompactDashboard = onSetCompactDashboard,
                        onSetFoldCards = onSetFoldCards,
                        onSetSameOrderAllDay = onSetSameOrderAllDay,
                        onSetHideStress = onSetHideStress,
                        onSetHideCalories = onSetHideCalories,
                        onSetPrivacyMode = onSetPrivacyMode,
                        showFeatureList = showFeatureListScreen,
                        onSetShowFeatureList = onSetShowFeatureListScreen,
                        showDeleteAllPage = showDeleteAllPage,
                        onSetShowDeleteAllPage = onSetShowDeleteAllPage,
                        deleteAllStatus = deleteAllStatus,
                        isDeviceSecure = isDeviceSecure,
                        onStartDeleteAll = onStartDeleteAll,
                        syncBusy = syncStatus?.isSyncing == true || syncStatus?.isFinding == true,
                        backupBusy = backupBusy,
                        backupSaving = backupSaving,
                        backupProblem = backupProblem,
                        backupNote = backupNote,
                        backupLastTextOverride = backupLastTextOverride,
                        restoreBusy = restoreBusy,
                        restoreResult = restoreResult,
                        onChooseBackupFolder = onChooseBackupFolder,
                        onBackUpNow = onBackUpNow,
                        onStopBackups = onStopBackups,
                        onResetBackupConfig = onResetBackupConfig,
                        onPickRestoreFile = onPickRestoreFile,
                        showBackupPasswordCreate = showBackupPasswordCreate,
                        backupPasswordCreateKeyCorrupt = backupPasswordCreateKeyCorrupt,
                        backupPasswordCreateError = backupPasswordCreateError,
                        onSubmitNewBackupPassword = onSubmitNewBackupPassword,
                        onDismissBackupPasswordCreate = onDismissBackupPasswordCreate,
                        showBackupPasswordReenter = showBackupPasswordReenter,
                        backupPasswordReenterError = backupPasswordReenterError,
                        onSubmitReenterBackupPassword = onSubmitReenterBackupPassword,
                        onChooseNewBackupPasswordInstead = onChooseNewBackupPasswordInstead,
                        onDismissBackupPasswordReenter = onDismissBackupPasswordReenter,
                        showRestorePassword = showRestorePassword,
                        restorePasswordError = restorePasswordError,
                        onSubmitRestorePassword = onSubmitRestorePassword,
                        onDismissRestorePassword = onDismissRestorePassword
                    )
                } else {
                    // Android back gesture from Ring/Trends returns smoothly to Today.
                    BackHandler(enabled = selectedTab != AppTab.TODAY) {
                        onSelectTab(AppTab.TODAY)
                    }

                    Scaffold(
                        containerColor = if (showingNightPage) colors.nightGround else colors.page,
                        bottomBar = {
                            // Equal-width tab slots (50% width each) so Today and Ring labels never clip or
                            // overflow at 200% text scale (Point 24), matching Raavu's calm palette & Night mode.
                            Surface(
                                color = if (showingNightPage) colors.nightGround else colors.card,
                                contentColor = if (showingNightPage) colors.nightAmber else colors.inkPrimary
                            ) {
                                Column(modifier = Modifier.fillMaxWidth().navigationBarsPadding()) {
                                    androidx.compose.material3.HorizontalDivider(
                                        thickness = 0.75.dp,
                                        color = if (showingNightPage) colors.nightAmberDim.copy(alpha = 0.22f) else colors.hairline
                                    )
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.xs),
                                        horizontalArrangement = Arrangement.SpaceEvenly,
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        for (tab in AppTab.allTabs) {
                                            val isSelected = (selectedTab == tab)
                                            val activeTint = if (showingNightPage) colors.nightAmber else colors.readinessInk
                                            val inactiveTint = if (showingNightPage) colors.nightAmberDim else colors.inkSecondary
                                            val indicator = if (showingNightPage) colors.nightAmber.copy(alpha = 0.14f) else colors.track
                                            Column(
                                                modifier = Modifier
                                                    .weight(1f)
                                                    .defaultMinSize(minHeight = 56.dp)
                                                    .clip(RoundedCornerShape(RaavuRadius.inner))
                                                    .clickable(role = Role.Tab) {
                                                        if (tab == AppTab.TODAY && selectedTab == AppTab.TODAY) {
                                                            // Re-tapping Today jumps back to today's date (mirrors iOS MainTabs).
                                                            todaySnapshot?.let { snap ->
                                                                if (snap.canJumpToToday) onSelectDay(snap.todayIso)
                                                            }
                                                        } else {
                                                            onSelectTab(tab)
                                                        }
                                                    }
                                                    .semantics(mergeDescendants = true) { selected = isSelected }
                                                    .padding(vertical = 6.dp, horizontal = 2.dp)
                                                    .testTag(tab.tag),
                                                horizontalAlignment = Alignment.CenterHorizontally,
                                                verticalArrangement = Arrangement.spacedBy(4.dp)
                                            ) {
                                                Box(
                                                    modifier = Modifier
                                                        .clip(RoundedCornerShape(50))
                                                        .background(if (isSelected) indicator else androidx.compose.ui.graphics.Color.Transparent)
                                                        .padding(horizontal = 18.dp, vertical = 4.dp),
                                                    contentAlignment = Alignment.Center
                                                ) {
                                                    RaavuSymbol(
                                                        name = tab.symbol,
                                                        tint = if (isSelected) activeTint else inactiveTint
                                                    )
                                                }
                                                Text(
                                                    text = tab.label,
                                                    style = RaavuType.caption,
                                                    color = if (isSelected) activeTint else inactiveTint,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                    textAlign = TextAlign.Center,
                                                    modifier = Modifier
                                                        .fillMaxWidth()
                                                        .testTag("${tab.tag}_label")
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    ) { innerPadding ->
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .padding(innerPadding)
                        ) {
                            val staleMissingOrUnreadableSnapshot =
                                effectivePrivacyReason == PrivacyCoverReason.ENABLED &&
                                    (settingsSnapshot?.settingsProblemCode == "privacy_marker_only" ||
                                        settingsSnapshot?.settingsProblemCode == "unreadable")
                            val openPrivacySettingsAction: (() -> Unit)? =
                                if ((settingsSnapshot?.settingsProblemCode != null && !staleMissingOrUnreadableSnapshot) ||
                                    settingsSaveErrorOffersReset ||
                                    effectivePrivacyReason == PrivacyCoverReason.FILE_UNREADABLE
                                ) {
                                    {
                                        onSelectTab(AppTab.RING)
                                        onOpenSettings()
                                    }
                                } else {
                                    null
                                }
                            when (selectedTab) {
                                AppTab.TODAY -> {
                                    TodayScreen(
                                        snapshot = todaySnapshot?.takeUnless { !effectivePrivacy && it.emptyState == "privacy_mode" },
                                        loadError = todayLoadError,
                                        staleReadWarning = staleReadWarning,
                                        liveSyncStatus = syncStatus,
                                        isRefreshing = isRefreshingToday,
                                        isLoadingDifferentDay = isLoadingDifferentDay,
                                        nightNumbersDay = nightNumbersDay,
                                        onSetNightNumbersDay = onSetNightNumbersDay,
                                        morningOpen = morningOpen,
                                        onSetMorningOpen = onSetMorningOpen,
                                        onRefresh = onRefreshToday,
                                        onSelectDay = onSelectDay,
                                        onMoveDay = onMoveDay,
                                        onToggleCardFold = onToggleCardFold,
                                        onCanReveal = onCanRevealReadings,
                                        onNavigateToRing = { onSelectTab(AppTab.RING) },
                                        privacyModeActive = effectivePrivacy,
                                        privacyCover = resolvedPrivacyCover,
                                        onOpenPrivacySettings = openPrivacySettingsAction,
                                        onOpenSleepTimes = onOpenSleepTimes,
                                        onOpenExampleMorning = onOpenExampleMorningSheet
                                    )
                                }
                                AppTab.TRENDS -> {
                                    TrendsScreen(
                                        snapshot = trendsSnapshot?.takeUnless { !effectivePrivacy && it.emptyState == "privacy_mode" },
                                        loadError = trendsLoadError,
                                        staleReadWarning = trendsStaleReadWarning,
                                        liveSyncStatus = syncStatus,
                                        rangeDays = trendsRangeDays,
                                        onSelectRange = onSelectTrendsRange,
                                        isRefreshing = isRefreshingTrends,
                                        onRefresh = onRefreshTrends,
                                        onMarkWeekSeen = onMarkWeekSeen,
                                        onCanReveal = onCanRevealReadings,
                                        privacyModeActive = effectivePrivacy,
                                        privacyCover = resolvedPrivacyCover,
                                        onOpenPrivacySettings = openPrivacySettingsAction
                                    )
                                }
                                AppTab.RING -> {
                                    RingTabScreen(
                                        status = syncStatus,
                                        initError = syncInitError,
                                        ringBattery = ringBattery,
                                        isRefreshing = isRefreshingRing,
                                        onRefresh = onRefreshRing,
                                        onSetTestMode = onSetTestMode,
                                        onSearch = onSearch,
                                        onSync = onSync,
                                        onCancel = onCancel,
                                        onForget = onForget,
                                        onChooseCandidate = onChooseCandidate,
                                        onCancelChoosing = onCancelChoosing,
                                        onSetLoggingPreferences = onSetLoggingPreferences,
                                        onTurnOnLogging = onTurnOnLogging,
                                        onOpenSettings = onOpenSettings
                                    )
                                }
                            }
                        }
                    }

                    if (showExampleMorningSheet && settingsSnapshot != null) {
                        ExampleMorningModalSheet(
                            example = settingsSnapshot.exampleMorning,
                            onDismiss = onDismissExampleMorningSheet
                        )
                    }

                    if (showFeatureNewsSheet && settingsSnapshot != null && featureNewsItems.isNotEmpty() && !effectivePrivacy) {
                        FeatureNewsModalSheet(
                            tour = settingsSnapshot.tour,
                            features = featureNewsItems,
                            isVisibleAndUncovered = isActivityResumed && !effectivePrivacy,
                            onMarkedShown = onMarkFeatureNewsShown,
                            onOpenFullFeatureList = {
                                onDismissFeatureNewsSheet()
                                onSelectTab(AppTab.RING)
                                onOpenSettings()
                                onSetShowFeatureListScreen(true)
                            },
                            onDismiss = onDismissFeatureNewsSheet
                        )
                    }

                    if (showSleepTimesSheet && !effectivePrivacy) {
                        SleepTimesModalSheet(
                            choices = sleepTimeChoices,
                            isLoading = sleepTimesLoading,
                            isSaving = sleepTimesSaving,
                            errorMessage = sleepTimesError,
                            pickedStartIso = sleepTimesPickedStartIso,
                            pickedEndIso = sleepTimesPickedEndIso,
                            onSelectionChanged = onSleepTimesSelectionChanged,
                            onSave = onSaveSleepTimes,
                            onUseRingsTimes = onUseRingsSleepTimes,
                            onDismiss = onDismissSleepTimes
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SettingsSaveErrorBar(
    message: String,
    privacyActivationFailed: Boolean,
    privacyRetryInFlight: Boolean,
    onRetryPrivacy: () -> Unit,
    onLeavePrivacyOff: () -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val screenHeightDp = LocalConfiguration.current.screenHeightDp
    val maxTextHeight = (screenHeightDp * 0.22f).dp.coerceIn(72.dp, 180.dp)
    Surface(
        shape = RoundedCornerShape(RaavuRadius.inner),
        color = colors.card,
        border = BorderStroke(1.dp, colors.statusFair.copy(alpha = 0.55f)),
        modifier = Modifier
            .fillMaxWidth()
            .statusBarsPadding()
            .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s)
            .testTag("settings_save_error_banner")
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.m),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
        ) {
            // Bound only the message text so long joined errors scroll inside the bar while the
            // action buttons stay visible at 200% text scale and in landscape; fade the bottom edge
            // whenever more text scrolls below (Round 3 Point 8).
            val textScrollState = rememberScrollState()
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = maxTextHeight)
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
                    verticalAlignment = Alignment.Top,
                    modifier = Modifier
                        .fillMaxWidth()
                        .verticalScroll(textScrollState)
                        .padding(bottom = if (textScrollState.maxValue > 0) 14.dp else 0.dp)
                        .testTag("settings_save_error_text_scroll")
                ) {
                    RaavuSymbol(name = "exclamationmark.circle.fill", tint = colors.statusFairInk, size = 18.dp)
                    Text(
                        text = message,
                        style = RaavuType.body,
                        color = colors.inkPrimary,
                        modifier = Modifier.weight(1f)
                    )
                }
                if (textScrollState.canScrollForward) {
                    Box(
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .fillMaxWidth()
                            .height(24.dp)
                            .background(
                                Brush.verticalGradient(
                                    colors = listOf(colors.card.copy(alpha = 0f), colors.card)
                                )
                            )
                            .testTag("settings_save_error_scroll_fade")
                    )
                }
            }
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs),
                modifier = Modifier.fillMaxWidth()
            ) {
                if (privacyActivationFailed) {
                    TextButton(
                        onClick = onRetryPrivacy,
                        enabled = !privacyRetryInFlight,
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .testTag("privacy_retry_button")
                    ) {
                        Text(
                            text = "Try again",
                            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                            color = if (privacyRetryInFlight) colors.inkSecondary.copy(alpha = 0.45f) else colors.readinessInk
                        )
                    }
                    TextButton(
                        onClick = onLeavePrivacyOff,
                        enabled = !privacyRetryInFlight,
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .testTag("privacy_leave_off_button")
                    ) {
                        Text(
                            text = "Leave it off",
                            style = RaavuType.body,
                            color = if (privacyRetryInFlight) colors.inkSecondary.copy(alpha = 0.45f) else colors.inkSecondary
                        )
                    }
                } else {
                    TextButton(
                        onClick = onDismiss,
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .testTag("dismiss_settings_error_button")
                    ) {
                        Text(
                            text = "Dismiss",
                            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.readinessInk
                        )
                    }
                }
            }
        }
    }
}
