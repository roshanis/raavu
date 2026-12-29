package local.example.raavu.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import local.example.raavu.engine.ExampleMorningInfo
import local.example.raavu.engine.FeatureItem
import local.example.raavu.engine.FeatureTourInfo
import local.example.raavu.engine.SettingsSnapshot
import local.example.raavu.engine.SetupStateInfo
import local.example.raavu.engine.SyncCandidate
import local.example.raavu.engine.SyncStatus

/**
 * Raavu's three-arc mark (Readiness 90%, Sleep 75%, Activity 60%), mirroring
 * `BrandMark` in `ios/RingDiary/RingDiary/DesignSystem.swift:340`. Respects system Remove
 * animations (`LocalReduceMotion`) and is hidden from TalkBack.
 */
@Composable
fun BrandMark(
    size: Dp = 96.dp,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val reduceMotion = LocalReduceMotion.current
    var shown by remember { mutableStateOf(reduceMotion) }
    LaunchedEffect(reduceMotion) {
        shown = true
    }
    val progress by animateFloatAsState(
        targetValue = if (shown) 1f else 0f,
        animationSpec = if (reduceMotion) {
            spring(stiffness = Spring.StiffnessHigh)
        } else {
            spring(dampingRatio = 0.82f, stiffness = Spring.StiffnessLow)
        },
        label = "brandMarkProgress"
    )
    val effectiveProgress = if (reduceMotion) 1f else progress

    Canvas(
        modifier = modifier
            .size(size)
            .testTag("brand_mark")
            .clearAndSetSemantics { hideFromAccessibility() }
    ) {
        val px = this.size.minDimension
        val line = px * (8f / 96f)
        val step = 2f * (line + px * (5f / 96f))

        fun drawArcRing(color: Color, trim: Float, diameter: Float) {
            val inset = (px - diameter) / 2f + line / 2f
            val arcSize = (diameter - line).coerceAtLeast(1f)
            val topLeft = Offset(inset, inset)
            drawArc(
                color = colors.track,
                startAngle = 0f,
                sweepAngle = 360f,
                useCenter = false,
                topLeft = topLeft,
                size = Size(arcSize, arcSize),
                style = Stroke(width = line)
            )
            val sweep = 360f * trim * effectiveProgress
            if (sweep > 0.5f) {
                drawArc(
                    color = color,
                    startAngle = -90f,
                    sweepAngle = sweep,
                    useCenter = false,
                    topLeft = topLeft,
                    size = Size(arcSize, arcSize),
                    style = Stroke(width = line, cap = StrokeCap.Round)
                )
            }
        }

        drawArcRing(colors.readiness, 0.90f, px)
        drawArcRing(colors.sleep, 0.75f, px - step)
        drawArcRing(colors.activity, 0.60f, px - 2f * step)
    }
}

/**
 * Full-screen first-time setup flow mirroring `SetupView.swift` (`FirstSetup` steps: Question,
 * Ring, Example Morning, Feature Tour).
 */
@Composable
fun SetupScreen(
    settings: SettingsSnapshot,
    syncStatus: SyncStatus?,
    settingsSaveError: String? = null,
    settingsSaveErrorOffersReset: Boolean = false,
    onResetSettings: () -> Unit = {},
    onStartWithRing: () -> Unit,
    onShowExample: () -> Unit,
    onBackToQuestion: () -> Unit,
    onKeepSavedRing: () -> Unit,
    onLeaveSetup: () -> Unit,
    onFinishSetup: () -> Unit,
    onTurnTourPage: (Int) -> Unit,
    onSearch: () -> Unit,
    onChooseCandidate: (String, Boolean) -> Unit,
    onCancelChoosing: () -> Unit,
    onSync: () -> Unit,
    onOpenAppSettings: () -> Unit,
    modifier: Modifier = Modifier
) {
    val setup = settings.setup
    when (setup.step) {
        null -> SetupQuestionScreen(
            setup = setup,
            canSaveSettings = settings.canSaveSettings,
            settingsProblemMessage = settings.settingsProblemMessage,
            settingsSaveErrorOffersReset = settingsSaveErrorOffersReset,
            onResetSettings = onResetSettings,
            onYes = onStartWithRing,
            onNo = onShowExample,
            modifier = modifier
        )
        "ring" -> SetupRingScreen(
            setup = setup,
            syncStatus = syncStatus,
            canSaveSettings = settings.canSaveSettings,
            settingsProblemMessage = settings.settingsProblemMessage,
            settingsSaveErrorOffersReset = settingsSaveErrorOffersReset,
            onResetSettings = onResetSettings,
            onBack = onBackToQuestion,
            onSearch = onSearch,
            onChooseCandidate = onChooseCandidate,
            onCancelChoosing = onCancelChoosing,
            onSync = onSync,
            onKeepSavedRing = onKeepSavedRing,
            onLeaveSetup = onLeaveSetup,
            onOpenAppSettings = onOpenAppSettings,
            modifier = modifier
        )
        "example" -> SetupExampleScreen(
            setup = setup,
            example = settings.exampleMorning,
            canSaveSettings = settings.canSaveSettings,
            settingsProblemMessage = settings.settingsProblemMessage,
            settingsSaveErrorOffersReset = settingsSaveErrorOffersReset,
            onResetSettings = onResetSettings,
            onBack = onBackToQuestion,
            onContinue = onLeaveSetup,
            onHaveRing = onStartWithRing,
            modifier = modifier
        )
        "tour" -> SetupTourScreen(
            setup = setup,
            tour = settings.tour,
            hasRing = syncStatus?.hasRing == true,
            canSaveSettings = settings.canSaveSettings,
            settingsProblemMessage = settings.settingsProblemMessage,
            settingsSaveErrorOffersReset = settingsSaveErrorOffersReset,
            onResetSettings = onResetSettings,
            onTurnPage = onTurnTourPage,
            onStartWithRing = onStartWithRing,
            onFinish = onFinishSetup,
            modifier = modifier
        )
        else -> SetupQuestionScreen(
            setup = setup,
            canSaveSettings = settings.canSaveSettings,
            settingsProblemMessage = settings.settingsProblemMessage,
            settingsSaveErrorOffersReset = settingsSaveErrorOffersReset,
            onResetSettings = onResetSettings,
            onYes = onStartWithRing,
            onNo = onShowExample,
            modifier = modifier
        )
    }
}

