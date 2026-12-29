package local.example.raavu.ui

import android.os.SystemClock
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.PrivacyCoverInfo
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayPageSnapshot

/**
 * The complete Today tab screen rendered purely from a Swift `TodayPageSnapshot`.
 * Supports all four moments, earlier-day swipe + day picker + TalkBack actions (including on the
 * dim Good night page), pull-to-refresh, foldable cards, metric explainer sheets, Readiness score
 * points sheet, dimmed transition when switching days, and all empty/error states.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalComposeUiApi::class)
@Composable
fun TodayScreen(
    snapshot: TodayPageSnapshot?,
    loadError: EngineError?,
    staleReadWarning: String? = null,
    liveSyncStatus: SyncStatus? = null,
    isRefreshing: Boolean,
    isLoadingDifferentDay: Boolean,
    nightNumbersDay: String?,
    onSetNightNumbersDay: (String?) -> Unit,
    morningOpen: Boolean,
    onSetMorningOpen: (Boolean) -> Unit,
    onRefresh: () -> Unit,
    onSelectDay: (String) -> Unit,
    onMoveDay: (Int) -> Unit,
    onToggleCardFold: (String) -> Unit,
    onCanReveal: () -> Boolean = { true },
    onNavigateToRing: () -> Unit,
    privacyModeActive: Boolean = false,
    privacyCover: PrivacyCoverInfo = PrivacyCoverInfo(),
    onOpenPrivacySettings: (() -> Unit)? = null,
    onOpenSleepTimes: (String) -> Unit = {},
    onOpenExampleMorning: () -> Unit = {},
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val listState = rememberLazyListState()
    val headerScrolledOut by remember {
        derivedStateOf { listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 110 }
    }

    // Save open sheet identifiers + source across rotation and resolve live payloads from the latest snapshot.
    var showDayPicker by rememberSaveable { mutableStateOf(false) }
    var showPointsSheet by rememberSaveable { mutableStateOf(false) }
    var showRevisionSheet by rememberSaveable { mutableStateOf(false) }
    var activeExplainerId by rememberSaveable { mutableStateOf<String?>(null) }
    var activeExplainerSource by rememberSaveable { mutableStateOf<String?>(null) }
    var activeComparisonTitle by rememberSaveable { mutableStateOf<String?>(null) }
    var lastScrubMs by remember { mutableLongStateOf(0L) }

    val isPrivacyCovered = privacyModeActive
    val stalePrivacyPage = !isPrivacyCovered && snapshot?.emptyState == "privacy_mode"

    fun reveal(action: () -> Unit) {
        if (onCanReveal()) action()
    }

    // Promise P2: Turning Privacy mode on immediately dismisses every open reading sheet/dialog.
    LaunchedEffect(isPrivacyCovered) {
        if (isPrivacyCovered) {
            showDayPicker = false
            showPointsSheet = false
            showRevisionSheet = false
            activeExplainerId = null
            activeExplainerSource = null
            activeComparisonTitle = null
        }
    }

    val showingNightPage = !isPrivacyCovered &&
        snapshot != null &&
        snapshot.emptyState == null &&
        snapshot.nightPageDefault &&
        nightNumbersDay != snapshot.selectedIso

    val bgColor = if (showingNightPage) colors.nightGround else colors.page
    val washTint = if (!showingNightPage && !isPrivacyCovered) colors.momentWashTint(snapshot?.momentGlow) else null
    val topWashBrush = washTint?.let { tint ->
        // Matches `MomentWash` 3-stop gradient in `MomentCards.swift:505-511`.
        Brush.verticalGradient(
            colorStops = arrayOf(
                0.0f to tint,
                0.45f to tint.copy(alpha = tint.alpha * 0.55f),
                1.0f to Color.Transparent
            ),
            endY = 620f
        )
    }

    // Keep horizontal day-change swipe active on Good night AND while another day is loading
    // (Points 2, 13, 19). Observes Initial pass so old-day touch blocking never eats rapid swipes,
    // and consumes clear horizontal swipes on Main pass (after children like IntradayLineCanvas)
    // so swiping across a clickable row never fires an accidental tap. Keyed only on
    // `swipeThresholdPx` (never `snapshot.selectedIso`) so an arriving snapshot never cancels a drag.
    val canSwipe = !isPrivacyCovered && snapshot != null && snapshot.emptyState == null && snapshot.availableDays.size > 1
    val currentOnMoveDay by rememberUpdatedState(onMoveDay)
    val currentIsLoadingDay by rememberUpdatedState(isLoadingDifferentDay)
    val swipeThresholdPx = with(LocalDensity.current) { 48.dp.toPx() }
    val swipeModifier = if (canSwipe) {
        Modifier.pointerInput(swipeThresholdPx) {
            awaitEachGesture {
                val touchSlop = viewConfiguration.touchSlop
                val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                val startPos = down.position
                var lastPos = startPos
                var horizontalCommitted = false
                var childClaimedDrag = false
                while (true) {
                    val initialEvent = awaitPointerEvent(PointerEventPass.Initial)
                    val initialChange = initialEvent.changes.firstOrNull { it.id == down.id } ?: break
                    lastPos = initialChange.position

                    val mainEvent = awaitPointerEvent(PointerEventPass.Main)
                    val mainChange = mainEvent.changes.firstOrNull { it.id == down.id } ?: break
                    val curDx = mainChange.position.x - startPos.x
                    val curDy = mainChange.position.y - startPos.y
                    if (!currentIsLoadingDay && mainChange.isConsumed && mainChange.pressed) {
                        childClaimedDrag = true
                    } else if (!horizontalCommitted &&
                        !mainChange.isConsumed &&
                        kotlin.math.abs(curDx) > touchSlop &&
                        kotlin.math.abs(curDx) > kotlin.math.abs(curDy) * 2f
                    ) {
                        horizontalCommitted = true
                    }
                    if (horizontalCommitted && !mainChange.isConsumed) {
                        mainChange.consume()
                    }
                    if (!initialChange.pressed || !mainChange.pressed) break
                }
                val dx = lastPos.x - startPos.x
                val dy = lastPos.y - startPos.y
                val sinceScrub = SystemClock.elapsedRealtime() - lastScrubMs
                if (!childClaimedDrag &&
                    sinceScrub > 600L &&
                    kotlin.math.abs(dx) > swipeThresholdPx &&
                    kotlin.math.abs(dx) > kotlin.math.abs(dy) * 2f
                ) {
                    if (dx > 0f) currentOnMoveDay(-1) else currentOnMoveDay(1)
                }
            }
        }
    } else {
        Modifier
    }

    // Point 19: While another day loads, dim the previous day's cards, turn touches off on those
    // cards, and hide them from TalkBack (matching `TodayView.swift:404-411`) while keeping the
    // day header and outer horizontal swipe active.
    val loadingDayCardModifier = if (isLoadingDifferentDay) {
        Modifier
            .alpha(0.42f)
            .pointerInput(Unit) {
                awaitPointerEventScope {
                    while (true) {
                        val event = awaitPointerEvent(PointerEventPass.Initial)
                        event.changes.forEach { it.consume() }
                    }
                }
            }
            .clearAndSetSemantics { hideFromAccessibility() }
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
            if (!isPrivacyCovered && snapshot != null && snapshot.emptyState == null && !showingNightPage && headerScrolledOut) {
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
                                enabled = snapshot.availableDays.isNotEmpty() && !isLoadingDifferentDay,
                                role = Role.Button,
                                onClick = { reveal { showDayPicker = true } }
                            )
                            .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.s)
                            .semantics { contentDescription = "Day shown: ${snapshot.selectedLongDay}" },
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
                val sectionSpacing = if (snapshot?.compactDashboard == true) RaavuSpace.m else RaavuSpace.xl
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
                    verticalArrangement = Arrangement.spacedBy(sectionSpacing)
                ) {
                    if (isPrivacyCovered) {
                        // Promise P2: Compose zero readings, charts, rings, tints, or explainers.
                        item(key = "today_privacy_cover") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)) {
                                    Text(
                                        text = "Today",
                                        style = RaavuType.pageTitle,
                                        color = colors.inkPrimary,
                                        modifier = Modifier.padding(horizontal = 4.dp)
                                    )
                                    PrivacyCoverCard(
                                        cover = privacyCover,
                                        onOpenSettings = onOpenPrivacySettings
                                    )
                                }
                            }
                        }
                    } else if ((snapshot == null || stalePrivacyPage) && loadError != null) {
                        // Point 8: First read failed -> plain "couldn't read" page with footer, never stuck loading.
                        item(key = "first_read_error") {
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                                    Text(
                                        text = "Today",
                                        style = RaavuType.pageTitle,
                                        color = colors.inkPrimary,
                                        modifier = Modifier.padding(horizontal = 4.dp)
                                    )
                                    TodayEmptyStateCard(
                                        message = "Couldn't read your ring data just now. Pull down to try again.",
                                        detail = null,
                                        spinning = false,
                                        actionLabel = null,
                                        onAction = {},
                                        modifier = Modifier.testTag("today_load_error")
                                    )
                                    FooterLinesBlock(
                                        lines = listOf(
                                            "Scores are simple documented estimates, not medical numbers.",
                                            "For general wellness only. Not a medical device."
                                        ),
                                        color = colors.inkSecondary
                                    )
                                }
                            }
                        }
                    } else if (snapshot == null || stalePrivacyPage) {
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
                                            detail = snapshot.emptyDetail,
                                            spinning = snapshot.emptySpinning,
                                            actionLabel = snapshot.emptyActionLabel,
                                            onAction = onNavigateToRing,
                                            secondaryActionLabel = snapshot.emptySecondaryActionLabel,
                                            onSecondaryAction = onOpenExampleMorning
                                        )
                                    }
                                    if (snapshot.footerLines.isNotEmpty()) {
                                        FooterLinesBlock(
                                            lines = snapshot.footerLines,
                                            color = colors.inkSecondary
                                        )
                                    }
                                }
                            }
                        }
                    } else if (showingNightPage && snapshot.nightPage != null) {
                        // Point 13 (C5): Keep failed-sync banner, swipe/picker/TalkBack day navigation, and footer.
                        val dayIndex = snapshot.availableDays.indexOfFirst { it.iso == snapshot.selectedIso }
                        val hasPrev = dayIndex > 0
                        val hasNext = dayIndex >= 0 && dayIndex < snapshot.availableDays.lastIndex

                        if (!staleReadWarning.isNullOrBlank()) {
                            item(key = "night_stale_warning_banner") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    RaavuBanner(
                                        text = staleReadWarning,
                                        modifier = Modifier.testTag("today_stale_warning_banner")
                                    )
                                }
                            }
                        }

                        if (!snapshot.syncProblemText.isNullOrBlank()) {
                            item(key = "night_sync_problem_banner") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    RaavuBanner(
                                        text = snapshot.syncProblemText,
                                        modifier = Modifier.testTag("night_sync_problem_banner")
                                    )
                                }
                            }
                        }

                        item(key = "night_page") {
                            Box(
                                modifier = Modifier
                                    .widthIn(max = RaavuSpace.maxPageWidth)
                                    .fillMaxWidth()
                                    .then(loadingDayCardModifier)
                            ) {
                                NightMomentFullPage(
                                    night = snapshot.nightPage,
                                    selectedLongDay = snapshot.selectedLongDay,
                                    hasPreviousDay = hasPrev,
                                    hasNextDay = hasNext,
                                    onShowNumbers = { onSetNightNumbersDay(snapshot.selectedIso) },
                                    onOpenDayPicker = { if (snapshot.availableDays.isNotEmpty()) reveal { showDayPicker = true } },
                                    onMoveDay = onMoveDay
                                )
                            }
                        }

                        if (snapshot.footerLines.isNotEmpty()) {
                            item(key = "night_footer") {
                                Box(
                                    modifier = Modifier
                                        .widthIn(max = RaavuSpace.maxPageWidth)
                                        .fillMaxWidth()
                                        .then(loadingDayCardModifier)
                                ) {
                                    FooterLinesBlock(
                                        lines = snapshot.footerLines,
                                        color = colors.nightAmberDim,
                                        modifier = Modifier.testTag("night_footer")
                                    )
                                }
                            }
                        }
                    } else {
                        val dayIndex = snapshot.availableDays.indexOfFirst { it.iso == snapshot.selectedIso }
                        val hasPrev = dayIndex > 0
                        val hasNext = dayIndex >= 0 && dayIndex < snapshot.availableDays.lastIndex

                        item(key = "day_header") {
                            val headerStatus = TodayStateLogic.resolveLiveHeaderStatus(snapshot, liveSyncStatus)
                            Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                DayHeaderSection(
                                    title = snapshot.headerTitle,
                                    selectedLongDay = snapshot.selectedLongDay,
                                    subtitle = headerStatus.subtitle,
                                    momentSymbol = snapshot.momentSymbol,
                                    momentGlow = snapshot.momentGlow,
                                    canJumpToToday = snapshot.canJumpToToday,
                                    showUpdating = headerStatus.showUpdating,
                                    hasPreviousDay = hasPrev,
                                    hasNextDay = hasNext,
                                    onOpenDayPicker = { if (snapshot.availableDays.isNotEmpty()) reveal { showDayPicker = true } },
                                    onJumpToToday = { onSelectDay(snapshot.todayIso) },
                                    onMoveDay = onMoveDay
                                )
                            }
                        }

                        if (!staleReadWarning.isNullOrBlank()) {
                            item(key = "stale_warning_banner") {
                                Box(modifier = Modifier.widthIn(max = RaavuSpace.maxPageWidth).fillMaxWidth()) {
                                    RaavuBanner(
                                        text = staleReadWarning,
                                        modifier = Modifier.testTag("today_stale_warning_banner")
                                    )
                                }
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
                                        RaavuSymbol(name = "moon", tint = colors.inkPrimary, size = 16.dp)
                                        Spacer(modifier = Modifier.padding(horizontal = 4.dp))
                                        Text(text = snapshot.backToNightLabel, style = RaavuType.body, color = colors.inkPrimary)
                                    }
                                }
                            }
                        }

                        items(
                            count = snapshot.slots.size,
                            key = { idx -> "slot_${snapshot.selectedIso}_${snapshot.slots[idx].key}" }
                        ) { idx ->
                            val slot = snapshot.slots[idx]
                            Box(
                                modifier = Modifier
                                    .widthIn(max = RaavuSpace.maxPageWidth)
                                    .fillMaxWidth()
                                    .then(loadingDayCardModifier)
                            ) {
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
                                                Column(
                                                    modifier = Modifier.fillMaxWidth(),
                                                    verticalArrangement = Arrangement.spacedBy(sectionSpacing)
                                                ) {
                                                    ScoreHeroCard(
                                                        hero = hero,
                                                        onExplainScore = { s ->
                                                            reveal {
                                                                activeExplainerId = s.explainerId
                                                                activeExplainerSource = "hero_score"
                                                            }
                                                        },
                                                        onCompareScore = { s -> reveal { activeComparisonTitle = s.title } },
                                                        onOpenPoints = { reveal { showPointsSheet = true } },
                                                        onExplainVital = { v ->
                                                            reveal {
                                                                activeExplainerId = v.explainerId
                                                                activeExplainerSource = "hero_vital"
                                                            }
                                                        }
                                                    )
                                                    if (snapshot.heroFolds) {
                                                        Box(
                                                            modifier = Modifier
                                                                .fillMaxWidth()
                                                                .defaultMinSize(minHeight = 48.dp)
                                                                .clickable(role = Role.Button) { onSetMorningOpen(false) }
                                                                .semantics(mergeDescendants = true) {
                                                                    contentDescription = "${slot.showLessLabel}, ${snapshot.morningFoldTitle}"
                                                                }
                                                                .padding(horizontal = RaavuSpace.s),
                                                            contentAlignment = Alignment.CenterEnd
                                                        ) {
                                                            Row(
                                                                verticalAlignment = Alignment.CenterVertically,
                                                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                                                            ) {
                                                                Text(
                                                                    text = slot.showLessLabel,
                                                                    style = RaavuType.footnote.copy(fontWeight = FontWeight.Medium),
                                                                    color = colors.inkSecondary
                                                                )
                                                                RaavuSymbol(name = "chevron.up", tint = colors.inkSecondary, size = 14.dp)
                                                            }
                                                        }
                                                    }
                                                    snapshot.scoreRevision?.let { rev ->
                                                        ScoreRevisionNoticeCard(
                                                            revision = rev,
                                                            onClick = { reveal { showRevisionSheet = true } }
                                                        )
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
                                                ScoreDetailSectionCard(detail = detail)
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
                                                    onOpenExplainer = { id, source ->
                                                        reveal {
                                                            activeExplainerId = id
                                                            activeExplainerSource = source ?: "last_night_hr"
                                                        }
                                                    },
                                                    onCorrectSleepTimes = { onOpenSleepTimes(snapshot.selectedIso) }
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
                                                    onOpenVital = { v ->
                                                        reveal {
                                                            activeExplainerId = v.explainerId
                                                            activeExplainerSource = "vitals"
                                                        }
                                                    }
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
                                                    onOpenExplainer = { id, _ ->
                                                        reveal {
                                                            activeExplainerId = id
                                                            activeExplainerSource = "activity"
                                                        }
                                                    }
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
                                                    use24HourClock = snapshot.use24HourClock,
                                                    onScrubActivity = { lastScrubMs = SystemClock.elapsedRealtime() },
                                                    onOpenExplainer = { id, _ ->
                                                        reveal {
                                                            activeExplainerId = id
                                                            activeExplainerSource = "through_the_day"
                                                        }
                                                    }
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
                                Box(
                                    modifier = Modifier
                                        .widthIn(max = RaavuSpace.maxPageWidth)
                                        .fillMaxWidth()
                                        .then(loadingDayCardModifier)
                                ) {
                                    FooterLinesBlock(lines = snapshot.footerLines, color = colors.inkSecondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Modal sheets & dialogs resolved live from `snapshot` so they survive rotation and sync updates.
    if (!isPrivacyCovered && showDayPicker && snapshot != null && snapshot.availableDays.isNotEmpty()) {
        DayPickerSheet(
            days = snapshot.availableDays,
            selectedIso = snapshot.selectedIso,
            onSelectDay = onSelectDay,
            onDismiss = { showDayPicker = false }
        )
    }

    if (!isPrivacyCovered && showPointsSheet && snapshot != null) {
        val livePoints = snapshot.hero?.leadPoints
        if (livePoints != null) {
            ScorePointsBottomSheet(
                points = livePoints,
                onDismiss = { showPointsSheet = false }
            )
        } else {
            showPointsSheet = false
        }
    }

    if (!isPrivacyCovered && showRevisionSheet && snapshot != null) {
        val liveRev = snapshot.scoreRevision
        if (liveRev != null) {
            ScoreRevisionModalSheet(
                revision = liveRev,
                onDismiss = { showRevisionSheet = false }
            )
        } else {
            showRevisionSheet = false
        }
    }

    if (!isPrivacyCovered && snapshot != null) {
        activeExplainerId?.let { id ->
            val exp = snapshot.explainers[id]
            if (exp != null) {
                val liveCurrent = TodayStateLogic.resolveExplainerCurrent(
                    snapshot = snapshot,
                    source = activeExplainerSource,
                    explainerId = id
                )
                MetricExplainerBottomSheet(
                    explainer = exp,
                    currentLine = liveCurrent,
                    onDismiss = {
                        activeExplainerId = null
                        activeExplainerSource = null
                    }
                )
            } else {
                activeExplainerId = null
                activeExplainerSource = null
            }
        }

        activeComparisonTitle?.let { title ->
            val liveScore = snapshot.hero?.scores?.firstOrNull { it.title == title && it.comparisonLines.isNotEmpty() }
            if (liveScore != null) {
                ScoreComparisonDialog(
                    score = liveScore,
                    onExplain = {
                        reveal {
                            activeExplainerId = liveScore.explainerId
                            activeExplainerSource = "hero_score"
                        }
                    },
                    onDismiss = { activeComparisonTitle = null }
                )
            } else {
                activeComparisonTitle = null
            }
        }
    }
}

@Composable
private fun FooterLinesBlock(
    lines: List<String>,
    color: Color,
    modifier: Modifier = Modifier
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 4.dp, vertical = RaavuSpace.s),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        for (line in lines) {
            Text(text = line, style = RaavuType.footnote, color = color)
        }
        Spacer(modifier = Modifier.height(RaavuSpace.l))
    }
}
