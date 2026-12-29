package local.example.raavu.ui

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.FeatureItem
import local.example.raavu.engine.PrivacyCoverInfo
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
    onResetSettings: (keepSetupCompleted: Boolean) -> Unit = {},
    privacyModeActive: Boolean = false,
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
    forceDarkOverride: Boolean? = null
) {
    val showingSetup = settingsSnapshot?.setup?.isShown == true
    val effectivePrivacy = privacyModeActive || settingsSnapshot?.privacyMode == true
    val privacyCover = settingsSnapshot?.privacyCover ?: PrivacyCoverInfo()
    val showingNightPage = !showingSetup &&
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
            return@RaavuTheme
        }

        if (showSettingsScreen && settingsSnapshot != null) {
            SettingsScreen(
                settings = settingsSnapshot,
                settingsSaveError = settingsSaveError,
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
                onSetShowFeatureList = onSetShowFeatureListScreen
            )
            return@RaavuTheme
        }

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
                val openPrivacySettingsAction: (() -> Unit)? =
                    if (settingsSnapshot?.settingsProblemCode != null) {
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
                            snapshot = todaySnapshot,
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
                            onNavigateToRing = { onSelectTab(AppTab.RING) },
                            privacyModeActive = effectivePrivacy,
                            privacyCover = privacyCover,
                            onOpenPrivacySettings = openPrivacySettingsAction,
                            onOpenSleepTimes = onOpenSleepTimes,
                            onOpenExampleMorning = onOpenExampleMorningSheet
                        )
                    }
                    AppTab.TRENDS -> {
                        TrendsScreen(
                            snapshot = trendsSnapshot,
                            loadError = trendsLoadError,
                            staleReadWarning = trendsStaleReadWarning,
                            liveSyncStatus = syncStatus,
                            rangeDays = trendsRangeDays,
                            onSelectRange = onSelectTrendsRange,
                            isRefreshing = isRefreshingTrends,
                            onRefresh = onRefreshTrends,
                            onMarkWeekSeen = onMarkWeekSeen,
                            privacyModeActive = effectivePrivacy,
                            privacyCover = privacyCover,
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