@Composable
private fun SetupPageScaffold(
    isFirst: Boolean,
    backLabel: String,
    onBack: (() -> Unit)?,
    testTag: String,
    scrollResetKey: Any = Unit,
    pinnedTopContent: (@Composable ColumnScope.() -> Unit)? = null,
    modifier: Modifier = Modifier,
    buttons: @Composable ColumnScope.() -> Unit,
    content: @Composable ColumnScope.() -> Unit
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    // Mirror SetupView.swift:32 — unpin buttons at large text sizes so they never eat half the screen.
    val pinned = fontScale < 1.4f
    val scrollState = rememberScrollState()

    // Point 13: Each tour page / ring setup phase begins scrolled to its top.
    LaunchedEffect(scrollResetKey) {
        scrollState.scrollTo(0)
    }

    if (onBack != null) {
        BackHandler(onBack = onBack)
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            .testTag(testTag),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = RaavuSpace.maxPageWidth)
                .fillMaxSize()
        ) {
            if (!isFirst) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minHeight = 48.dp)
                        .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.xs),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (onBack != null) {
                        Row(
                            modifier = Modifier
                                .defaultMinSize(minHeight = 48.dp)
                                .clip(RoundedCornerShape(RaavuRadius.inner))
                                .clickable(role = Role.Button, onClick = onBack)
                                .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.s)
                                .testTag("setup_back_button"),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            RaavuSymbol(name = "chevron.left", tint = colors.inkPrimary, size = 16.dp)
                            Text(text = backLabel, style = RaavuType.body, color = colors.inkPrimary)
                        }
                    }
                }
            }

            if (pinnedTopContent != null) {
                pinnedTopContent()
            }

            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(scrollState)
                    .padding(
                        horizontal = RaavuSpace.xxl,
                        vertical = if (isFirst) RaavuSpace.xxl else RaavuSpace.s
                    ),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)
            ) {
                content()
                if (!pinned) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = RaavuSpace.s, bottom = RaavuSpace.l),
                        verticalArrangement = Arrangement.spacedBy(RaavuSpace.m),
                        content = buttons
                    )
                }
            }

            if (pinned) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(colors.page)
                        .padding(horizontal = RaavuSpace.xxl, vertical = RaavuSpace.m),
                    verticalArrangement = Arrangement.spacedBy(RaavuSpace.m),
                    content = buttons
                )
            }
        }
    }
}

@Composable
private fun SetupPrimaryButton(
    label: String,
    onClick: () -> Unit,
    enabled: Boolean = true,
    tag: String? = null
) {
    val colors = LocalRaavuColors.current
    Button(
        onClick = onClick,
        enabled = enabled,
        colors = ButtonDefaults.buttonColors(
            containerColor = colors.prominent,
            contentColor = colors.onProminent
        ),
        contentPadding = PaddingValues(horizontal = RaavuSpace.xl, vertical = 14.dp),
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 52.dp)
            .then(if (tag != null) Modifier.testTag(tag) else Modifier)
    ) {
        Text(
            text = label,
            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
            textAlign = TextAlign.Center
        )
    }
}

@Composable
private fun SetupSecondaryButton(
    label: String,
    onClick: () -> Unit,
    enabled: Boolean = true,
    tag: String? = null
) {
    val colors = LocalRaavuColors.current
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.inkPrimary),
        border = BorderStroke(
            1.dp,
            if (enabled) colors.inkSecondary.copy(alpha = 0.45f) else colors.hairline
        ),
        contentPadding = PaddingValues(horizontal = RaavuSpace.xl, vertical = 14.dp),
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 52.dp)
            .then(if (tag != null) Modifier.testTag(tag) else Modifier)
    ) {
        Text(
            text = label,
            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
            textAlign = TextAlign.Center
        )
    }
}

@Composable
private fun SetupQuietButton(
    label: String,
    onClick: () -> Unit,
    enabled: Boolean = true,
    tag: String? = null
) {
    val colors = LocalRaavuColors.current
    TextButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .then(if (tag != null) Modifier.testTag(tag) else Modifier)
    ) {
        Text(
            text = label,
            style = RaavuType.body,
            color = if (enabled) colors.inkPrimary else colors.inkSecondary.copy(alpha = 0.5f),
            textAlign = TextAlign.Center
        )
    }
}

@Composable
private fun SetupStepRow(number: Int, text: String) {
    val colors = LocalRaavuColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
        verticalAlignment = Alignment.Top
    ) {
        Box(
            modifier = Modifier
                .size(26.dp)
                .clip(RoundedCornerShape(50))
                .background(colors.track),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = number.toString(),
                style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
                color = colors.inkPrimary
            )
        }
        Text(
            text = text,
            style = RaavuType.body,
            color = colors.inkPrimary,
            modifier = Modifier.weight(1f)
        )
    }
}

