package local.example.raavu.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import local.example.raavu.engine.SleepTimeChoicesInfo
import local.example.raavu.engine.SleepTimeOption
import local.example.raavu.engine.TodayScoreRevision

/**
 * Modal bottom sheet for "Correct the sleep times" on Today > Last night, mirroring
 * `ios/RingDiary/RingDiary/SleepTimesSheet.swift`.
 * All offered stage boundaries, fit checks, short-night rules, and messages come from Swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SleepTimesModalSheet(
    choices: SleepTimeChoicesInfo?,
    isLoading: Boolean,
    isSaving: Boolean,
    errorMessage: String?,
    pickedStartIso: String? = null,
    pickedEndIso: String? = null,
    onSelectionChanged: (startIso: String?, endIso: String?) -> Unit = { _, _ -> },
    onSave: (startIso: String, endIso: String) -> Unit,
    onUseRingsTimes: () -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    fun resolveIdx(options: List<SleepTimeOption>, preferredIso: String?, fallbackIso: String?): Int {
        if (preferredIso != null) {
            val preferredIdx = options.indexOfFirst { it.iso == preferredIso }
            if (preferredIdx >= 0) return preferredIdx
        }
        if (fallbackIso != null) {
            val fallbackIdx = options.indexOfFirst { it.iso == fallbackIso }
            if (fallbackIdx >= 0) return fallbackIdx
        }
        return 0
    }

    var selectedStartIdx by rememberSaveable(
        choices?.dayIso,
        choices?.currentStartIso,
        choices?.starts?.size,
        pickedStartIso
    ) {
        mutableIntStateOf(
            if (choices != null) resolveIdx(choices.starts, pickedStartIso, choices.currentStartIso) else 0
        )
    }
    var selectedEndIdx by rememberSaveable(
        choices?.dayIso,
        choices?.currentEndIso,
        choices?.ends?.size,
        pickedEndIso
    ) {
        mutableIntStateOf(
            if (choices != null) resolveIdx(choices.ends, pickedEndIso, choices.currentEndIso) else 0
        )
    }
    var pickingSide by rememberSaveable { mutableStateOf<String?>(null) }
    var localErrorCleared by rememberSaveable(errorMessage) { mutableStateOf(false) }

    LaunchedEffect(choices, pickedStartIso, pickedEndIso) {
        if (choices != null && choices.available) {
            selectedStartIdx = resolveIdx(choices.starts, pickedStartIso, choices.currentStartIso)
            selectedEndIdx = resolveIdx(choices.ends, pickedEndIso, choices.currentEndIso)
        }
    }

    val startOpt = choices?.starts?.getOrNull(selectedStartIdx)
    val endOpt = choices?.ends?.getOrNull(selectedEndIdx)
    val fits = choices?.available == true && choices.fits(selectedStartIdx, selectedEndIdx)
    val changed = choices?.available == true &&
        (startOpt?.iso != choices.currentStartIso || endOpt?.iso != choices.currentEndIso)
    val canSave = !isLoading && !isSaving && fits && changed && startOpt != null && endOpt != null

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.page
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .testTag("sleep_times_sheet")
        ) {
            // Top bar: Cancel | Sleep times | Save
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.xs),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                TextButton(
                    onClick = onDismiss,
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("sleep_times_cancel_button")
                ) {
                    Text(text = "Cancel", style = RaavuType.body, color = colors.inkPrimary)
                }
                Text(
                    text = choices?.sheetTitle ?: "Sleep times",
                    style = RaavuType.moduleTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier.semantics { heading() }
                )
                TextButton(
                    onClick = {
                        if (startOpt != null && endOpt != null) {
                            localErrorCleared = false
                            onSave(startOpt.iso, endOpt.iso)
                        }
                    },
                    enabled = canSave,
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("sleep_times_save_button")
                ) {
                    Text(
                        text = "Save",
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = if (canSave) colors.readinessInk else colors.inkSecondary.copy(alpha = 0.45f)
                    )
                }
            }
            RaavuHairline()

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.l),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
            ) {
                when {
                    isLoading && choices == null -> {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.Center
                        ) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(24.dp),
                                strokeWidth = 2.dp,
                                color = colors.inkSecondary
                            )
                        }
                    }
                    choices != null && choices.available && startOpt != null && endOpt != null -> {
                        DashCard {
                            SleepTimePickerRow(
                                label = choices.fellAsleepLabel,
                                value = startOpt.label,
                                enabled = !isSaving && choices.starts.size > 1,
                                tag = "sleep_times_fell_asleep_row",
                                onClick = { pickingSide = "start" }
                            )
                            RaavuHairline()
                            SleepTimePickerRow(
                                label = choices.wokeUpLabel,
                                value = endOpt.label,
                                enabled = !isSaving && choices.ends.size > 1,
                                tag = "sleep_times_woke_up_row",
                                onClick = { pickingSide = "end" }
                            )
                        }
                        Text(
                            text = choices.footerFor(selectedStartIdx, selectedEndIdx),
                            style = RaavuType.footnote,
                            color = colors.inkSecondary,
                            modifier = Modifier
                                .padding(horizontal = 4.dp)
                                .testTag("sleep_times_footer")
                        )
                        if (choices.earlierLost) {
                            Text(
                                text = choices.earlierLostMessage,
                                style = RaavuType.footnote,
                                color = colors.statusFairInk,
                                modifier = Modifier
                                    .padding(horizontal = 4.dp)
                                    .testTag("sleep_times_earlier_lost")
                            )
                        }
                        if (choices.corrected) {
                            DashCard {
                                TextButton(
                                    onClick = {
                                        localErrorCleared = false
                                        onUseRingsTimes()
                                    },
                                    enabled = !isSaving,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .defaultMinSize(minHeight = 48.dp)
                                        .testTag("sleep_times_use_rings_button")
                                ) {
                                    Text(
                                        text = choices.useRingsLabel,
                                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                                        color = colors.inkPrimary
                                    )
                                }
                            }
                        }
                    }
                    else -> {
                        DashCard {
                            Text(
                                text = choices?.notNowMessage
                                    ?: "The times can't be changed right now. If a sync is running, try again when it has ended.",
                                style = RaavuType.body,
                                color = colors.inkSecondary,
                                modifier = Modifier.testTag("sleep_times_not_now")
                            )
                        }
                    }
                }

                if (!errorMessage.isNullOrBlank() && !localErrorCleared) {
                    RaavuBanner(
                        text = errorMessage,
                        modifier = Modifier.testTag("sleep_times_error_banner")
                    )
                }

                Spacer(modifier = Modifier.height(RaavuSpace.l))
            }
        }
    }

    if (pickingSide != null && choices != null && choices.available) {
        val isStart = (pickingSide == "start")
        val options: List<SleepTimeOption> = if (isStart) choices.starts else choices.ends
        val selectedIdx = if (isStart) selectedStartIdx else selectedEndIdx
        AlertDialog(
            onDismissRequest = { pickingSide = null },
            containerColor = colors.card,
            titleContentColor = colors.inkPrimary,
            textContentColor = colors.inkPrimary,
            title = {
                Text(
                    text = if (isStart) choices.fellAsleepLabel else choices.wokeUpLabel,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 320.dp)
                        .verticalScroll(rememberScrollState())
                ) {
                    options.forEachIndexed { idx, opt ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .clip(RoundedCornerShape(RaavuRadius.inner))
                                .clickable(role = Role.RadioButton) {
                                    if (isStart) {
                                        selectedStartIdx = idx
                                        onSelectionChanged(opt.iso, choices.ends.getOrNull(selectedEndIdx)?.iso)
                                    } else {
                                        selectedEndIdx = idx
                                        onSelectionChanged(choices.starts.getOrNull(selectedStartIdx)?.iso, opt.iso)
                                    }
                                    localErrorCleared = true
                                    pickingSide = null
                                }
                                .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.xs)
                                .semantics(mergeDescendants = true) {}
                                .testTag("sleep_time_option_${if (isStart) "start" else "end"}_$idx"),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                        ) {
                            RadioButton(
                                selected = idx == selectedIdx,
                                onClick = null,
                                colors = RadioButtonDefaults.colors(
                                    selectedColor = colors.readinessInk,
                                    unselectedColor = colors.inkSecondary
                                )
                            )
                            Text(text = opt.label, style = RaavuType.body, color = colors.inkPrimary)
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { pickingSide = null }) {
                    Text(text = "Cancel", color = colors.inkSecondary)
                }
            }
        )
    }
}

@Composable
private fun SleepTimePickerRow(
    label: String,
    value: String,
    enabled: Boolean,
    tag: String,
    onClick: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    if (fontScale >= 1.4f) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 48.dp)
                .clip(RoundedCornerShape(RaavuRadius.inner))
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .padding(vertical = RaavuSpace.xs)
                .semantics(mergeDescendants = true) {}
                .testTag(tag),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(text = label, style = RaavuType.body, color = colors.inkPrimary)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(text = value, style = RaavuType.body, color = colors.inkSecondary, modifier = Modifier.weight(1f))
                if (enabled) RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
            }
        }
    } else {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 48.dp)
                .clip(RoundedCornerShape(RaavuRadius.inner))
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .padding(vertical = RaavuSpace.xs)
                .semantics(mergeDescendants = true) {}
                .testTag(tag),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(text = label, style = RaavuType.body, color = colors.inkPrimary)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(text = value, style = RaavuType.body, color = colors.inkSecondary)
                if (enabled) RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
            }
        }
    }
}

// MARK: - Score revision notice card & detail sheet (mirrors TodayView.swift:1129-1212)

@Composable
fun ScoreRevisionNoticeCard(
    revision: TodayScoreRevision,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    DashCard(
        modifier = modifier
            .clip(RoundedCornerShape(RaavuRadius.card))
            .clickable(role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) {}
            .testTag("score_revision_notice_card")
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 48.dp),
            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
            verticalAlignment = Alignment.Top
        ) {
            RaavuSymbol(
                name = "clock.arrow.circlepath",
                tint = colors.sleepInk,
                size = 18.dp,
                modifier = Modifier.padding(top = 2.dp)
            )
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Text(
                    text = revision.headline,
                    style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.inkPrimary
                )
                Text(
                    text = revision.reasonLine,
                    style = RaavuType.caption,
                    color = colors.inkSecondary
                )
            }
            RaavuSymbol(
                name = "chevron.right",
                tint = colors.inkSecondary,
                size = 14.dp,
                modifier = Modifier.padding(top = 4.dp)
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ScoreRevisionModalSheet(
    revision: TodayScoreRevision,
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
                .testTag("score_revision_sheet")
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.xs),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = revision.sheetTitle,
                    style = RaavuType.moduleTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier
                        .weight(1f)
                        .semantics { heading() }
                )
                TextButton(
                    onClick = onDismiss,
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("score_revision_done_button")
                ) {
                    Text(
                        text = "Done",
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                }
            }
            RaavuHairline()
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.l),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
            ) {
                Text(
                    text = revision.headline,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
                Text(
                    text = revision.reasonLine,
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
                DashCard {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                    ) {
                        Text(
                            text = revision.measurementHeader,
                            style = RaavuType.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.inkSecondary,
                            modifier = Modifier.weight(1.4f)
                        )
                        Text(
                            text = revision.previousHeader,
                            style = RaavuType.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.inkSecondary,
                            modifier = Modifier.weight(1f)
                        )
                        Text(
                            text = revision.updatedHeader,
                            style = RaavuType.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.inkSecondary,
                            modifier = Modifier.weight(1f)
                        )
                    }
                    for (row in revision.rows) {
                        RaavuHairline()
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .semantics(mergeDescendants = true) {},
                            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = row.label,
                                style = RaavuType.body,
                                color = colors.inkSecondary,
                                modifier = Modifier.weight(1.4f)
                            )
                            Text(
                                text = row.previousValue,
                                style = RaavuType.body,
                                color = colors.inkPrimary,
                                modifier = Modifier.weight(1f)
                            )
                            Text(
                                text = row.updatedValue,
                                style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.inkPrimary,
                                modifier = Modifier.weight(1f)
                            )
                        }
                    }
                }
                Text(
                    text = revision.caption,
                    style = RaavuType.caption,
                    color = colors.inkSecondary,
                    modifier = Modifier.testTag("score_revision_caption")
                )
                Spacer(modifier = Modifier.height(RaavuSpace.l))
            }
        }
    }
}
