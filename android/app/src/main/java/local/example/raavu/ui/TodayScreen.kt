package local.example.raavu.ui

import android.os.SystemClock
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import local.example.raavu.engine.TodayHeroScore
import local.example.raavu.engine.TodayPageSnapshot
import local.example.raavu.engine.TodayScorePoints

private data class ActiveExplainer(
    val id: String,
    val currentLine: String?
)

/**
 * The complete Today tab screen rendered purely from a Swift `TodayPageSnapshot`.
 * Supports all four moments, earlier-day swipe + day picker + TalkBack actions, pull-to-refresh,
 * foldable cards, metric explainer sheets, score point sheets, and all 6 empty/error states.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TodayScreen(
    snapshot: TodayPageSnapshot?,
    isRefreshing: Boolean,
    nightNumbersDay: String?,
    onSetNightNumbersDay: (String?) -> Unit,
    morningOpen: Boolean,
    onSetMorningOpen: (Boolean) -> Unit,
    onRefresh: () -> Unit,
    onSelectDay: (String) -> Unit,
    onMoveDay: (Int) -> Unit,
    onToggleCardFold: (String) -> Unit,
    onNavigateToRing: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val listState = rememberLazyListState()
    val headerScrolledOut by remember {
        derivedStateOf { listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 110 }
    }

    var showDayPicker by rememberSaveable { mutableStateOf(false) }
    var activePoints by remember { mutableStateOf<TodayScorePoints?>(null) }
    var activeExplainer by remember { mutableStateOf<ActiveExplainer?>(null) }
    var activeComparison by remember { mutableStateOf<TodayHeroScore?>(null) }
    var lastScrubMs by remember { mutableLongStateOf(0L) }

    val showingNightPage = snapshot != null &&
        snapshot.emptyState == null &&
        snapshot.nightPageDefault &&
        nightNumbersDay != snapshot.selectedIso

    val bgColor = if (showingNightPage) colors.nightGround else colors.page
    val glowColor = if (!showingNightPage) colors.momentGlowColor(snapshot?.momentGlow) else null
    val topWashBrush = glowColor?.let {
        Brush.verticalGradient(
            colors = listOf(
                it.copy(alpha = if (colors.isDark) 0.24f else 0.16f),
                Color.Transparent
            ),
            endY = 420f
        )
    }

    val swipeThresholdPx = with(LocalDensity.current) { 48.dp.toPx() }
    val swipeModifier = if (snapshot != null && snapshot.emptyState == null && !showingNightPage && snapshot.availableDays.size > 1) {
        var totalDrag by remember { mutableFloatStateOf(0f) }
        Modifier.pointerInput(snapshot.selectedIso, snapshot.availableDays.size, swipeThresholdPx) {
            detectHorizontalDragGestures(
                onDragStart = { totalDrag = 0f },
                onDragEnd = {
                    val sinceScrub = SystemClock.elapsedRealtime() - lastScrubMs
                    if (sinceScrub > 600L) {
                        if (totalDrag > swipeThresholdPx) {
                            onMoveDay(-1)
                        } else if (totalDrag < -swipeThresholdPx) {
                            onMoveDay(1)
                        }
                    }
                    totalDrag = 0f
                },
                onDragCancel = { totalDrag = 0f }
            ) { _, dragAmount ->
                totalDrag += dragAmount
            }
        }
    } else {
        Modifier
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(bgColor)
            .then(if (topWashBrush != null) Modifier.background(topWashBrush) else Modifier)
            .testTag("today_screen")
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            // Compact sticky bar title once DayHeader scrolls out of view.
            if (snapshot != null && snapshot.emptyState == null && !showingNightPage && headerScrolledOut) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(colors.page.copy(alpha = 0.94f))
                        .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Row(
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .clickable(
                                enabled = snapshot.availableDays.isNotEmpty(),
                                role = Role.Button,
                                onClick = { showDayPicker = true }
                            )
                            .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.s)
                            .semantics { contentDescription = "Day shown: ${snapshot.barTitle}" },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Text(
                            text = snapshot.barTitle,
                            style = RaavuType.moduleTitle,
                            color = colors.inkPrimary
                        )
                        if (snapshot.availableDays.isNotEmpty()) {
                            RaavuSymbol(name = "chevron.down", tint = colors.inkSecondary, size = 14.dp)
                        }
                    }
                }
                RaavuHairline()
            }

            PullToRefreshBox(
                isRefreshing = isRefreshing,
                onRefresh = onRefresh,
                modifier = Modifier
                    .fillMaxSize()
                    .then(swipeModifier)
            ) {
                LazyColumn(
                    state = listState,
                    modifier = Modifier
                        .fillMaxSize()
                        .testTag("today_list"),
                    contentPadding = PaddingValues(
                        start = RaavuSpace.l,
                        end = RaavuSpace.l,
                        top = RaavuSpace.s,
                        bottom = RaavuSpace.xxl
                    ),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
                ) {
                    if (snapshot == null) {
                        item(key = "loading") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                TodayLoadingSkeleton(message = "Reading your ring data…")
                            }
                        }
                    } else if (snapshot.emptyState != null) {
                        item(key = "empty_header") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                                    Text(
                                        text = snapshot.emptyTitle ?: "Today",
                                        style = RaavuType.pageTitle,
                                        color = colors.inkPrimary,
                                        modifier = Modifier.padding(horizontal = 4.dp)
                                    )
                                    if (!snapshot.syncProblemText.isNullOrBlank()) {
                                        RaavuBanner(text = snapshot.syncProblemText)
                                    }
                                    if (snapshot.emptyState != "newer_version") {
                                        TodayEmptyStateCard(
                                            message = snapshot.emptyMessage ?: "",
                                            spinning = snapshot.emptySpinning,
                                            actionLabel = snapshot.emptyActionLabel,
                                            onAction = onNavigateToRing
                                        )
                                    }
                                }
                            }
                        }
                    } else if (showingNightPage && snapshot.nightPage != null) {
                        item(key = "night_page") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                NightMomentFullPage(
                                    night = snapshot.nightPage,
                                    onShowNumbers = { onSetNightNumbersDay(snapshot.selectedIso) }
                                )
                            }
                        }
                    } else {
                        val dayIndex = snapshot.availableDays.indexOfFirst { it.iso == snapshot.selectedIso }
                        val hasPrev = dayIndex > 0
                        val hasNext = dayIndex >= 0 && dayIndex < snapshot.availableDays.lastIndex

                        item(key = "day_header") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                DayHeaderSection(
                                    title = snapshot.headerTitle,
                                    subtitle = snapshot.headerSubtitle,
                                    momentSymbol = snapshot.momentSymbol,
                                    momentGlow = snapshot.momentGlow,
                                    canJumpToToday = snapshot.canJumpToToday,
                                    showUpdating = snapshot.showUpdating,
                                    hasPreviousDay = hasPrev,
                                    hasNextDay = hasNext,
                                    onOpenDayPicker = { if (snapshot.availableDays.isNotEmpty()) showDayPicker = true },
                                    onJumpToToday = { onSelectDay(snapshot.todayIso) },
                                    onMoveDay = onMoveDay
                                )
                            }
                        }

                        if (!snapshot.syncProblemText.isNullOrBlank()) {
                            item(key = "sync_problem_banner") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    RaavuBanner(text = snapshot.syncProblemText)
                                }
                            }
                        }

                        if (snapshot.moment == "night" && nightNumbersDay == snapshot.selectedIso) {
                            item(key = "back_to_night") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    TextButton(
                                        onClick = { onSetNightNumbersDay(null) },
                                        modifier = Modifier
                                            .defaultMinSize(minHeight = 48.dp)
                                            .testTag("back_to_night_button")
                                    ) {
                                        RaavuSymbol(name = "moon", tint = colors.inkSecondary, size = 16.dp)
                                        Spacer(modifier = Modifier.padding(horizontal = 4.dp))
                                        Text(text = snapshot.backToNightLabel, style = RaavuType.body, color = colors.inkSecondary)
                                    }
                                }
                            }
                        }

                        items(
                            count = snapshot.slots.size,
                            key = { idx -> "slot_${snapshot.selectedIso}_${snapshot.slots[idx].key}" }
                        ) { idx ->
                            val slot = snapshot.slots[idx]
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                when (slot.key) {
                                    "hero" -> {
                                        val hero = snapshot.hero
                                        if (hero != null) {
                                            if (snapshot.heroFolds && !morningOpen) {
                                                MorningScoresFoldedRow(
                                                    title = snapshot.morningFoldTitle,
                                                    line = snapshot.morningFoldLine,
                                                    onOpen = { onSetMorningOpen(true) }
                                                )
                                            } else {
                                                Column(modifier = Modifier.fillMaxWidth()) {
                                                    ScoreHeroCard(
                                                        hero = hero,
                                                        onExplainScore = { s ->
                                                            activeExplainer = ActiveExplainer(s.explainerId, s.explainerCurrent)
                                                        },
                                                        onCompareScore = { s -> activeComparison = s },
                                                        onOpenPoints = { pts -> activePoints = pts },
                                                        onExplainVital = { v ->
                                                            activeExplainer = ActiveExplainer(v.explainerId, v.spoken)
                                                        }
                                                    )
                                                    if (snapshot.heroFolds) {
                                                        Box(
                                                            modifier = Modifier
                                                                .fillMaxWidth()
                                                                .defaultMinSize(minHeight = 48.dp)
                                                                .clickable(role = Role.Button) { onSetMorningOpen(false) }
                                                                .padding(horizontal = RaavuSpace.s),
                                                            contentAlignment = Alignment.CenterEnd
                                                        ) {
                                                            Text(
                                                                text = slot.showLessLabel,
                                                                style = RaavuType.footnote.copy(fontWeight = FontWeight.Medium),
                                                                color = colors.inkSecondary
                                                            )
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    "stepsNow" -> snapshot.stepsNow?.let { StepsNowMomentCard(it) }
                                    "yourDay" -> snapshot.yourDay?.let { YourDayMomentCard(it) }
                                    "lightsOut" -> snapshot.tonight?.let { TonightMomentCard(it) }
                                    "battery" -> snapshot.tonightBattery?.let { TonightBatteryCard(it) }
                                    "nudges" -> {
                                        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                                            for (n in snapshot.nudges) SmartNudgeCard(n)
                                        }
                                    }
                                    "drift" -> snapshot.drift?.let { BodyDriftNoteCard(it) }

                                    "Readiness", "Sleep", "Activity" -> {
                                        snapshot.scoreCards[slot.key]?.let { detail ->
                                            FoldCardContainer(
                                                slot = slot,
                                                onToggle = { onToggleCardFold(slot.key) }
                                            ) {
                                                ScoreDetailSectionCard(
                                                    detail = detail,
                                                    onOpenPoints = { pts -> activePoints = pts }
                                                )
                                            }
                                        }
                                    }

                                    "night" -> {
                                        snapshot.lastNight?.let { ln ->
                                            FoldCardContainer(
                                                slot = slot,
                                                onToggle = { onToggleCardFold(slot.key) }
                                            ) {
                                                LastNightSectionCard(
                                                    lastNight = ln,
                                                    onOpenExplainer = { id, cur -> activeExplainer = ActiveExplainer(id, cur) }
                                                )
                                            }
                                        }
                                    }

                                    "vitals" -> {
                                        snapshot.vitals?.let { vt ->
                                            FoldCardContainer(
                                                slot = slot,
                                                onToggle = { onToggleCardFold(slot.key) }
                                            ) {
                                                VitalsSectionCard(
                                                    vitals = vt,
                                                    onOpenVital = { v -> activeExplainer = ActiveExplainer(v.explainerId, v.spoken) }
                                                )
                                            }
                                        }
                                    }

                                    "activity" -> {
                                        snapshot.activity?.let { act ->
                                            FoldCardContainer(
                                                slot = slot,
                                                onToggle = { onToggleCardFold(slot.key) }
                                            ) {
                                                ActivitySectionCard(
                                                    activity = act,
                                                    onOpenExplainer = { id, cur -> activeExplainer = ActiveExplainer(id, cur) }
                                                )
                                            }
                                        }
                                    }

                                    "day" -> {
                                        snapshot.throughTheDay?.let { ttd ->
                                            FoldCardContainer(
                                                slot = slot,
                                                onToggle = { onToggleCardFold(slot.key) }
                                            ) {
                                                ThroughTheDaySectionCard(
                                                    throughTheDay = ttd,
                                                    onScrubActivity = { lastScrubMs = SystemClock.elapsedRealtime() },
                                                    onOpenExplainer = { id, cur -> activeExplainer = ActiveExplainer(id, cur) }
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Footer lines (wellness & non-medical disclosure).
                        if (snapshot.footerLines.isNotEmpty()) {
                            item(key = "footer") {
                                Column(
                                    modifier = Modifier
                                        .widthIn(max = RaavuSpace.maxPageWidth)
                                        .fillMaxWidth()
                                        .padding(horizontal = 4.dp, vertical = RaavuSpace.s),
                                    verticalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    for (line in snapshot.footerLines) {
                                        Text(text = line, style = RaavuType.footnote, color = colors.inkSecondary)
                                    }
                                    Spacer(modifier = Modifier.height(RaavuSpace.l))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Modal sheets & dialogs.
    if (showDayPicker && snapshot != null && snapshot.availableDays.isNotEmpty()) {
        DayPickerSheet(
            days = snapshot.availableDays,
            selectedIso = snapshot.selectedIso,
            onSelectDay = onSelectDay,
            onDismiss = { showDayPicker = false }
        )
    }

    activePoints?.let { pts ->
        ScorePointsBottomSheet(
            points = pts,
            onDismiss = { activePoints = null }
        )
    }

    activeExplainer?.let { req ->
        val exp = snapshot?.explainers?.get(req.id)
        if (exp != null) {
            MetricExplainerBottomSheet(
                explainer = exp,
                currentLine = req.currentLine,
                onDismiss = { activeExplainer = null }
            )
        } else {
            activeExplainer = null
        }
    }

    activeComparison?.let { score ->
        ScoreComparisonDialog(
            score = score,
            onExplain = { activeExplainer = ActiveExplainer(score.explainerId, score.explainerCurrent) },
            onDismiss = { activeComparison = null }
        )
    }
}