@Composable
private fun SetupQuestionScreen(
    setup: SetupStateInfo,
    canSaveSettings: Boolean,
    settingsProblemMessage: String?,
    settingsSaveErrorOffersReset: Boolean,
    onResetSettings: () -> Unit,
    onYes: () -> Unit,
    onNo: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val hasSettingsProblem = !settingsProblemMessage.isNullOrBlank()
    val offersReset = hasSettingsProblem || settingsSaveErrorOffersReset
    val blockSetupSteps = !canSaveSettings || settingsSaveErrorOffersReset
    var confirmingReset by rememberSaveable { mutableStateOf(false) }

    SetupPageScaffold(
        isFirst = true,
        backLabel = setup.backLabel,
        onBack = null,
        testTag = "setup_question_screen",
        modifier = modifier,
        buttons = {
            if (offersReset && blockSetupSteps) {
                SetupPrimaryButton(
                    label = "Start with fresh settings",
                    onClick = { confirmingReset = true },
                    tag = "reset_settings_button"
                )
            }
            SetupPrimaryButton(
                label = setup.yesLabel,
                onClick = onYes,
                enabled = !blockSetupSteps,
                tag = "setup_yes_button"
            )
            SetupSecondaryButton(
                label = setup.noLabel,
                onClick = onNo,
                enabled = !blockSetupSteps,
                tag = "setup_no_button"
            )
            if (offersReset && !blockSetupSteps) {
                SetupQuietButton(
                    label = "Start with fresh settings",
                    onClick = { confirmingReset = true },
                    tag = "reset_settings_button"
                )
            }
        }
    ) {
        BrandMark(size = 96.dp)
        if (hasSettingsProblem) {
            RaavuBanner(
                text = settingsProblemMessage!!,
                modifier = Modifier.testTag("setup_settings_problem_banner")
            )
        }
        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
            Text(
                text = "Raavu",
                style = RaavuType.pageTitle,
                color = colors.inkPrimary,
                modifier = Modifier.semantics { heading() }
            )
            Text(text = setup.promise, style = RaavuType.body, color = colors.inkPrimary)
            Text(text = setup.notMedical, style = RaavuType.footnote, color = colors.inkSecondary)
        }
        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
            Text(
                text = setup.question,
                style = RaavuType.cardTitle,
                color = colors.inkPrimary,
                modifier = Modifier.semantics { heading() }
            )
            Text(text = setup.supported, style = RaavuType.footnote, color = colors.inkSecondary)
        }
    }

    if (confirmingReset) {
        ResetSettingsConfirmDialog(
            onConfirm = {
                confirmingReset = false
                onResetSettings()
            },
            onDismiss = { confirmingReset = false }
        )
    }
}

