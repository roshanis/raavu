package local.example.raavu.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayPageSnapshot

/**
 * Top-level tab model matching iOS `AppTab`.
 * Trends is declared here for Part 3b and hidden in Part 3a so there is never an empty tab.
 */
enum class AppTab(val label: String, val symbol: String, val tag: String) {
    TODAY("Today", "sun.max", "tab_today"),
    TRENDS("Trends", "waveform.path", "tab_trends"),
    RING("Ring", "ring", "tab_ring");

    companion object {
        val visibleInPart3a: List<AppTab> = listOf(TODAY, RING)
    }
}

@Composable
fun RaavuApp(
    selectedTab: AppTab,
    onSelectTab: (AppTab) -> Unit,
    todaySnapshot: TodayPageSnapshot?,
    isRefreshingToday: Boolean,
    nightNumbersDay: String?,
    onSetNightNumbersDay: (String?) -> Unit,
    morningOpen: Boolean,
    onSetMorningOpen: (Boolean) -> Unit,
    onRefreshToday: () -> Unit,
    onSelectDay: (String) -> Unit,
    onMoveDay: (Int) -> Unit,
    onToggleCardFold: (String) -> Unit,
    syncStatus: SyncStatus?,
    syncInitError: EngineError?,
    onSetTestMode: (Boolean) -> Unit,
    onSearch: () -> Unit,
    onSync: () -> Unit,
    onCancel: () -> Unit,
    onForget: () -> Unit,
    onChooseCandidate: (String, Boolean) -> Unit,
    onCancelChoosing: () -> Unit,
    forceDarkOverride: Boolean? = null
) {
    val showingNightPage = selectedTab == AppTab.TODAY &&
        todaySnapshot != null &&
        todaySnapshot.emptyState == null &&
        todaySnapshot.nightPageDefault &&
        nightNumbersDay != todaySnapshot.selectedIso

    RaavuTheme(forceDark = if (showingNightPage) true else forceDarkOverride) {
        val colors = LocalRaavuColors.current

        // Android back gesture from Ring returns smoothly to Today.
        BackHandler(enabled = selectedTab != AppTab.TODAY) {
            onSelectTab(AppTab.TODAY)
        }

        Scaffold(
            containerColor = if (showingNightPage) colors.nightGround else colors.page,
            bottomBar = {
                NavigationBar(
                    containerColor = if (showingNightPage) colors.nightGround else colors.card,
                    contentColor = if (showingNightPage) colors.nightAmber else colors.inkPrimary
                ) {
                    for (tab in AppTab.visibleInPart3a) {
                        val isSelected = (selectedTab == tab)
                        val activeTint = if (showingNightPage) colors.nightAmber else colors.readinessInk
                        val inactiveTint = if (showingNightPage) colors.nightAmberDim else colors.inkSecondary
                        NavigationBarItem(
                            selected = isSelected,
                            onClick = {
                                if (tab == AppTab.TODAY && selectedTab == AppTab.TODAY) {
                                    // Re-tapping Today jumps back to today's date (mirrors iOS MainTabs).
                                    todaySnapshot?.let { snap ->
                                        if (snap.canJumpToToday) onSelectDay(snap.todayIso)
                                    }
                                } else {
                                    onSelectTab(tab)
                                }
                            },
                            icon = {
                                RaavuSymbol(
                                    name = tab.symbol,
                                    tint = if (isSelected) activeTint else inactiveTint
                                )
                            },
                            label = {
                                Text(
                                    text = tab.label,
                                    style = RaavuType.caption,
                                    color = if (isSelected) activeTint else inactiveTint
                                )
                            },
                            colors = NavigationBarItemDefaults.colors(
                                indicatorColor = if (showingNightPage) colors.nightAmber.copy(alpha = 0.14f) else colors.track
                            ),
                            modifier = Modifier.testTag(tab.tag)
                        )
                    }
                }
            }
        ) { innerPadding ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
            ) {
                when (selectedTab) {
                    AppTab.TODAY, AppTab.TRENDS -> {
                        TodayScreen(
                            snapshot = todaySnapshot,
                            isRefreshing = isRefreshingToday,
                            nightNumbersDay = nightNumbersDay,
                            onSetNightNumbersDay = onSetNightNumbersDay,
                            morningOpen = morningOpen,
                            onSetMorningOpen = onSetMorningOpen,
                            onRefresh = onRefreshToday,
                            onSelectDay = onSelectDay,
                            onMoveDay = onMoveDay,
                            onToggleCardFold = onToggleCardFold,
                            onNavigateToRing = { onSelectTab(AppTab.RING) }
                        )
                    }
                    AppTab.RING -> {
                        RingTabScreen(
                            status = syncStatus,
                            initError = syncInitError,
                            onSetTestMode = onSetTestMode,
                            onSearch = onSearch,
                            onSync = onSync,
                            onCancel = onCancel,
                            onForget = onForget,
                            onChooseCandidate = onChooseCandidate,
                            onCancelChoosing = onCancelChoosing
                        )
                    }
                }
            }
        }
    }
}
