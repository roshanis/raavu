package local.example.raavu.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import local.example.raavu.R
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.SyncModeSupport
import local.example.raavu.engine.SyncStatus

/**
 * Part 2's Search and Sync page moved into the Ring tab as-is for Part 3a (the full Ring screen
 * redesign and battery card come in Part 3b).
 */
@Composable
fun RingTabScreen(
    status: SyncStatus?,
    initError: EngineError?,
    onSetTestMode: (Boolean) -> Unit,
    onSearch: () -> Unit,
    onSync: () -> Unit,
    onCancel: () -> Unit,
    onForget: () -> Unit,
    onChooseCandidate: (String, Boolean) -> Unit,
    onCancelChoosing: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val busy = status != null && (status.isFinding || status.isSyncing)

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.page)
            .testTag("ring_tab_screen"),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = RaavuSpace.maxPageWidth)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.m)
                .testTag("ring_list"),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
        ) {
            Text(
                text = stringResource(R.string.ring_section_title),
                style = RaavuType.pageTitle,
                color = colors.inkPrimary,
                modifier = Modifier
                    .padding(horizontal = 4.dp)
                    .semantics { heading() }
            )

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

            DashCard {
                val ringLabel = if (status?.hasRing == true) {
                    val base = status.ringName?.takeIf { it.isNotBlank() } ?: stringResource(R.string.ring_section_title)
                    if (status.pairedToThisPhone) base + stringResource(R.string.ring_paired_suffix) else base
                } else {
                    stringResource(R.string.ring_none_chosen)
                }
                Text(
                    text = ringLabel,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier.testTag("ring_status_label")
                )

                val lastSync = status?.lastSync
                if (lastSync != null) {
                    val summary = if (lastSync.battery != null) {
                        stringResource(R.string.last_sync_summary_with_battery, lastSync.rows, lastSync.battery)
                    } else {
                        stringResource(R.string.last_sync_summary_no_battery, lastSync.rows)
                    }
                    Text(
                        text = summary,
                        style = RaavuType.body,
                        color = colors.inkSecondary,
                        modifier = Modifier.testTag("ring_last_sync_label")
                    )
                }

                if (!status?.loggingSummary.isNullOrBlank()) {
                    Text(
                        text = status!!.loggingSummary!!,
                        style = RaavuType.footnote,
                        color = colors.inkSecondary,
                        modifier = Modifier.testTag("ring_logging_label")
                    )
                }

                if (busy) {
                    val activeStatus = requireNotNull(status)
                    val fraction = activeStatus.syncFraction
                    if (fraction != null) {
                        LinearProgressIndicator(
                            progress = { fraction.coerceIn(0.0, 1.0).toFloat() },
                            modifier = Modifier.fillMaxWidth(),
                            color = colors.readiness,
                            trackColor = colors.track
                        )
                    } else {
                        LinearProgressIndicator(
                            modifier = Modifier.fillMaxWidth(),
                            color = colors.readiness,
                            trackColor = colors.track
                        )
                    }
                    val stageText = activeStatus.syncStageLabel
                        ?: activeStatus.connectingMessage
                        ?: if (activeStatus.isFinding) stringResource(R.string.btn_search_rings) else ""
                    if (stageText.isNotBlank()) {
                        Text(
                            text = stageText,
                            style = RaavuType.footnote,
                            color = colors.inkSecondary,
                            modifier = Modifier.testTag("ring_sync_stage_label")
                        )
                    }
                }

                val messages = buildList {
                    if (initError != null) {
                        add("${initError.code}: ${initError.message}")
                    } else if (status != null) {
                        listOfNotNull(
                            status.syncProblemText?.takeIf { it.isNotBlank() },
                            status.choiceMessage?.takeIf { it.isNotBlank() },
                            status.message?.takeIf { it.isNotBlank() },
                            status.nothingFoundText?.takeIf { it.isNotBlank() }
                        ).distinct().forEach { add(it) }
                    }
                }
                if (messages.isNotEmpty()) {
                    Text(
                        text = messages.joinToString("\n"),
                        style = RaavuType.body,
                        color = colors.statusFairInk,
                        modifier = Modifier.testTag("ring_sync_message")
                    )
                }

                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                    val hasRing = status?.hasRing == true
                    val outlinedColors = ButtonDefaults.outlinedButtonColors(
                        contentColor = colors.inkPrimary,
                        disabledContentColor = colors.inkPrimary.copy(alpha = 0.38f)
                    )
                    fun outlinedBorder(enabled: Boolean): BorderStroke = BorderStroke(
                        width = 1.dp,
                        color = if (enabled) colors.inkSecondary.copy(alpha = 0.45f) else colors.hairline.copy(alpha = 0.65f)
                    )
                    // Match Palette.swift: one high-contrast prominent button (`Surface.prominent` +
                    // `Ink.onProminent`, >= 10.9:1 in light and dark) for the primary action.
                    if (hasRing) {
                        Button(
                            onClick = onSync,
                            enabled = initError == null && !busy,
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.prominent,
                                contentColor = colors.onProminent
                            ),
                            contentPadding = PaddingValues(vertical = 12.dp, horizontal = 16.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .testTag("btn_sync")
                        ) {
                            Text(text = stringResource(R.string.btn_sync_now), style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold))
                        }

                        val searchEnabled = initError == null && !busy
                        OutlinedButton(
                            onClick = onSearch,
                            enabled = searchEnabled,
                            colors = outlinedColors,
                            border = outlinedBorder(searchEnabled),
                            contentPadding = PaddingValues(vertical = 12.dp, horizontal = 16.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .testTag("btn_search")
                        ) {
                            Text(
                                text = stringResource(R.string.btn_search_rings),
                                style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold)
                            )
                        }
                    } else {
                        Button(
                            onClick = onSearch,
                            enabled = initError == null && !busy,
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.prominent,
                                contentColor = colors.onProminent
                            ),
                            contentPadding = PaddingValues(vertical = 12.dp, horizontal = 16.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .testTag("btn_search")
                        ) {
                            Text(text = stringResource(R.string.btn_search_rings), style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold))
                        }

                        Button(
                            onClick = onSync,
                            enabled = false,
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.prominent,
                                contentColor = colors.onProminent
                            ),
                            contentPadding = PaddingValues(vertical = 12.dp, horizontal = 16.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .testTag("btn_sync")
                        ) {
                            Text(text = stringResource(R.string.btn_sync_now), style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold))
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                    ) {
                        val cancelEnabled = initError == null && (busy || status?.confirmingPeripheralId != null)
                        OutlinedButton(
                            onClick = onCancel,
                            enabled = cancelEnabled,
                            colors = outlinedColors,
                            border = outlinedBorder(cancelEnabled),
                            modifier = Modifier
                                .weight(1f)
                                .defaultMinSize(minHeight = 48.dp)
                                .testTag("btn_cancel")
                        ) {
                            Text(text = stringResource(R.string.btn_cancel))
                        }
                        val forgetEnabled = initError == null && !busy && status?.hasRing == true
                        OutlinedButton(
                            onClick = onForget,
                            enabled = forgetEnabled,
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
            }

            if (status != null && status.candidates.isNotEmpty()) {
                DashCard(title = status.tapYourRingText.ifBlank { "Nearby rings" }) {
                    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                        val candidateColors = ButtonDefaults.outlinedButtonColors(
                            contentColor = colors.inkPrimary,
                            disabledContentColor = colors.inkPrimary.copy(alpha = 0.38f)
                        )
                        for (candidate in status.candidates) {
                            val candidateEnabled = !busy && !candidate.mustBeAlone
                            OutlinedButton(
                                onClick = { onChooseCandidate(candidate.peripheralId, false) },
                                enabled = candidateEnabled,
                                colors = candidateColors,
                                border = BorderStroke(
                                    width = 1.dp,
                                    color = if (candidateEnabled) colors.inkSecondary.copy(alpha = 0.45f) else colors.hairline.copy(alpha = 0.65f)
                                ),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .defaultMinSize(minHeight = 52.dp)
                                    .testTag("ring_candidate_${candidate.peripheralId}"),
                                contentPadding = PaddingValues(horizontal = RaavuSpace.m, vertical = RaavuSpace.m)
                            ) {
                                Column(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalArrangement = Arrangement.spacedBy(2.dp)
                                ) {
                                    Text(
                                        text = candidate.displayName,
                                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold)
                                    )
                                    if (!candidate.subtitle.isNullOrBlank()) {
                                        Text(
                                            text = candidate.subtitle,
                                            style = RaavuType.footnote,
                                            color = if (candidateEnabled) colors.inkSecondary else colors.inkSecondary.copy(alpha = 0.45f)
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Spacer(modifier = Modifier.height(RaavuSpace.l))
        }
    }

    // Ring-switch confirmation dialog (preserved across rotation and onStop/onStart).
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
}