@Composable
private fun SetupRingScreen(
    setup: SetupStateInfo,
    syncStatus: SyncStatus?,
    canSaveSettings: Boolean,
    settingsProblemMessage: String?,
    settingsSaveErrorOffersReset: Boolean,
    onResetSettings: () -> Unit,
    onBack: () -> Unit,
    onSearch: () -> Unit,
    onChooseCandidate: (String, Boolean) -> Unit,
    onCancelChoosing: () -> Unit,
    onSync: () -> Unit,
    onKeepSavedRing: () -> Unit,
    onLeaveSetup: () -> Unit,
    onOpenAppSettings: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val saved = syncStatus?.hasRing == true
    val isFinding = syncStatus?.isFinding == true
    val isSyncing = syncStatus?.isSyncing == true
    val phase = setup.phase
    val refusedReady = (phase == "ready" && setup.bluetoothRefused)
    val hasSettingsProblem = !settingsProblemMessage.isNullOrBlank()
    val offersReset = hasSettingsProblem || settingsSaveErrorOffersReset
    val blockSetupSteps = !canSaveSettings || settingsSaveErrorOffersReset

    var askingChooseAnother by rememberSaveable { mutableStateOf(false) }
    var showExactChanges by rememberSaveable { mutableStateOf(false) }
    var showSyncDetails by rememberSaveable { mutableStateOf(false) }
    var confirmingReset by rememberSaveable { mutableStateOf(false) }

    SetupPageScaffold(
        isFirst = false,
        backLabel = setup.backLabel,
        onBack = if (saved || isFinding || blockSetupSteps) null else onBack,
        testTag = "setup_ring_screen",
        scrollResetKey = phase,
        modifier = modifier,
        buttons = {
            if (offersReset && blockSetupSteps) {
                SetupPrimaryButton(
                    label = "Start with fresh settings",
                    onClick = { confirmingReset = true },
                    tag = "reset_settings_button"
                )
            }
            if (phase == "saved" && setup.firstSyncOffersSync) {
                SetupPrimaryButton(
                    label = setup.syncAgainLabel,
                    onClick = onSync,
                    enabled = !isSyncing,
                    tag = "setup_sync_again_button"
                )
                SetupSecondaryButton(
                    label = setup.goOnLabel,
                    onClick = onLeaveSetup,
                    enabled = !blockSetupSteps,
                    tag = "setup_continue_button"
                )
            } else if (phase == "saved") {
                SetupPrimaryButton(
                    label = setup.goOnLabel,
                    onClick = onLeaveSetup,
                    enabled = !blockSetupSteps,
                    tag = "setup_continue_button"
                )
            } else if (!setup.searchButtonLabel.isNullOrBlank()) {
                if (setup.bluetoothRefused) {
                    SetupPrimaryButton(
                        label = setup.openSettingsLabel,
                        onClick = onOpenAppSettings,
                        tag = "setup_open_settings_button"
                    )
                }
                if (phase == "found" || setup.bluetoothRefused) {
                    SetupSecondaryButton(
                        label = setup.searchButtonLabel,
                        onClick = onSearch,
                        tag = "setup_search_button"
                    )
                } else {
                    SetupPrimaryButton(
                        label = setup.searchButtonLabel,
                        onClick = onSearch,
                        tag = "setup_search_button"
                    )
                }
            }
            if (offersReset && !blockSetupSteps) {
                SetupSecondaryButton(
                    label = "Start with fresh settings",
                    onClick = { confirmingReset = true },
                    tag = "reset_settings_button"
                )
            }

            if (phase == "saved") {
                SetupQuietButton(
                    label = setup.chooseAnotherLabel,
                    onClick = { askingChooseAnother = true },
                    enabled = !isFinding && !isSyncing,
                    tag = "setup_choose_another_button"
                )
            } else if (phase != "connecting") {
                if (saved) {
                    SetupQuietButton(
                        label = setup.keepSavedLabel,
                        onClick = onKeepSavedRing,
                        enabled = !isFinding && !blockSetupSteps,
                        tag = "setup_keep_saved_button"
                    )
                } else {
                    SetupQuietButton(
                        label = setup.laterLabel,
                        onClick = onLeaveSetup,
                        enabled = !blockSetupSteps,
                        tag = "setup_later_button"
                    )
                }
            }
        }
    ) {
        Text(
            text = setup.title,
            style = RaavuType.pageTitle,
            color = colors.inkPrimary,
            modifier = Modifier
                .semantics { heading() }
                .testTag("setup_ring_title")
        )

        if (hasSettingsProblem) {
            RaavuBanner(
                text = settingsProblemMessage!!,
                modifier = Modifier.testTag("setup_settings_problem_banner")
            )
        }
        val choiceProblem = syncStatus?.choiceMessage
        if (!choiceProblem.isNullOrBlank()) {
            RaavuBanner(
                text = if (refusedReady) setup.allowBluetoothHow else choiceProblem,
                modifier = Modifier.testTag("setup_problem_banner")
            )
        }
        if (phase == "saved" && setup.bluetoothRefused) {
            SetupQuietButton(
                label = setup.openSettingsLabel,
                onClick = onOpenAppSettings,
                tag = "setup_saved_open_settings_button"
            )
        }

        when (phase) {
            "ready" -> {
                if (!refusedReady) {
                    DashCard {
                        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)) {
                            setup.steps.forEachIndexed { idx, stepText ->
                                SetupStepRow(number = idx + 1, text = stepText)
                            }
                        }
                    }
                    Text(
                        text = setup.beforeTheSearch,
                        style = RaavuType.footnote,
                        color = colors.inkSecondary
                    )
                }
            }
            "looking" -> {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.semantics(mergeDescendants = true) {}
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp, color = colors.inkPrimary)
                    Text(text = "Looking for rings…", style = RaavuType.body, color = colors.inkPrimary)
                }
                Text(text = setup.keepClose, style = RaavuType.body, color = colors.inkSecondary)
            }
            "nothingFound" -> {
                Text(
                    text = syncStatus?.nothingFoundText ?: "No ring found nearby.",
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
            }
            "found" -> {
                Text(text = setup.onlyYours, style = RaavuType.body, color = colors.inkPrimary)
                val candidates = syncStatus?.candidates.orEmpty()
                DashCard(modifier = Modifier.testTag("setup_candidates_card")) {
                    if (candidates.any { it.mustBeAlone }) {
                        Text(
                            text = syncStatus?.sameNamesNote ?: "",
                            style = RaavuType.body,
                            color = colors.inkSecondary
                        )
                    }
                    if (candidates.size > 1 && candidates.first().pairedToThisPhone) {
                        Text(
                            text = setup.pairedFirstNote,
                            style = RaavuType.body,
                            color = colors.inkSecondary
                        )
                    }
                    candidates.forEachIndexed { idx, candidate ->
                        if (idx > 0) RaavuHairline()
                        SetupCandidateRow(
                            candidate = candidate,
                            enabled = !isFinding && !candidate.mustBeAlone,
                            onClick = { onChooseCandidate(candidate.peripheralId, false) }
                        )
                    }
                }
                // SetupChanges card: what tapping the ring changes, with exact settings disclosure.
                DashCard(modifier = Modifier.testTag("setup_changes_card")) {
                    Text(text = setup.changesTitle, style = RaavuType.body, color = colors.inkPrimary)
                    setup.changes.forEachIndexed { idx, line ->
                        SetupStepRow(number = idx + 1, text = line)
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = 48.dp)
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .clickable(role = Role.Button) { showExactChanges = !showExactChanges }
                            .padding(vertical = RaavuSpace.s)
                            .testTag("setup_exact_changes_toggle"),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = setup.exactChangesLabel,
                            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.inkPrimary,
                            modifier = Modifier.weight(1f)
                        )
                        RaavuSymbol(
                            name = if (showExactChanges) "chevron.up" else "chevron.down",
                            tint = colors.inkSecondary,
                            size = 16.dp
                        )
                    }
                    if (showExactChanges) {
                        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                            for (line in setup.exactChangesLines) {
                                Text(text = line, style = RaavuType.footnote, color = colors.inkSecondary)
                            }
                        }
                    }
                }
            }
            "connecting" -> {
                // Brief Note 1: Omit iOS's "tap Pair" card on Android (bonding is refused in AndroidBleRadio).
                Row(
                    horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.semantics(mergeDescendants = true) {}
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp, color = colors.inkPrimary)
                    Text(
                        text = syncStatus?.connectingMessage ?: "Connecting to your ring…",
                        style = RaavuType.body,
                        color = colors.inkPrimary
                    )
                }
            }
            "saved" -> {
                // First sync status & details card.
                DashCard(modifier = Modifier.testTag("setup_saved_card")) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.semantics(mergeDescendants = true) {}
                    ) {
                        RaavuSymbol(name = "checkmark.circle.fill", tint = colors.statusGood, size = 20.dp)
                        Text(
                            text = setup.ringSavedLabel,
                            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.inkPrimary
                        )
                    }
                    if (setup.firstSyncRunning) {
                        val frac = syncStatus?.syncFraction?.toFloat()?.coerceIn(0f, 1f) ?: 0f
                        LinearProgressIndicator(
                            progress = { frac },
                            color = colors.inkPrimary,
                            trackColor = colors.track,
                            modifier = Modifier.fillMaxWidth()
                        )
                        Text(
                            text = syncStatus?.syncStageLabel ?: "Reading your ring…",
                            style = RaavuType.footnote,
                            color = colors.inkSecondary
                        )
                        Text(
                            text = setup.firstSyncRunningNote,
                            style = RaavuType.footnote,
                            color = colors.inkSecondary
                        )
                    }
                    if (setup.firstSyncOffersSync) {
                        Text(
                            text = setup.firstSyncUnfinishedLine,
                            style = RaavuType.body,
                            color = colors.inkPrimary
                        )
                    }
                    if (!setup.firstSyncRunning) {
                        if (!setup.firstSyncProblemText.isNullOrBlank()) {
                            RaavuBanner(text = setup.firstSyncProblemText)
                        }
                        if (setup.firstSyncNeedsSettingsButton) {
                            SetupQuietButton(
                                label = setup.openSettingsLabel,
                                onClick = onOpenAppSettings
                            )
                        }
                        if (!setup.firstSyncProblemText.isNullOrBlank() && !setup.firstSyncOffersSync) {
                            SetupSecondaryButton(
                                label = setup.syncAgainLabel,
                                onClick = onSync,
                                enabled = !isSyncing
                            )
                        }
                    }
                    if (setup.firstSyncResultLines.isNotEmpty()) {
                        if (setup.firstSyncOffersSync) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .defaultMinSize(minHeight = 48.dp)
                                    .clip(RoundedCornerShape(RaavuRadius.inner))
                                    .clickable(role = Role.Button) { showSyncDetails = !showSyncDetails }
                                    .padding(vertical = RaavuSpace.xs),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = setup.firstSyncDetailsLabel,
                                    style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.inkPrimary
                                )
                                RaavuSymbol(
                                    name = if (showSyncDetails) "chevron.up" else "chevron.down",
                                    tint = colors.inkSecondary,
                                    size = 16.dp
                                )
                            }
                            if (showSyncDetails) {
                                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                                    for (line in setup.firstSyncResultLines) {
                                        Text(text = line, style = RaavuType.body, color = colors.inkSecondary)
                                    }
                                }
                            }
                        } else {
                            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                                for (line in setup.firstSyncResultLines) {
                                    Text(text = line, style = RaavuType.body, color = colors.inkSecondary)
                                }
                            }
                        }
                    }
                }

                // Next steps card once no sync runs.
                if (!setup.firstSyncRunning && setup.nextLines.isNotEmpty()) {
                    DashCard {
                        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)) {
                            for (line in setup.nextLines) {
                                Column(
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
                                    modifier = Modifier.semantics(mergeDescendants = true) {}
                                ) {
                                    Text(text = line.title, style = RaavuType.cardTitle, color = colors.inkPrimary)
                                    Text(text = line.detail, style = RaavuType.body, color = colors.inkSecondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Confirm choosing another ring before erasing the saved list.
    if (askingChooseAnother) {
        AlertDialog(
            onDismissRequest = { askingChooseAnother = false },
            containerColor = colors.card,
            titleContentColor = colors.inkPrimary,
            textContentColor = colors.inkSecondary,
            title = { Text(text = setup.chooseAnotherTitle, style = RaavuType.cardTitle, color = colors.inkPrimary) },
            text = { Text(text = setup.chooseAnotherNote, style = RaavuType.body, color = colors.inkSecondary) },
            confirmButton = {
                TextButton(onClick = {
                    askingChooseAnother = false
                    onSearch()
                }) {
                    Text(
                        text = setup.chooseAnotherLabel,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.readinessInk
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { askingChooseAnother = false }) {
                    Text(text = "Cancel", style = RaavuType.body, color = colors.inkSecondary)
                }
            }
        )
    }

    // Confirm picking a different ring when one is already saved.
    val confirmId = syncStatus?.confirmingPeripheralId
    if (confirmId != null) {
        AlertDialog(
            onDismissRequest = onCancelChoosing,
            containerColor = colors.card,
            titleContentColor = colors.inkPrimary,
            textContentColor = colors.inkSecondary,
            title = { Text(text = syncStatus.confirmTitle ?: "Use this ring?", style = RaavuType.cardTitle, color = colors.inkPrimary) },
            text = { Text(text = syncStatus.confirmMessage ?: "", style = RaavuType.body, color = colors.inkSecondary) },
            confirmButton = {
                TextButton(onClick = { onChooseCandidate(confirmId, true) }) {
                    Text(
                        text = syncStatus.confirmActionLabel ?: "Use this ring",
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.readinessInk
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = onCancelChoosing) {
                    Text(text = "Cancel", style = RaavuType.body, color = colors.inkSecondary)
                }
            }
        )
    }

    if (confirmingReset) {
        ResetSettingsConfirmDialog(
            onConfirm = {
                confirmingReset = false
                onResetSettings()
            },
            onDismiss = { confirmingReset = false }
        )
    }
}

@Composable
private fun SetupCandidateRow(
    candidate: SyncCandidate,
    enabled: Boolean,
    onClick: () -> Unit
) {
    val colors = LocalRaavuColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .clip(RoundedCornerShape(RaavuRadius.inner))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(vertical = RaavuSpace.s)
            .semantics(mergeDescendants = true) {}
            .testTag("setup_candidate_${candidate.peripheralId}"),
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = candidate.displayName,
                style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                color = if (enabled) colors.inkPrimary else colors.inkSecondary
            )
            if (!candidate.subtitle.isNullOrBlank()) {
                Text(text = candidate.subtitle, style = RaavuType.footnote, color = colors.inkSecondary)
            }
            if (!candidate.looksTheSameNote.isNullOrBlank()) {
                Text(text = candidate.looksTheSameNote, style = RaavuType.footnote, color = colors.statusFairInk)
            }
            if (!candidate.modelNote.isNullOrBlank()) {
                Text(text = candidate.modelNote, style = RaavuType.footnote, color = colors.inkSecondary)
            }
        }
        if (!candidate.mustBeAlone) {
            RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
        }
    }
}

// MARK: - Example Morning (both Setup and Today's modal sheet, always works in Release)

/**
 * Fixed top bar pinned outside scrolling areas in both Setup Example and Today's Example modal
 * sheet so "These numbers are made up." can never scroll out of view at 200% text or in landscape
 * (Round 2 Point 5).
 */
@Composable
private fun ExampleMadeUpPinnedBar(
    label: String,
    horizontalPadding: Dp = RaavuSpace.xxl
) {
    val colors = LocalRaavuColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.page)
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = horizontalPadding, vertical = RaavuSpace.s)
                .semantics(mergeDescendants = true) {}
                .testTag("example_morning_made_up_label")
        ) {
            RaavuSymbol(name = "info.circle", tint = colors.inkPrimary, size = 18.dp)
            Text(
                text = label,
                style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                color = colors.inkPrimary
            )
        }
        RaavuHairline()
    }
}

