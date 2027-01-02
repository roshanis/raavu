package local.example.raavu.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import local.example.raavu.MainActivity
import local.example.raavu.R
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.LoggingIntervalOption
import local.example.raavu.engine.RingBatteryInfo
import local.example.raavu.engine.SyncModeSupport
import local.example.raavu.engine.SyncStatus

/**
 * The redesigned Ring tab matching `RingScreen.swift` and `RingSettingsSection.swift`:
 * top status & trimmed battery card with Sync now, followed by choosing/forgetting the ring,
 * overnight sensor logging settings, and last sync details. Ring nearby is intentionally left out.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RingTabScreen(
    status: SyncStatus?,
    initError: EngineError?,
    ringBattery: RingBatteryInfo? = null,
    isRefreshing: Boolean = false,
    onRefresh: () -> Unit = {},
    onSetTestMode: (Boolean) -> Unit,
    onSearch: () -> Unit,
    onSync: () -> Unit,
    onCancel: () -> Unit,
    onForget: () -> Unit,
    onChooseCandidate: (String, Boolean) -> Unit,
    onCancelChoosing: () -> Unit,
    onSetLoggingPreferences: (Int?, Boolean?, Boolean?) -> Unit = { _, _, _ -> },
    onTurnOnLogging: () -> Unit = {},
    onOpenSettings: () -> Unit = {},
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val reduceMotion = LocalReduceMotion.current
    val scrollState = rememberScrollState()
    val headerScrolledOut by remember { derivedStateOf { scrollState.value > 110 } }
    val busy = status != null && (status.isFinding || status.isSyncing)

    var showLoggingPrefs by rememberSaveable { mutableStateOf(false) }
    var showSyncDetails by rememberSaveable { mutableStateOf(false) }
    var confirmLogging by rememberSaveable { mutableStateOf(false) }
    var confirmForget by rememberSaveable { mutableStateOf(false) }

    val outlinedColors = ButtonDefaults.outlinedButtonColors(
        contentColor = colors.inkPrimary,
        disabledContentColor = colors.inkPrimary.copy(alpha = 0.38f)
    )
    fun outlinedBorder(enabled: Boolean): BorderStroke = BorderStroke(
        width = 1.dp,
        color = if (enabled) colors.inkSecondary.copy(alpha = 0.45f) else colors.hairline.copy(alpha = 0.65f)
    )

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.page)
            .testTag("ring_tab_screen")
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            if (headerScrolledOut) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(colors.page.copy(alpha = 0.94f))
                        .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = stringResource(R.string.ring_section_title),
                        style = RaavuType.moduleTitle,
                        color = colors.inkPrimary
                    )
                    Row(
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .clickable(role = Role.Button, onClick = onOpenSettings)
                            .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.xs)
                            .semantics(mergeDescendants = true) {}
                            .testTag("ring_sticky_settings_button"),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        RaavuSymbol(name = "gearshape", tint = colors.inkPrimary, size = 18.dp)
                        Text(text = "Settings", style = RaavuType.body, color = colors.inkPrimary)
                    }
                }
                RaavuHairline()
            }

            PullToRefreshBox(
                isRefreshing = isRefreshing,
                onRefresh = onRefresh,
                modifier = Modifier.fillMaxSize()
            ) {
                Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = Alignment.TopCenter
                ) {
                    Column(
                        modifier = Modifier
                            .widthIn(max = RaavuSpace.maxPageWidth)
                            .fillMaxWidth()
                            .verticalScroll(scrollState)
                            .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.m)
                            .testTag("ring_list"),
                        verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 4.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = stringResource(R.string.ring_section_title),
                                style = RaavuType.pageTitle,
                                color = colors.inkPrimary,
                                modifier = Modifier
                                    .weight(1f)
                                    .semantics { heading() }
                                    .testTag("ring_header_title")
                            )
                            Row(
                                modifier = Modifier
                                    .defaultMinSize(minHeight = 48.dp)
                                    .clip(RoundedCornerShape(RaavuRadius.inner))
                                    .clickable(role = Role.Button, onClick = onOpenSettings)
                                    .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.xs)
                                    .semantics(mergeDescendants = true) {}
                                    .testTag("ring_settings_button"),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                RaavuSymbol(name = "gearshape", tint = colors.inkPrimary, size = 20.dp)
                                Text(
                                    text = "Settings",
                                    style = RaavuType.body.copy(fontWeight = FontWeight.Medium),
                                    color = colors.inkPrimary
                                )
                            }
                        }

                        if (SyncModeSupport.IS_TEST_MODE_AVAILABLE) {
                            DashCard {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .defaultMinSize(minHeight = 48.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                                ) {
                                    Checkbox(
                                        checked = status?.pretendRingEnabled == true,
                                        onCheckedChange = onSetTestMode,
                                        modifier = Modifier.testTag("test_mode_switch")
                                    )
                                    Text(
                                        text = SyncModeSupport.TEST_MODE_LABEL,
                                        style = RaavuType.body,
                                        color = colors.inkPrimary,
                                        modifier = Modifier.weight(1f)
                                    )
                                }
                            }
                        }

                        // Card 1: Status & trimmed Battery header with Sync now (mirrors RingStatusHeader).
                        DashCard(modifier = Modifier.testTag("ring_status_card")) {
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                val ringHeaderTitle = if (status?.hasRing == true) {
                                    status.ringName?.takeIf { it.isNotBlank() }
                                        ?: stringResource(R.string.ring_section_title)
                                } else {
                                    stringResource(R.string.ring_none_chosen)
                                }
                                Text(
                                    text = ringHeaderTitle,
                                    style = RaavuType.cardTitle,
                                    color = colors.inkPrimary,
                                    modifier = Modifier
                                        .semantics { heading() }
                                        .testTag("ring_status_label")
                                )
                                val hasLastSync = status?.lastSync != null
                                val syncedLine = if (!hasLastSync) {
                                    "Not synced from this phone yet"
                                } else {
                                    ringBattery?.lastSyncedText?.takeIf { it.isNotBlank() }
                                        ?: status?.lastSyncedText?.takeIf { it.isNotBlank() }
                                        ?: "Not synced from this phone yet"
                                }
                                Text(
                                    text = syncedLine,
                                    style = RaavuType.footnote,
                                    color = colors.inkSecondary,
                                    modifier = Modifier.testTag(
                                        if (hasLastSync) "ring_last_sync_label" else "ring_not_synced_label"
                                    )
                                )
                            }

                            if (ringBattery != null && ringBattery.hasReadings) {
                                RingBatteryStatRow(battery = ringBattery)
                                if (!ringBattery.projectionLine.isNullOrBlank()) {
                                    Text(
                                        text = ringBattery.projectionLine,
                                        style = RaavuType.footnote,
                                        color = colors.inkSecondary,
                                        modifier = Modifier.testTag("ring_battery_projection")
                                    )
                                }
                                if (ringBattery.warn) {
                                    Row(
                                        modifier = Modifier
                                            .clip(RoundedCornerShape(50))
                                            .background(colors.statusFair.copy(alpha = 0.10f))
                                            .padding(horizontal = 10.dp, vertical = 4.dp)
                                            .semantics(mergeDescendants = true) {}
                                            .testTag("ring_battery_warn_pill"),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                                    ) {
                                        RaavuSymbol(
                                            name = "exclamationmark.circle.fill",
                                            tint = colors.statusFairInk,
                                            size = 14.dp
                                        )
                                        Text(
                                            text = ringBattery.chargeSoonLabel,
                                            style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
                                            color = colors.statusFairInk
                                        )
                                    }
                                }
                            } else {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .semantics(mergeDescendants = true) {}
                                        .testTag("ring_battery_empty"),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                                ) {
                                    RaavuSymbol(
                                        name = "battery.0percent",
                                        tint = colors.inkSecondary,
                                        size = 20.dp
                                    )
                                    Text(
                                        text = ringBattery?.emptyMessage
                                            ?: "No battery readings yet. The ring's level is read at every sync.",
                                        style = RaavuType.footnote,
                                        color = colors.inkSecondary,
                                        modifier = Modifier.weight(1f)
                                    )
                                }
                            }

                            val canSync = initError == null && (status?.canSync == true)
                            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                                Button(
                                    onClick = onSync,
                                    enabled = canSync,
                                    shape = RoundedCornerShape(RaavuRadius.inner),
                                    colors = ButtonDefaults.buttonColors(
                                        containerColor = colors.prominent,
                                        contentColor = colors.onProminent,
                                        disabledContainerColor = colors.track,
                                        disabledContentColor = colors.inkSecondary
                                    ),
                                    contentPadding = PaddingValues(vertical = 13.dp, horizontal = 16.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .defaultMinSize(minHeight = 48.dp)
                                        .testTag("btn_sync")
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        RaavuSymbol(
                                            name = "arrow.triangle.2.circlepath",
                                            tint = if (canSync) colors.onProminent else colors.inkSecondary,
                                            size = 16.dp
                                        )
                                        Text(
                                            text = stringResource(R.string.btn_sync_now),
                                            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold)
                                        )
                                    }
                                }

                                if (status != null && (status.isSyncing || status.syncFraction != null)) {
                                    val fraction = status.syncFraction
                                    if (fraction != null) {
                                        LinearProgressIndicator(
                                            progress = { fraction.coerceIn(0.0, 1.0).toFloat() },
                                            modifier = Modifier.fillMaxWidth(),
                                            color = colors.inkPrimary,
                                            trackColor = colors.track
                                        )
                                    } else {
                                        LinearProgressIndicator(
                                            modifier = Modifier.fillMaxWidth(),
                                            color = colors.inkPrimary,
                                            trackColor = colors.track
                                        )
                                    }
                                    Text(
                                        text = status.syncStageLabel ?: "Reading your ring…",
                                        style = RaavuType.footnote,
                                        color = colors.inkSecondary,
                                        modifier = Modifier.testTag("ring_sync_stage_label")
                                    )
                                }
                            }
                        }

                        // Card 2: Ring settings, choosing, overnight logging, and sync details
                        // (mirrors RingSettingsSection.swift plus Android's Forget/Cancel controls).
                        DashCard(modifier = Modifier.testTag("ring_settings_card")) {
                            val hasRing = status?.hasRing == true
                            if (hasRing) {
                                RingValueRow(
                                    label = "Your ring",
                                    value = status?.ringName?.takeIf { it.isNotBlank() }
                                        ?: stringResource(R.string.ring_section_title),
                                    modifier = Modifier.testTag("ring_your_ring_row")
                                )
                                if (status?.pairedToThisPhone == true) {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .semantics(mergeDescendants = true) {}
                                            .testTag("ring_paired_row"),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                                    ) {
                                        RaavuSymbol(
                                            name = "checkmark.circle.fill",
                                            tint = colors.statusGood,
                                            size = 16.dp
                                        )
                                        Text(
                                            text = status.pairedToThisPhoneText,
                                            style = RaavuType.body,
                                            color = colors.inkPrimary
                                        )
                                    }
                                }
                            } else {
                                Text(
                                    text = "No ring chosen yet.",
                                    style = RaavuType.body,
                                    color = colors.inkSecondary,
                                    modifier = Modifier.testTag("ring_no_ring_row")
                                )
                            }

                            val searchEnabled = initError == null && status != null && !busy
                            val chooseLabel = if (status?.ringName == null) {
                                stringResource(R.string.btn_search_rings)
                            } else {
                                "Choose my ring again"
                            }
                            if (!hasRing) {
                                Button(
                                    onClick = onSearch,
                                    enabled = searchEnabled,
                                    shape = RoundedCornerShape(RaavuRadius.inner),
                                    colors = ButtonDefaults.buttonColors(
                                        containerColor = colors.prominent,
                                        contentColor = colors.onProminent,
                                        disabledContainerColor = colors.track,
                                        disabledContentColor = colors.inkSecondary
                                    ),
                                    contentPadding = PaddingValues(vertical = 12.dp, horizontal = 16.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .defaultMinSize(minHeight = 48.dp)
                                        .testTag("btn_search")
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        RaavuSymbol(
                                            name = "dot.radiowaves.left.and.right",
                                            tint = if (searchEnabled) colors.onProminent else colors.inkSecondary,
                                            size = 16.dp
                                        )
                                        Text(
                                            text = chooseLabel,
                                            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold)
                                        )
                                    }
                                }
                            } else {
                                OutlinedButton(
                                    onClick = onSearch,
                                    enabled = searchEnabled,
                                    shape = RoundedCornerShape(RaavuRadius.inner),
                                    colors = outlinedColors,
                                    border = outlinedBorder(searchEnabled),
                                    contentPadding = PaddingValues(vertical = 12.dp, horizontal = 16.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .defaultMinSize(minHeight = 48.dp)
                                        .testTag("btn_search")
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        RaavuSymbol(
                                            name = "dot.radiowaves.left.and.right",
                                            tint = if (searchEnabled) colors.inkPrimary else colors.inkPrimary.copy(alpha = 0.38f),
                                            size = 16.dp
                                        )
                                        Text(
                                            text = chooseLabel,
                                            style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold)
                                        )
                                    }
                                }
                            }

                            if (status?.isFinding == true) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .semantics(mergeDescendants = true) {}
                                        .testTag("ring_finding_row"),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                                ) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(16.dp),
                                        strokeWidth = 2.dp,
                                        color = colors.inkSecondary
                                    )
                                    Text(
                                        text = status.connectingMessage ?: "Looking for rings…",
                                        style = RaavuType.body,
                                        color = colors.inkSecondary
                                    )
                                }
                            }

                            if (status != null && status.candidates.isNotEmpty()) {
                                if (status.connectingToName == null) {
                                    if (status.tapYourRingText.isNotBlank()) {
                                        Text(
                                            text = status.tapYourRingText,
                                            style = RaavuType.footnote,
                                            color = colors.inkSecondary,
                                            modifier = Modifier.testTag("ring_tap_your_ring_note")
                                        )
                                    }
                                    if (!status.sameNamesNote.isNullOrBlank()) {
                                        Text(
                                            text = status.sameNamesNote,
                                            style = RaavuType.footnote,
                                            color = colors.inkPrimary,
                                            modifier = Modifier.testTag("ring_same_names_note")
                                        )
                                    }
                                }

                                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                                    for (candidate in status.candidates) {
                                        val candidateEnabled = !busy && !candidate.mustBeAlone
                                        OutlinedButton(
                                            onClick = { onChooseCandidate(candidate.peripheralId, false) },
                                            enabled = candidateEnabled,
                                            shape = RoundedCornerShape(RaavuRadius.inner),
                                            colors = outlinedColors,
                                            border = outlinedBorder(candidateEnabled),
                                            contentPadding = PaddingValues(
                                                horizontal = RaavuSpace.m,
                                                vertical = RaavuSpace.m
                                            ),
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .defaultMinSize(minHeight = 52.dp)
                                                .testTag("ring_candidate_${candidate.peripheralId}")
                                        ) {
                                            Row(
                                                modifier = Modifier.fillMaxWidth(),
                                                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                                                verticalAlignment = Alignment.Top
                                            ) {
                                                val itemTint = if (candidate.mustBeAlone || !candidateEnabled) {
                                                    colors.inkSecondary
                                                } else {
                                                    colors.inkPrimary
                                                }
                                                RaavuSymbol(
                                                    name = "ring",
                                                    tint = itemTint,
                                                    size = 18.dp,
                                                    modifier = Modifier.padding(top = 2.dp)
                                                )
                                                Column(
                                                    modifier = Modifier.weight(1f),
                                                    verticalArrangement = Arrangement.spacedBy(2.dp)
                                                ) {
                                                    Text(
                                                        text = candidate.displayName,
                                                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                                                        color = itemTint
                                                    )
                                                    if (!candidate.subtitle.isNullOrBlank()) {
                                                        Text(
                                                            text = candidate.subtitle,
                                                            style = RaavuType.footnote,
                                                            color = colors.inkSecondary
                                                        )
                                                    }
                                                    if (!candidate.looksTheSameNote.isNullOrBlank()) {
                                                        Text(
                                                            text = candidate.looksTheSameNote,
                                                            style = RaavuType.footnote,
                                                            color = colors.inkSecondary
                                                        )
                                                    }
                                                    if (!candidate.modelNote.isNullOrBlank()) {
                                                        Text(
                                                            text = candidate.modelNote,
                                                            style = RaavuType.footnote,
                                                            color = colors.inkSecondary
                                                        )
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Problem / choice / startup messages (plain user sentences only).
                            val messages = buildList {
                                if (initError != null) {
                                    add(RingStatusNotice(MainActivity.formatSyncInitError(initError), isWarning = true))
                                } else if (status != null) {
                                    status.choiceMessage?.takeIf { it.isNotBlank() }?.let {
                                        add(RingStatusNotice(it, isWarning = true))
                                    }
                                    if (status.searched && status.candidates.isEmpty()) {
                                        status.nothingFoundText?.takeIf { it.isNotBlank() }?.let {
                                            add(RingStatusNotice(it, isWarning = false))
                                        }
                                    }
                                    if (status.showsSyncProblem) {
                                        status.syncProblemText?.takeIf { it.isNotBlank() }?.let {
                                            add(RingStatusNotice(it, isWarning = true))
                                        }
                                    }
                                    status.message?.takeIf { it.isNotBlank() }?.let {
                                        add(RingStatusNotice(it, isWarning = true))
                                    }
                                }
                            }.distinctBy { it.text }

                            if (messages.isNotEmpty()) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .testTag("ring_sync_message"),
                                    verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                                ) {
                                    for (notice in messages) {
                                        if (notice.isWarning) {
                                            Row(
                                                modifier = Modifier
                                                    .fillMaxWidth()
                                                    .semantics(mergeDescendants = true) {},
                                                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                                                verticalAlignment = Alignment.Top
                                            ) {
                                                RaavuSymbol(
                                                    name = "exclamationmark.circle.fill",
                                                    tint = colors.statusFair,
                                                    size = 16.dp,
                                                    modifier = Modifier.padding(top = 2.dp)
                                                )
                                                Text(
                                                    text = notice.text,
                                                    style = RaavuType.body,
                                                    color = colors.statusFairInk,
                                                    modifier = Modifier.weight(1f)
                                                )
                                            }
                                        } else {
                                            Text(
                                                text = notice.text,
                                                style = RaavuType.footnote,
                                                color = colors.inkSecondary
                                            )
                                        }
                                    }
                                }
                            }

                            // Overnight logging & Sensor logging settings (when a ring is chosen).
                            if (status != null && status.hasRing) {
                                RaavuHairline()

                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .semantics(mergeDescendants = true) {},
                                    verticalArrangement = Arrangement.spacedBy(2.dp)
                                ) {
                                    Text(
                                        text = "Overnight logging",
                                        style = RaavuType.body,
                                        color = colors.inkPrimary
                                    )
                                    Text(
                                        text = status.loggingSummary ?: status.loggingNotReadText,
                                        style = RaavuType.footnote,
                                        color = if (status.loggingIsOn == false) colors.statusFairInk else colors.inkSecondary,
                                        modifier = Modifier.testTag("ring_logging_label")
                                    )
                                }

                                if (status.loggingIsOn != true) {
                                    val canApplyLogging = initError == null &&
                                        !busy &&
                                        status.syncProblemCode != "dataFromNewerVersion"
                                    OutlinedButton(
                                        onClick = { confirmLogging = true },
                                        enabled = canApplyLogging,
                                        shape = RoundedCornerShape(RaavuRadius.inner),
                                        colors = outlinedColors,
                                        border = outlinedBorder(canApplyLogging),
                                        contentPadding = PaddingValues(vertical = 12.dp, horizontal = 16.dp),
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .defaultMinSize(minHeight = 48.dp)
                                            .testTag("btn_turn_on_logging")
                                    ) {
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                                        ) {
                                            RaavuSymbol(
                                                name = "waveform.path.ecg",
                                                tint = if (canApplyLogging) colors.inkPrimary else colors.inkPrimary.copy(alpha = 0.38f),
                                                size = 16.dp
                                            )
                                            Text(
                                                text = status.loggingButtonLabel,
                                                style = RaavuType.body.copy(fontWeight = FontWeight.Medium)
                                            )
                                        }
                                    }
                                }

                                RingDisclosureHeader(
                                    title = "Sensor logging settings",
                                    expanded = showLoggingPrefs,
                                    onToggle = { showLoggingPrefs = !showLoggingPrefs },
                                    tag = "ring_logging_settings_toggle"
                                )
                                AnimatedVisibility(
                                    visible = showLoggingPrefs,
                                    enter = if (reduceMotion) EnterTransition.None else fadeIn() + expandVertically(),
                                    exit = if (reduceMotion) ExitTransition.None else fadeOut() + shrinkVertically()
                                ) {
                                    Column(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .padding(top = RaavuSpace.xs)
                                            .testTag("ring_logging_settings_body"),
                                        verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
                                    ) {
                                        Text(
                                            text = "Heart rate interval",
                                            style = RaavuType.footnote,
                                            color = colors.inkSecondary
                                        )
                                        val choices = status.loggingIntervalChoices.ifEmpty {
                                            listOf(
                                                LoggingIntervalOption(5, "5 min", ""),
                                                LoggingIntervalOption(10, "10 min", ""),
                                                LoggingIntervalOption(15, "15 min", ""),
                                                LoggingIntervalOption(30, "30 min (Standard)", "")
                                            )
                                        }
                                        LoggingIntervalSelector(
                                            choices = choices,
                                            selectedMinutes = status.loggingPrefs.hrIntervalMinutes,
                                            onSelect = { minutes ->
                                                onSetLoggingPreferences(minutes, null, null)
                                            }
                                        )
                                        if (status.loggingIntervalDescription.isNotBlank()) {
                                            Text(
                                                text = status.loggingIntervalDescription,
                                                style = RaavuType.footnote,
                                                color = colors.inkSecondary,
                                                modifier = Modifier.testTag("logging_interval_description")
                                            )
                                        }

                                        LoggingSwitchRow(
                                            label = "Blood oxygen (SpO2)",
                                            checked = status.loggingPrefs.spo2Enabled,
                                            onCheckedChange = { on ->
                                                onSetLoggingPreferences(null, on, null)
                                            },
                                            switchTag = "switch_logging_spo2"
                                        )
                                        LoggingSwitchRow(
                                            label = "Daytime stress",
                                            checked = status.loggingPrefs.stressEnabled,
                                            onCheckedChange = { on ->
                                                onSetLoggingPreferences(null, null, on)
                                            },
                                            switchTag = "switch_logging_stress"
                                        )
                                        if (status.loggingSettingsNote.isNotBlank()) {
                                            Text(
                                                text = status.loggingSettingsNote,
                                                style = RaavuType.footnote,
                                                color = colors.inkSecondary
                                            )
                                        }
                                    }
                                }
                            }

                            // Last sync details disclosure (mirrors RingSettingsSection.swift).
                            RaavuHairline()
                            RingDisclosureHeader(
                                title = "Last sync details",
                                expanded = showSyncDetails,
                                onToggle = { showSyncDetails = !showSyncDetails },
                                tag = "ring_sync_details_toggle"
                            )
                            AnimatedVisibility(
                                visible = showSyncDetails,
                                enter = if (reduceMotion) EnterTransition.None else fadeIn() + expandVertically(),
                                exit = if (reduceMotion) ExitTransition.None else fadeOut() + shrinkVertically()
                            ) {
                                RingValueRow(
                                    label = "Readings received",
                                    value = status?.readingsReceivedText ?: "–",
                                    modifier = Modifier
                                        .padding(top = RaavuSpace.xs)
                                        .testTag("ring_readings_received_row")
                                )
                            }

                            // Cancel active sync/search & Forget ring (Issue #180 Part 3b).
                            RaavuHairline()
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                            ) {
                                val cancelEnabled = initError == null &&
                                    (busy || status?.confirmingPeripheralId != null)
                                OutlinedButton(
                                    onClick = onCancel,
                                    enabled = cancelEnabled,
                                    shape = RoundedCornerShape(RaavuRadius.inner),
                                    colors = outlinedColors,
                                    border = outlinedBorder(cancelEnabled),
                                    modifier = Modifier
                                        .weight(1f)
                                        .defaultMinSize(minHeight = 48.dp)
                                        .testTag("btn_cancel")
                                ) {
                                    Text(text = stringResource(R.string.btn_cancel))
                                }
                                val forgetEnabled = initError == null && !busy && hasRing
                                OutlinedButton(
                                    onClick = { confirmForget = true },
                                    enabled = forgetEnabled,
                                    shape = RoundedCornerShape(RaavuRadius.inner),
                                    colors = outlinedColors,
                                    border = outlinedBorder(forgetEnabled),
                                    modifier = Modifier
                                        .weight(1f)
                                        .defaultMinSize(minHeight = 48.dp)
                                        .testTag("btn_forget")
                                ) {
                                    Text(text = stringResource(R.string.btn_forget_ring))
                                }
                            }
                        }

                        if (!status?.footerText.isNullOrBlank()) {
                            Text(
                                text = status!!.footerText,
                                style = RaavuType.footnote,
                                color = colors.inkSecondary,
                                modifier = Modifier
                                    .padding(horizontal = 4.dp)
                                    .testTag("ring_footer")
                            )
                        }

                        Spacer(modifier = Modifier.height(RaavuSpace.l))
                    }
                }
            }
        }
    }

    // Single-instance "Use this ring?" confirmation dialog driven directly from Swift SyncStatus,
    // so it survives rotation and onStop -> onStart without ever stacking duplicates.
    val confirmId = status?.confirmingPeripheralId
    if (confirmId != null) {
        AlertDialog(
            onDismissRequest = onCancelChoosing,
            containerColor = colors.card,
            modifier = Modifier.testTag("ring_confirm_dialog"),
            title = {
                Text(
                    text = status.confirmTitle ?: stringResource(R.string.ring_section_title),
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Text(
                    text = status.confirmMessage ?: "",
                    style = RaavuType.body,
                    color = colors.inkPrimary
                )
            },
            confirmButton = {
                TextButton(
                    onClick = { onChooseCandidate(confirmId, true) },
                    modifier = Modifier
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .testTag("ring_confirm_positive")
                ) {
                    Text(
                        text = status.confirmActionLabel ?: stringResource(android.R.string.ok),
                        color = colors.readinessInk
                    )
                }
            },
            dismissButton = {
                TextButton(
                    onClick = onCancelChoosing,
                    modifier = Modifier
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .testTag("ring_confirm_negative")
                ) {
                    Text(text = stringResource(R.string.btn_cancel), color = colors.inkSecondary)
                }
            }
        )
    }

    // Confirmation dialog before writing logging preferences to the ring.
    if (confirmLogging && status != null && status.hasRing && status.loggingIsOn != true) {
        AlertDialog(
            onDismissRequest = { confirmLogging = false },
            containerColor = colors.card,
            modifier = Modifier.testTag("ring_logging_confirm_dialog"),
            title = {
                Text(
                    text = status.loggingConfirmTitle.ifBlank { "Update ring logging settings?" },
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Text(
                    text = status.loggingConfirmMessage,
                    style = RaavuType.body,
                    color = colors.inkPrimary
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmLogging = false
                        onTurnOnLogging()
                    },
                    modifier = Modifier
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .testTag("ring_logging_confirm_apply")
                ) {
                    Text(text = "Apply", color = colors.readinessInk)
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { confirmLogging = false },
                    modifier = Modifier
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .testTag("ring_logging_confirm_cancel")
                ) {
                    Text(text = stringResource(R.string.btn_cancel), color = colors.inkSecondary)
                }
            }
        )
    }

    // Small S3: Ask confirmation once before forgetting the chosen ring.
    if (confirmForget && status != null && status.hasRing && !busy) {
        AlertDialog(
            onDismissRequest = { confirmForget = false },
            containerColor = colors.card,
            modifier = Modifier.testTag("ring_forget_confirm_dialog"),
            title = {
                Text(
                    text = "Forget this ring?",
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Text(
                    text = "Raavu will stop syncing with this ring. Your saved readings stay on this phone, and you can choose a ring again anytime.",
                    style = RaavuType.body,
                    color = colors.inkPrimary
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmForget = false
                        onForget()
                    },
                    modifier = Modifier
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .testTag("ring_forget_confirm_positive")
                ) {
                    Text(
                        text = stringResource(R.string.btn_forget_ring),
                        color = colors.readinessInk
                    )
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { confirmForget = false },
                    modifier = Modifier
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .testTag("ring_forget_confirm_cancel")
                ) {
                    Text(text = stringResource(R.string.btn_cancel), color = colors.inkSecondary)
                }
            }
        )
    }
}

private data class RingStatusNotice(val text: String, val isWarning: Boolean)

@Composable
private fun RingBatteryStatRow(battery: RingBatteryInfo) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    if (fontScale >= 1.55f) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .testTag("ring_battery_stats"),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)
        ) {
            RingBatteryStackedMetric(
                label = battery.levelLabel,
                value = battery.levelValue,
                unit = battery.levelUnit,
                symbol = battery.batterySymbol,
                tag = "ring_battery_level"
            )
            RaavuHairline()
            RingBatteryStackedMetric(
                label = battery.drainLabel,
                value = battery.drainValue,
                unit = battery.drainUnit,
                symbol = null,
                tag = "ring_battery_drain"
            )
            RaavuHairline()
            RingBatteryStackedMetric(
                label = battery.timeLeftLabel,
                value = battery.timeLeftValue,
                unit = battery.timeLeftUnit,
                symbol = null,
                tag = "ring_battery_time_left"
            )
        }
    } else {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(IntrinsicSize.Min)
                .testTag("ring_battery_stats"),
            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
            verticalAlignment = Alignment.Top
        ) {
            RingBatteryColumn(
                label = battery.levelLabel,
                value = battery.levelValue,
                unit = battery.levelUnit,
                symbol = battery.batterySymbol,
                modifier = Modifier
                    .weight(1f)
                    .testTag("ring_battery_level")
            )
            Box(
                modifier = Modifier
                    .fillMaxHeight()
                    .width(0.75.dp)
                    .background(colors.hairline)
            )
            RingBatteryColumn(
                label = battery.drainLabel,
                value = battery.drainValue,
                unit = battery.drainUnit,
                symbol = null,
                modifier = Modifier
                    .weight(1f)
                    .testTag("ring_battery_drain")
            )
            Box(
                modifier = Modifier
                    .fillMaxHeight()
                    .width(0.75.dp)
                    .background(colors.hairline)
            )
            RingBatteryColumn(
                label = battery.timeLeftLabel,
                value = battery.timeLeftValue,
                unit = battery.timeLeftUnit,
                symbol = null,
                modifier = Modifier
                    .weight(1f)
                    .testTag("ring_battery_time_left")
            )
        }
    }
}

@Composable
private fun RingBatteryColumn(
    label: String,
    value: String,
    unit: String,
    symbol: String?,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    Column(
        modifier = modifier.semantics(mergeDescendants = true) {},
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Text(
            text = label,
            style = RaavuType.caption,
            color = colors.inkSecondary
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            if (symbol != null) {
                RaavuSymbol(name = symbol, tint = colors.battery, size = 16.dp)
            }
            Text(
                text = if (unit.isNotBlank()) "$value $unit".replace(" %", "%") else value,
                style = RaavuType.statNumber,
                color = colors.inkPrimary
            )
        }
    }
}

@Composable
private fun RingBatteryStackedMetric(
    label: String,
    value: String,
    unit: String,
    symbol: String?,
    tag: String
) {
    val colors = LocalRaavuColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {}
            .testTag(tag),
        verticalArrangement = Arrangement.spacedBy(2.dp)
    ) {
        Text(text = label, style = RaavuType.caption, color = colors.inkSecondary)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            if (symbol != null) {
                RaavuSymbol(name = symbol, tint = colors.battery, size = 18.dp)
            }
            Text(
                text = if (unit.isNotBlank()) "$value $unit".replace(" %", "%") else value,
                style = RaavuType.statNumber,
                color = colors.inkPrimary
            )
        }
    }
}

@Composable
private fun RingValueRow(
    label: String,
    value: String,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    if (fontScale >= 1.55f) {
        Column(
            modifier = modifier
                .fillMaxWidth()
                .semantics(mergeDescendants = true) {},
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(text = label, style = RaavuType.body, color = colors.inkPrimary)
            Text(text = value, style = RaavuType.body, color = colors.inkSecondary)
        }
    } else {
        Row(
            modifier = modifier
                .fillMaxWidth()
                .semantics(mergeDescendants = true) {},
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(text = label, style = RaavuType.body, color = colors.inkPrimary)
            Text(
                text = value,
                style = RaavuType.body,
                color = colors.inkSecondary,
                textAlign = TextAlign.End
            )
        }
    }
}

@Composable
private fun RingDisclosureHeader(
    title: String,
    expanded: Boolean,
    onToggle: () -> Unit,
    tag: String
) {
    val colors = LocalRaavuColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .clip(RoundedCornerShape(RaavuRadius.inner))
            .clickable(role = Role.Button, onClick = onToggle)
            .semantics(mergeDescendants = true) {
                stateDescription = if (expanded) "Expanded" else "Collapsed"
            }
            .padding(vertical = 6.dp)
            .testTag(tag),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = title,
            style = RaavuType.body,
            color = colors.inkPrimary,
            modifier = Modifier.weight(1f)
        )
        RaavuSymbol(
            name = if (expanded) "chevron.up" else "chevron.down",
            tint = colors.inkSecondary,
            size = 16.dp
        )
    }
}

@Composable
private fun LoggingIntervalSelector(
    choices: List<LoggingIntervalOption>,
    selectedMinutes: Int,
    onSelect: (Int) -> Unit
) {
    val colors = LocalRaavuColors.current
    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)) {
        for (option in choices) {
            val isSelected = option.minutes == selectedMinutes
            val shape = RoundedCornerShape(RaavuRadius.inner)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp)
                    .clip(shape)
                    .background(if (isSelected) colors.track else colors.page.copy(alpha = 0.45f))
                    .border(
                        width = if (isSelected) 1.dp else 0.75.dp,
                        color = if (isSelected) colors.readinessInk.copy(alpha = 0.65f) else colors.hairline,
                        shape = shape
                    )
                    .clickable(role = Role.RadioButton) { onSelect(option.minutes) }
                    .semantics(mergeDescendants = true) { selected = isSelected }
                    .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.s)
                    .testTag("logging_interval_${option.minutes}"),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = option.label,
                    style = RaavuType.body.copy(
                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal
                    ),
                    color = colors.inkPrimary,
                    modifier = Modifier.weight(1f)
                )
                if (isSelected) {
                    RaavuSymbol(
                        name = "checkmark.circle.fill",
                        tint = colors.statusGood,
                        size = 16.dp
                    )
                }
            }
        }
    }
}

@Composable
private fun LoggingSwitchRow(
    label: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    switchTag: String
) {
    val colors = LocalRaavuColors.current
    // Blocking 6: Make the entire row one labelled toggle control (Role.Switch) for TalkBack and
    // touch accessibility, with the Switch itself visual-only (`onCheckedChange = null`).
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .clip(RoundedCornerShape(RaavuRadius.inner))
            .toggleable(
                value = checked,
                role = Role.Switch,
                onValueChange = onCheckedChange
            )
            .padding(vertical = 4.dp)
            .testTag(switchTag),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = label,
            style = RaavuType.body,
            color = colors.inkPrimary,
            modifier = Modifier
                .weight(1f)
                .padding(end = RaavuSpace.s)
        )
        Switch(
            checked = checked,
            onCheckedChange = null,
            colors = SwitchDefaults.colors(
                checkedThumbColor = colors.onProminent,
                checkedTrackColor = colors.statusGood,
                uncheckedThumbColor = colors.inkSecondary,
                uncheckedTrackColor = colors.track
            )
        )
    }
}
