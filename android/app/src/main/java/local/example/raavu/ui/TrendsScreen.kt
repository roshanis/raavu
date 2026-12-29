package local.example.raavu.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag as semanticsTestTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import local.example.raavu.engine.DataCoverageInfo
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.PrivacyCoverInfo
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TrendsPageSnapshot
import local.example.raavu.engine.WeekReviewInfo
import local.example.raavu.engine.WeekReviewRow
import local.example.raavu.engine.WeekendSleepInfo

/**
 * The complete Trends tab screen rendered purely from a Swift `TrendsPageSnapshot`, mirroring
 * `TrendsScreen.swift`, `WeekReviewCard.swift`, and `DashboardCards.swift`.
 * Left-out 0.7.5 features (Dream diary, Experiments, Ask Raavu, Doctor report) are omitted.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TrendsScreen(
    snapshot: TrendsPageSnapshot?,
    loadError: EngineError?,
    staleReadWarning: String? = null,
    liveSyncStatus: SyncStatus? = null,
    rangeDays: Int,
    onSelectRange: (Int) -> Unit,
    isRefreshing: Boolean,
    onRefresh: () -> Unit,
    onMarkWeekSeen: (String) -> Unit,
    onCanReveal: () -> Boolean = { true },
    privacyModeActive: Boolean = false,
    privacyCover: PrivacyCoverInfo = PrivacyCoverInfo(),
    onOpenPrivacySettings: (() -> Unit)? = null,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val listState = rememberLazyListState()
    val headerScrolledOut by remember {
        derivedStateOf { listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 110 }
    }
    var activeExplainerId by rememberSaveable { mutableStateOf<String?>(null) }

    val isPrivacyCovered = privacyModeActive
    val stalePrivacyPage = !isPrivacyCovered && snapshot?.emptyState == "privacy_mode"

    fun reveal(action: () -> Unit) {
        if (onCanReveal()) action()
    }

    LaunchedEffect(isPrivacyCovered) {
        if (isPrivacyCovered) {
            activeExplainerId = null
        }
    }

    // Mark Last week seen when its settled rows are shown (never in Privacy mode or while body composes).
    val shownWeekToMark = if (isPrivacyCovered) {
        null
    } else {
        snapshot?.weekReview
            ?.takeIf { it.shouldMarkSeen && it.settled && it.enoughDays }
            ?.weekEnd
    }
    LaunchedEffect(shownWeekToMark) {
        if (shownWeekToMark != null) {
            onMarkWeekSeen(shownWeekToMark)
        }
    }

    val headerStatus = TodayStateLogic.resolveTrendsLiveHeaderStatus(snapshot, rangeDays, liveSyncStatus)

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.page)
            .testTag("trends_screen")
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            if (headerScrolledOut) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(colors.page.copy(alpha = 0.94f))
                        .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.m),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(text = "Trends", style = RaavuType.moduleTitle, color = colors.inkPrimary)
                }
                RaavuHairline()
            }

            PullToRefreshBox(
                isRefreshing = isRefreshing,
                onRefresh = onRefresh,
                modifier = Modifier.fillMaxSize()
            ) {
                LazyColumn(
                    state = listState,
                    modifier = Modifier
                        .fillMaxSize()
                        .testTag("trends_list"),
                    contentPadding = PaddingValues(
                        start = RaavuSpace.l,
                        end = RaavuSpace.l,
                        top = RaavuSpace.s,
                        bottom = RaavuSpace.xxl
                    ),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
                ) {
                    if (isPrivacyCovered) {
                        item(key = "trends_privacy_cover") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)) {
                                    Text(
                                        text = "Trends",
                                        style = RaavuType.pageTitle,
                                        color = colors.inkPrimary,
                                        modifier = Modifier
                                            .padding(horizontal = 4.dp)
                                            .semantics { heading() }
                                            .testTag("trends_header_title")
                                    )
                                    PrivacyCoverCard(
                                        cover = privacyCover,
                                        onOpenSettings = onOpenPrivacySettings
                                    )
                                }
                            }
                        }
                    } else {
                    // Page header matching Today's large title + live subtitle + spinner.
                    item(key = "trends_header") {
                        Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                            Column(
                                modifier = Modifier.padding(horizontal = 4.dp, vertical = RaavuSpace.xs),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(
                                    text = snapshot?.headerTitle ?: "Trends",
                                    style = RaavuType.pageTitle,
                                    color = colors.inkPrimary,
                                    modifier = Modifier
                                        .semantics { heading() }
                                        .testTag("trends_header_title")
                                )
                                if (!headerStatus.subtitle.isNullOrBlank() || headerStatus.showUpdating) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        if (headerStatus.showUpdating) {
                                            CircularProgressIndicator(
                                                modifier = Modifier.size(14.dp),
                                                strokeWidth = 2.dp,
                                                color = colors.inkSecondary
                                            )
                                        }
                                        if (!headerStatus.subtitle.isNullOrBlank()) {
                                            Text(
                                                text = headerStatus.subtitle,
                                                style = RaavuType.footnote,
                                                color = colors.inkSecondary,
                                                modifier = Modifier.testTag("trends_header_subtitle")
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if (!staleReadWarning.isNullOrBlank()) {
                        item(key = "trends_stale_warning") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                RaavuBanner(
                                    text = staleReadWarning,
                                    modifier = Modifier.testTag("trends_stale_warning_banner")
                                )
                            }
                        }
                    }

                    val syncProblem = snapshot?.syncProblemText
                    if (!syncProblem.isNullOrBlank()) {
                        item(key = "trends_sync_problem") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                RaavuBanner(
                                    text = syncProblem,
                                    modifier = Modifier.testTag("trends_sync_problem_banner")
                                )
                            }
                        }
                    }

                    // Last week card (above the 7/30 range picker, matching TrendsScreen.swift:61).
                    snapshot?.weekReview?.let { week ->
                        item(key = "trends_week_review") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                WeekReviewSectionCard(review = week, canRevealMore = onCanReveal)
                            }
                        }
                    }

                    if ((snapshot == null || stalePrivacyPage) && loadError != null) {
                        item(key = "trends_load_error") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                TodayEmptyStateCard(
                                    message = "Couldn't read your ring data just now. Pull down to try again.",
                                    spinning = false,
                                    actionLabel = null,
                                    onAction = {},
                                    modifier = Modifier.testTag("trends_load_error")
                                )
                            }
                        }
                    } else if (snapshot == null || stalePrivacyPage) {
                        item(key = "trends_loading") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                TodayLoadingSkeleton(
                                    message = if (liveSyncStatus?.isSyncing == true) "Your ring is syncing…" else "Reading your ring data…"
                                )
                            }
                        }
                    } else if (snapshot.emptyState != null) {
                        // Small S1: Keep the 7/30 range picker visible when history has readings but
                        // the chosen range has no trend numbers, matching iOS TrendsScreen.swift:67-73.
                        if (snapshot.emptyState == "no_trends_in_range") {
                            item(key = "trends_range_picker") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    TrendsRangeSegmentedControl(
                                        selectedRangeDays = rangeDays,
                                        onSelectRange = onSelectRange
                                    )
                                }
                            }
                        }
                        if (snapshot.emptyState != "newer_version") {
                            item(key = "trends_empty") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    TodayEmptyStateCard(
                                        message = snapshot.emptyMessage ?: "No trends yet. They fill in as the ring records more days.",
                                        detail = snapshot.emptyDetail,
                                        spinning = snapshot.emptySpinning,
                                        actionLabel = null,
                                        onAction = {},
                                        modifier = Modifier.testTag("trends_empty_state")
                                    )
                                }
                            }
                        }
                    } else {
                        // 7 days / 30 days segmented selector.
                        item(key = "trends_range_picker") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                TrendsRangeSegmentedControl(
                                    selectedRangeDays = rangeDays,
                                    onSelectRange = onSelectRange
                                )
                            }
                        }

                        // Scores card (Readiness, Sleep, Activity).
                        snapshot.scores?.let { scores ->
                            item(key = "trends_scores") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    DashCard(
                                        title = scores.title,
                                        modifier = Modifier.testTag("trends_scores_card")
                                    ) {
                                        if (scores.allEmpty) {
                                            Text(
                                                text = scores.emptyMessage,
                                                style = RaavuType.body,
                                                color = colors.inkSecondary
                                            )
                                        } else {
                                            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)) {
                                                for (row in scores.rows) {
                                                    ScoreTrendRowCanvas(
                                                        row = row,
                                                        dayLabels = snapshot.dayLabels,
                                                        onInfoTap = { reveal { activeExplainerId = row.explainerId } }
                                                    )
                                                }
                                                Text(
                                                    text = scores.caption,
                                                    style = RaavuType.caption,
                                                    color = colors.inkSecondary
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Recovery card (RHR, HRV, Skin temp, Blood oxygen estimate).
                        if (snapshot.recovery.isNotEmpty()) {
                            item(key = "trends_recovery") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    DashCard(
                                        title = "Recovery",
                                        modifier = Modifier.testTag("trends_recovery_card")
                                    ) {
                                        snapshot.recovery.forEachIndexed { idx, chart ->
                                            if (idx > 0) RaavuHairline()
                                            TrendsMetricChartCanvas(
                                                chart = chart,
                                                dayLabels = snapshot.dayLabels,
                                                onInfoTap = { reveal { activeExplainerId = chart.explainerId } }
                                            )
                                        }
                                    }
                                }
                            }
                        }

                        // Stress and steps card (titled "Steps" when Hide stress is enabled).
                        if (snapshot.stress != null || snapshot.steps != null) {
                            item(key = "trends_stress_steps") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    DashCard(
                                        title = snapshot.stressAndStepsTitle,
                                        modifier = Modifier.testTag("trends_stress_steps_card")
                                    ) {
                                        snapshot.stress?.let { stress ->
                                            TrendsMetricChartCanvas(
                                                chart = stress,
                                                dayLabels = snapshot.dayLabels,
                                                onInfoTap = { reveal { activeExplainerId = stress.explainerId } }
                                            )
                                        }
                                        if (snapshot.stress != null && snapshot.steps != null) {
                                            RaavuHairline()
                                        }
                                        snapshot.steps?.let { steps ->
                                            TrendsStepsChartCanvas(
                                                chart = steps,
                                                dayLabels = snapshot.dayLabels,
                                                onInfoTap = { reveal { activeExplainerId = steps.explainerId } }
                                            )
                                        }
                                    }
                                }
                            }
                        }

                        // Weekdays vs weekends card.
                        snapshot.weekendSleep?.let { weekend ->
                            item(key = "trends_weekend_sleep") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    WeekendSleepSectionCard(weekend = weekend)
                                }
                            }
                        }

                        // Data coverage card.
                        snapshot.dataCoverage?.let { coverage ->
                            item(key = "trends_data_coverage") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    DataCoverageSectionCard(coverage = coverage)
                                }
                            }
                        }
                    }

                    // Wellness disclaimer footer (mirrors TrendsScreen.swift:394-403).
                    // Only show the chart-info tip when charts are present (supplied by Swift).
                    val footerLines = snapshot?.footerLines ?: listOf(
                        "For general wellness only. Not a medical device."
                    )
                    if (footerLines.isNotEmpty()) {
                        item(key = "trends_footer") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 4.dp, vertical = RaavuSpace.s),
                                    verticalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    for (line in footerLines) {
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
    }

    if (!isPrivacyCovered && snapshot != null) {
        activeExplainerId?.let { id ->
            val exp = snapshot.explainers[id]
            if (exp != null) {
                MetricExplainerBottomSheet(
                    explainer = exp,
                    currentLine = null,
                    onDismiss = { activeExplainerId = null }
                )
            } else {
                activeExplainerId = null
            }
        }
    }
}

@Composable
private fun TrendsRangeSegmentedControl(
    selectedRangeDays: Int,
    onSelectRange: (Int) -> Unit
) {
    val colors = LocalRaavuColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(RaavuRadius.inner))
            .background(colors.track)
            .padding(4.dp)
            .testTag("trends_range_picker"),
        horizontalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        for ((days, label) in listOf(7 to "7 days", 30 to "30 days")) {
            val isSelected = selectedRangeDays == days
            Box(
                modifier = Modifier
                    .weight(1f)
                    .defaultMinSize(minHeight = 48.dp)
                    .clip(RoundedCornerShape(RaavuRadius.inner - 3.dp))
                    .background(if (isSelected) colors.card else androidx.compose.ui.graphics.Color.Transparent)
                    .then(
                        if (isSelected) Modifier.border(0.75.dp, colors.hairline, RoundedCornerShape(RaavuRadius.inner - 3.dp))
                        else Modifier
                    )
                    .clickable(role = Role.Tab) { onSelectRange(days) }
                    .semantics(mergeDescendants = true) { selected = isSelected }
                    .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.s)
                    .testTag("trends_range_$days"),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = label,
                    style = RaavuType.body.copy(fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal),
                    color = if (isSelected) colors.inkPrimary else colors.inkSecondary,
                    textAlign = TextAlign.Center
                )
            }
        }
    }
}

@Composable
private fun WeekReviewSectionCard(
    review: WeekReviewInfo,
    canRevealMore: () -> Boolean = { true }
) {
    val colors = LocalRaavuColors.current
    val reduceMotion = LocalReduceMotion.current
    var showMore by rememberSaveable(review.weekEnd) { mutableStateOf(false) }

    DashCard(
        title = review.title,
        trailing = review.rangeLabel,
        modifier = Modifier.testTag("trends_week_review_card")
    ) {
        if (!review.settled) {
            Text(
                text = review.waitingText,
                style = RaavuType.body,
                color = colors.inkSecondary,
                modifier = Modifier.testTag("week_review_waiting")
            )
        } else if (!review.enoughDays) {
            Text(
                text = review.notEnoughText,
                style = RaavuType.body,
                color = colors.inkSecondary,
                modifier = Modifier.testTag("week_review_not_enough")
            )
        } else {
            Text(
                text = review.headline,
                style = RaavuType.body,
                color = colors.inkPrimary,
                modifier = Modifier.testTag("week_review_headline")
            )
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                for (row in review.mainRows) {
                    WeekReviewRowView(row = row)
                }
            }
            RaavuHairline()
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp)
                    .clip(RoundedCornerShape(RaavuRadius.inner))
                    .clickable(role = Role.Button) {
                        if (!showMore) {
                            if (canRevealMore()) showMore = true
                        } else {
                            showMore = false
                        }
                    }
                    .semantics(mergeDescendants = true) {
                        contentDescription = if (showMore) "${review.moreTitle}, expanded" else "${review.moreTitle}, folded"
                    }
                    .padding(vertical = RaavuSpace.xs)
                    .testTag("week_review_more_button"),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = review.moreTitle,
                    style = RaavuType.moduleTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier.weight(1f)
                )
                RaavuSymbol(
                    name = if (showMore) "chevron.up" else "chevron.down",
                    tint = colors.inkSecondary,
                    size = 16.dp
                )
            }
            AnimatedVisibility(
                visible = showMore,
                enter = if (reduceMotion) EnterTransition.None else fadeIn() + expandVertically(),
                exit = if (reduceMotion) ExitTransition.None else fadeOut() + shrinkVertically()
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = RaavuSpace.s)
                        .testTag("week_review_more_content"),
                    verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
                ) {
                    for (row in review.moreRows) {
                        WeekReviewRowView(row = row)
                    }
                    Text(
                        text = review.coverage,
                        style = RaavuType.caption,
                        color = colors.inkSecondary
                    )
                }
            }
            Text(
                text = review.caption,
                style = RaavuType.caption,
                color = colors.inkSecondary
            )
        }
    }
}

@Composable
private fun WeekReviewRowView(row: WeekReviewRow) {
    val colors = LocalRaavuColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) { contentDescription = row.spoken },
        verticalArrangement = Arrangement.spacedBy(2.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = row.title,
                style = RaavuType.body,
                color = colors.inkPrimary,
                modifier = Modifier.weight(1f)
            )
            if (row.value.isNotEmpty()) {
                Spacer(modifier = Modifier.width(RaavuSpace.s))
                Text(
                    text = row.value,
                    style = RaavuType.monoBody.copy(fontWeight = FontWeight.SemiBold),
                    color = if (row.value == "–") colors.inkSecondary else colors.inkPrimary
                )
            }
        }
        if (row.caption.isNotEmpty()) {
            Text(
                text = row.caption,
                style = RaavuType.caption,
                color = colors.inkSecondary
            )
        }
    }
}

@Composable
private fun WeekendSleepSectionCard(weekend: WeekendSleepInfo) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val rows = listOf(
        Triple("Bedtime", weekend.weekdayBedtime, weekend.weekendBedtime),
        Triple("Wake time", weekend.weekdayWake, weekend.weekendWake),
        Triple(weekend.durationLabel, weekend.weekdayDuration, weekend.weekendDuration)
    )
    DashCard(
        title = weekend.title,
        modifier = Modifier.testTag("trends_weekend_sleep_card")
    ) {
        Text(text = weekend.summaryLine, style = RaavuType.body, color = colors.inkPrimary)
        if (fontScale >= 1.6f) {
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                rows.forEachIndexed { idx, (label, wd, we) ->
                    Column(
                        modifier = Modifier.clearAndSetSemantics {
                            semanticsTestTag = "weekend_sleep_row_$idx"
                            contentDescription = "$label. Weekdays $wd. Weekends $we."
                        },
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(text = label, style = RaavuType.moduleTitle, color = colors.inkSecondary)
                        Text(text = "Weekdays: $wd", style = RaavuType.monoBody, color = colors.inkPrimary)
                        Text(text = "Weekends: $we", style = RaavuType.monoBody, color = colors.inkPrimary)
                    }
                }
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                Row(modifier = Modifier.fillMaxWidth()) {
                    Spacer(modifier = Modifier.weight(1.1f))
                    Text(
                        text = "Weekdays",
                        style = RaavuType.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkSecondary,
                        modifier = Modifier.weight(1f)
                    )
                    Text(
                        text = "Weekends",
                        style = RaavuType.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkSecondary,
                        modifier = Modifier.weight(1f)
                    )
                }
                rows.forEachIndexed { idx, (label, wd, we) ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clearAndSetSemantics {
                                semanticsTestTag = "weekend_sleep_row_$idx"
                                contentDescription = "$label. Weekdays $wd. Weekends $we."
                            },
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = label,
                            style = RaavuType.body,
                            color = colors.inkSecondary,
                            modifier = Modifier.weight(1.1f)
                        )
                        Text(
                            text = wd,
                            style = RaavuType.monoBody,
                            color = colors.inkPrimary,
                            modifier = Modifier.weight(1f)
                        )
                        Text(
                            text = we,
                            style = RaavuType.monoBody,
                            color = colors.inkPrimary,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
            }
        }
        Text(text = weekend.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

@Composable
private fun DataCoverageSectionCard(coverage: DataCoverageInfo) {
    val colors = LocalRaavuColors.current
    var selectedCellId by rememberSaveable(coverage.summaryLine) { mutableStateOf<String?>(null) }
    val selectedCell = remember(coverage, selectedCellId) {
        if (selectedCellId == null) null
        else coverage.rows.asSequence().flatMap { it.cells.asSequence() }.firstOrNull { it.id == selectedCellId }
    }

    DashCard(
        title = coverage.title,
        modifier = Modifier.testTag("trends_data_coverage_card")
    ) {
        Text(text = coverage.summaryLine, style = RaavuType.body, color = colors.inkPrimary)
        // Blocking 6: Keep every coverage dot target 48 dp tall with zero overlap; when the card is
        // narrower than 400 dp (64 dp label + 7 × 48 dp), stack each metric label above its 7 dots
        // so the dots share the full card width (~49 dp on a 411 dp phone, ~36 dp on a 320 dp phone).
        BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
            val sideBySide = maxWidth >= 400.dp
            Column(verticalArrangement = Arrangement.spacedBy(if (sideBySide) 2.dp else RaavuSpace.xs)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (sideBySide) {
                        Spacer(modifier = Modifier.width(64.dp))
                    }
                    for (h in coverage.dayHeaders) {
                        Text(
                            text = h.weekdayShort,
                            style = RaavuType.axis,
                            color = colors.inkSecondary,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
                for (row in coverage.rows) {
                    if (sideBySide) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = row.metricLabel,
                                style = RaavuType.caption,
                                color = colors.inkSecondary,
                                modifier = Modifier.width(64.dp)
                            )
                            for (cell in row.cells) {
                                DataCoverageDotCell(
                                    cell = cell,
                                    isSelected = selectedCellId == cell.id,
                                    onToggle = {
                                        selectedCellId = if (selectedCellId == cell.id) null else cell.id
                                    },
                                    modifier = Modifier.weight(1f)
                                )
                            }
                        }
                    } else {
                        Column(
                            modifier = Modifier.fillMaxWidth(),
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            Text(
                                text = row.metricLabel,
                                style = RaavuType.caption,
                                color = colors.inkSecondary
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                for (cell in row.cells) {
                                    DataCoverageDotCell(
                                        cell = cell,
                                        isSelected = selectedCellId == cell.id,
                                        onToggle = {
                                            selectedCellId = if (selectedCellId == cell.id) null else cell.id
                                        },
                                        modifier = Modifier.weight(1f)
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        if (selectedCell != null) {
            Text(
                text = selectedCell.explanation,
                style = RaavuType.caption,
                color = colors.inkPrimary,
                modifier = Modifier.testTag("data_coverage_explanation")
            )
        } else {
            Text(
                text = coverage.defaultCaption,
                style = RaavuType.caption,
                color = colors.inkSecondary,
                modifier = Modifier.testTag("data_coverage_default_caption")
            )
        }
    }
}

@Composable
private fun DataCoverageDotCell(
    cell: local.example.raavu.engine.DataCoverageCell,
    isSelected: Boolean,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val dotColor = when (cell.state) {
        "recorded" -> colors.statusGoodInk
        "partial" -> colors.statusFairInk
        else -> colors.inkSecondary.copy(alpha = 0.35f)
    }
    Box(
        modifier = modifier
            .defaultMinSize(minHeight = 48.dp)
            .clip(RoundedCornerShape(RaavuRadius.mark))
            .clickable(role = Role.Button, onClick = onToggle)
            .semantics {
                contentDescription = cell.accessibilityLabel
                selected = isSelected
            }
            .testTag("coverage_dot_${cell.id}"),
        contentAlignment = Alignment.Center
    ) {
        Box(
            modifier = Modifier
                .size(14.dp)
                .clip(CircleShape)
                .background(dotColor)
                .then(
                    if (isSelected) Modifier.border(1.5.dp, colors.inkPrimary, CircleShape)
                    else Modifier
                )
        )
    }
}