@Composable
private fun SetupExampleScreen(
    setup: SetupStateInfo,
    example: ExampleMorningInfo,
    canSaveSettings: Boolean,
    settingsProblemMessage: String?,
    settingsSaveErrorOffersReset: Boolean,
    onResetSettings: () -> Unit,
    onBack: () -> Unit,
    onContinue: () -> Unit,
    onHaveRing: () -> Unit,
    modifier: Modifier = Modifier
) {
    val hasSettingsProblem = !settingsProblemMessage.isNullOrBlank()
    val offersReset = hasSettingsProblem || settingsSaveErrorOffersReset
    val blockSetupSteps = !canSaveSettings || settingsSaveErrorOffersReset
    var confirmingReset by rememberSaveable { mutableStateOf(false) }

    SetupPageScaffold(
        isFirst = false,
        backLabel = setup.backLabel,
        onBack = if (blockSetupSteps) null else onBack,
        testTag = "setup_example_screen",
        pinnedTopContent = {
            ExampleMadeUpPinnedBar(label = example.label, horizontalPadding = RaavuSpace.xxl)
        },
        modifier = modifier,
        buttons = {
            if (offersReset && blockSetupSteps) {
                SetupPrimaryButton(
                    label = "Start with fresh settings",
                    onClick = { confirmingReset = true },
                    tag = "reset_settings_button"
                )
            }
            SetupPrimaryButton(
                label = setup.goOnLabel,
                onClick = onContinue,
                enabled = !blockSetupSteps,
                tag = "setup_example_continue"
            )
            if (offersReset && !blockSetupSteps) {
                SetupSecondaryButton(
                    label = "Start with fresh settings",
                    onClick = { confirmingReset = true },
                    tag = "reset_settings_button"
                )
            }
            SetupQuietButton(
                label = setup.haveRingLabel,
                onClick = onHaveRing,
                enabled = !blockSetupSteps,
                tag = "setup_example_have_ring"
            )
        }
    ) {
        if (hasSettingsProblem) {
            RaavuBanner(
                text = settingsProblemMessage!!,
                modifier = Modifier.testTag("setup_settings_problem_banner")
            )
        }
        ExampleMorningContent(example = example)
    }

    if (confirmingReset) {
        ResetSettingsConfirmDialog(
            onConfirm = {
                confirmingReset = false
                onResetSettings()
            },
            onDismiss = { confirmingReset = false }
        )
    }
}

@Composable
fun ExampleMorningContent(
    example: ExampleMorningInfo,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val stackedScores = fontScale >= 1.4f

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)
    ) {
        Text(
            text = example.title,
            style = RaavuType.pageTitle,
            color = colors.inkPrimary,
            modifier = Modifier
                .semantics { heading() }
                .testTag("example_morning_title")
        )

        DashCard(modifier = Modifier.testTag("example_morning_scores_card")) {
            if (stackedScores) {
                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)) {
                    ExampleScoreItem("Readiness", example.readiness, example.readinessBand, colors.readiness, false, stacked = true)
                    ExampleScoreItem("Sleep", example.sleep, example.sleepBand, colors.sleep, false, stacked = true)
                    ExampleScoreItem("Activity", example.activity, example.activityBand, colors.activity, true, stacked = true)
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                ) {
                    ExampleScoreItem("Readiness", example.readiness, example.readinessBand, colors.readiness, false, stacked = false, modifier = Modifier.weight(1f))
                    ExampleScoreItem("Sleep", example.sleep, example.sleepBand, colors.sleep, false, stacked = false, modifier = Modifier.weight(1f))
                    ExampleScoreItem("Activity", example.activity, example.activityBand, colors.activity, true, stacked = false, modifier = Modifier.weight(1f))
                }
            }
            Text(text = example.comparedWithYou, style = RaavuType.body, color = colors.inkPrimary)
            Text(text = example.note, style = RaavuType.body, color = colors.inkSecondary)
        }

        DashCard(modifier = Modifier.testTag("example_morning_night_card")) {
            Text(
                text = example.nightTitle,
                style = RaavuType.cardTitle,
                color = colors.inkPrimary,
                modifier = Modifier.semantics { heading() }
            )
            for (row in example.night) {
                val spokenRow = "Example: ${row.name}, ${row.value}. ${row.usual}"
                if (fontScale >= 1.4f) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("example_night_row_${row.name}")
                            .clearAndSetSemantics { contentDescription = spokenRow },
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(text = row.name, style = RaavuType.body, color = colors.inkPrimary)
                        Text(text = row.value, style = RaavuType.rowNumber, color = colors.inkPrimary)
                        Text(text = row.usual, style = RaavuType.footnote, color = colors.inkSecondary)
                    }
                } else {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("example_night_row_${row.name}")
                            .clearAndSetSemantics { contentDescription = spokenRow },
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(text = row.name, style = RaavuType.body, color = colors.inkPrimary)
                            Text(text = row.usual, style = RaavuType.footnote, color = colors.inkSecondary)
                        }
                        Text(text = row.value, style = RaavuType.rowNumber, color = colors.inkPrimary)
                    }
                }
            }
            Text(text = example.usual, style = RaavuType.body, color = colors.inkSecondary)
        }
    }
}

@Composable
private fun ExampleScoreItem(
    name: String,
    score: Int,
    band: String,
    color: Color,
    inProgress: Boolean,
    stacked: Boolean,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val spoken = "Example: $name $score, $band"
    val ringColor = if (inProgress) color.copy(alpha = colors.inProgressAlpha) else color

    @Composable
    fun RingBox(sizeDp: Dp) {
        Box(modifier = Modifier.size(sizeDp), contentAlignment = Alignment.Center) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                val stroke = (this.size.minDimension * 0.11f).coerceAtLeast(4f)
                val inset = stroke / 2f
                val arcSize = Size(this.size.width - stroke, this.size.height - stroke)
                drawArc(
                    color = colors.track,
                    startAngle = 0f,
                    sweepAngle = 360f,
                    useCenter = false,
                    topLeft = Offset(inset, inset),
                    size = arcSize,
                    style = Stroke(width = stroke)
                )
                drawArc(
                    color = ringColor,
                    startAngle = -90f,
                    sweepAngle = (score / 100f).coerceIn(0f, 1f) * 360f,
                    useCenter = false,
                    topLeft = Offset(inset, inset),
                    size = arcSize,
                    style = Stroke(width = stroke, cap = StrokeCap.Round)
                )
            }
            Text(
                text = score.toString(),
                style = RaavuType.statNumber,
                color = if (inProgress) colors.inkSecondary else colors.inkPrimary
            )
        }
    }

    if (stacked) {
        Row(
            modifier = modifier
                .fillMaxWidth()
                .testTag("example_score_$name")
                .clearAndSetSemantics { contentDescription = spoken },
            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
            verticalAlignment = Alignment.CenterVertically
        ) {
            RingBox(64.dp)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(text = name, style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold), color = colors.inkPrimary)
                Text(text = band, style = RaavuType.footnote, color = colors.inkSecondary)
            }
        }
    } else {
        Column(
            modifier = modifier
                .testTag("example_score_$name")
                .clearAndSetSemantics { contentDescription = spoken },
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
        ) {
            RingBox(76.dp)
            Text(
                text = name,
                style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                color = colors.inkPrimary,
                textAlign = TextAlign.Center
            )
            Text(
                text = band,
                style = RaavuType.footnote,
                color = colors.inkSecondary,
                textAlign = TextAlign.Center
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ExampleMorningModalSheet(
    example: ExampleMorningInfo,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.page
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .testTag("example_morning_sheet")
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.xs),
                horizontalArrangement = Arrangement.End
            ) {
                TextButton(
                    onClick = onDismiss,
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("example_morning_done_button")
                ) {
                    Text(
                        text = "Done",
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                }
            }
            ExampleMadeUpPinnedBar(label = example.label, horizontalPadding = RaavuSpace.l)
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.m)
            ) {
                ExampleMorningContent(example = example)
                Spacer(modifier = Modifier.height(RaavuSpace.xxl))
            }
        }
    }
}

// MARK: - Feature Tour & Feature Rows

@Composable
private fun SetupTourScreen(
    setup: SetupStateInfo,
    tour: FeatureTourInfo,
    hasRing: Boolean,
    canSaveSettings: Boolean,
    settingsProblemMessage: String?,
    settingsSaveErrorOffersReset: Boolean,
    onResetSettings: () -> Unit,
    onTurnPage: (Int) -> Unit,
    onStartWithRing: () -> Unit,
    onFinish: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val pageIdx = tour.currentPage.coerceIn(0, (tour.pages.size - 1).coerceAtLeast(0))
    val page = tour.pages.getOrNull(pageIdx) ?: return
    val isLast = pageIdx == tour.pages.lastIndex
    val hasSettingsProblem = !settingsProblemMessage.isNullOrBlank()
    val offersReset = hasSettingsProblem || settingsSaveErrorOffersReset
    val blockSetupSteps = !canSaveSettings || settingsSaveErrorOffersReset
    var confirmingReset by rememberSaveable { mutableStateOf(false) }

    SetupPageScaffold(
        isFirst = false,
        backLabel = setup.backLabel,
        onBack = if (pageIdx > 0 && !blockSetupSteps) { { onTurnPage(pageIdx - 1) } } else null,
        testTag = "setup_tour_screen",
        scrollResetKey = pageIdx,
        modifier = modifier,
        buttons = {
            if (offersReset && blockSetupSteps) {
                SetupPrimaryButton(
                    label = "Start with fresh settings",
                    onClick = { confirmingReset = true },
                    tag = "reset_settings_button"
                )
            }
            if (!isLast) {
                SetupPrimaryButton(
                    label = tour.nextLabel,
                    onClick = { onTurnPage(pageIdx + 1) },
                    enabled = !blockSetupSteps,
                    tag = "setup_tour_next_button"
                )
                if (offersReset && !blockSetupSteps) {
                    SetupSecondaryButton(
                        label = "Start with fresh settings",
                        onClick = { confirmingReset = true },
                        tag = "reset_settings_button"
                    )
                }
                SetupQuietButton(
                    label = tour.skipLabel,
                    onClick = onFinish,
                    enabled = !blockSetupSteps,
                    tag = "setup_tour_skip_button"
                )
            } else if (hasRing) {
                SetupPrimaryButton(
                    label = setup.doneLabel,
                    onClick = onFinish,
                    enabled = !blockSetupSteps,
                    tag = "setup_tour_done_button"
                )
                if (offersReset && !blockSetupSteps) {
                    SetupSecondaryButton(
                        label = "Start with fresh settings",
                        onClick = { confirmingReset = true },
                        tag = "reset_settings_button"
                    )
                }
            } else {
                SetupPrimaryButton(
                    label = setup.haveRingLabel,
                    onClick = onStartWithRing,
                    enabled = !blockSetupSteps,
                    tag = "setup_tour_have_ring_button"
                )
                if (offersReset && !blockSetupSteps) {
                    SetupSecondaryButton(
                        label = "Start with fresh settings",
                        onClick = { confirmingReset = true },
                        tag = "reset_settings_button"
                    )
                }
                SetupQuietButton(
                    label = setup.openWithoutRingLabel,
                    onClick = onFinish,
                    enabled = !blockSetupSteps,
                    tag = "setup_tour_open_without_ring_button"
                )
            }
        }
    ) {
        if (hasSettingsProblem) {
            RaavuBanner(
                text = settingsProblemMessage!!,
                modifier = Modifier.testTag("setup_settings_problem_banner")
            )
        }
        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
            Text(
                text = "${tour.title} · ${tour.positionLabel}",
                style = RaavuType.footnote,
                color = colors.inkSecondary,
                modifier = Modifier.testTag("setup_tour_position")
            )
            Text(
                text = page.title,
                style = RaavuType.pageTitle,
                color = colors.inkPrimary,
                modifier = Modifier
                    .semantics { heading() }
                    .testTag("setup_tour_page_title")
            )
        }
        DashCard {
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)) {
                for (feature in page.features) {
                    FeatureItemRow(feature = feature, showsPlace = false)
                }
            }
        }
        if (isLast) {
            Text(text = tour.staysIn, style = RaavuType.footnote, color = colors.inkSecondary)
        }
    }

    if (confirmingReset) {
        ResetSettingsConfirmDialog(
            onConfirm = {
                confirmingReset = false
                onResetSettings()
            },
            onDismiss = { confirmingReset = false }
        )
    }
}

@Composable
fun FeatureItemRow(
    feature: FeatureItem,
    showsPlace: Boolean,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val stacked = fontScale >= 1.4f

    if (stacked) {
        Column(
            modifier = modifier
                .fillMaxWidth()
                .semantics(mergeDescendants = true) {},
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
        ) {
            RaavuSymbol(name = feature.symbol, tint = colors.inkSecondary, size = 20.dp)
            Text(
                text = feature.title,
                style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                color = colors.inkPrimary
            )
            Text(text = feature.line, style = RaavuType.body, color = colors.inkSecondary)
            if (showsPlace) {
                Text(text = feature.place, style = RaavuType.footnote, color = colors.inkSecondary)
            }
        }
    } else {
        Row(
            modifier = modifier
                .fillMaxWidth()
                .semantics(mergeDescendants = true) {},
            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
            verticalAlignment = Alignment.Top
        ) {
            Box(
                modifier = Modifier.padding(top = 2.dp),
                contentAlignment = Alignment.Center
            ) {
                RaavuSymbol(name = feature.symbol, tint = colors.inkSecondary, size = 20.dp)
            }
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Text(
                    text = feature.title,
                    style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.inkPrimary
                )
                Text(text = feature.line, style = RaavuType.body, color = colors.inkSecondary)
                if (showsPlace) {
                    Text(
                        text = feature.place,
                        style = RaavuType.footnote,
                        color = colors.inkSecondary,
                        modifier = Modifier.padding(top = 2.dp)
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FeatureNewsModalSheet(
    tour: FeatureTourInfo,
    features: List<FeatureItem>,
    isVisibleAndUncovered: Boolean,
    onMarkedShown: () -> Unit,
    onOpenFullFeatureList: () -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var noted by rememberSaveable { mutableStateOf(false) }

    LaunchedEffect(isVisibleAndUncovered) {
        if (isVisibleAndUncovered && !noted) {
            noted = true
            onMarkedShown()
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.page
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .testTag("feature_news_sheet")
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.xs),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = tour.newsTitle,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier.semantics { heading() }
                )
                TextButton(
                    onClick = onDismiss,
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("feature_news_done_button")
                ) {
                    Text(
                        text = "Done",
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                }
            }
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.m),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
            ) {
                DashCard {
                    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)) {
                        for (item in features) {
                            FeatureItemRow(feature = item, showsPlace = true)
                        }
                    }
                }
                DashCard {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = 48.dp)
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .clickable(role = Role.Button, onClick = onOpenFullFeatureList)
                            .padding(vertical = RaavuSpace.xs),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = tour.seeAllLabel,
                            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.inkPrimary,
                            modifier = Modifier.weight(1f)
                        )
                        RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
                    }
                }
                Text(text = tour.staysIn, style = RaavuType.footnote, color = colors.inkSecondary)
                Spacer(modifier = Modifier.height(RaavuSpace.l))
            }
        }
    }
}
