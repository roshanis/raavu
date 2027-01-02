package local.example.raavu.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import local.example.raavu.engine.DeleteAllStatusInfo
import local.example.raavu.engine.EarlyPrivacyModeReader
import local.example.raavu.engine.FeatureTourInfo
import local.example.raavu.engine.PrivacyCoverInfo
import local.example.raavu.engine.RestoreResult
import local.example.raavu.engine.SettingsOption
import local.example.raavu.engine.SettingsSnapshot

/**
 * Full-screen Settings page opened from the Ring tab, matching `SettingsPage.swift` in exact
 * `SettingsLayout.Part` order (Mornings, Display, Your backups, Delete all my data, About).
 * Every left-out 0.7.5 section is omitted cleanly with zero dead buttons or pointers.
 */
@Composable
fun SettingsScreen(
    settings: SettingsSnapshot,
    settingsSaveError: String? = null,
    settingsSaveErrorOffersReset: Boolean = false,
    onResetSettings: () -> Unit = {},
    onBack: () -> Unit,
    onSetWakeMinute: (Int) -> Unit,
    onSetOwnSleepNeed: (Int) -> Unit,
    onSetUnits: (String) -> Unit,
    onSetLook: (String) -> Unit,
    onSetCompactDashboard: (Boolean) -> Unit,
    onSetFoldCards: (Boolean) -> Unit,
    onSetSameOrderAllDay: (Boolean) -> Unit,
    onSetHideStress: (Boolean) -> Unit,
    onSetHideCalories: (Boolean) -> Unit,
    onSetPrivacyMode: (Boolean) -> Unit,
    showFeatureList: Boolean = false,
    onSetShowFeatureList: (Boolean) -> Unit = {},
    showDeleteAllPage: Boolean = false,
    onSetShowDeleteAllPage: (Boolean) -> Unit = {},
    deleteAllStatus: DeleteAllStatusInfo? = null,
    isDeviceSecure: Boolean = true,
    onStartDeleteAll: () -> Unit = {},
    syncBusy: Boolean = false,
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
    modifier: Modifier = Modifier
) {
    if (showFeatureList) {
        FeatureListScreen(
            tour = settings.tour,
            onBack = { onSetShowFeatureList(false) },
            modifier = modifier
        )
        return
    }
    if (showDeleteAllPage) {
        DeleteAllPage(
            section = settings.deleteAll,
            status = deleteAllStatus,
            isDeviceSecure = isDeviceSecure,
            onStartDelete = onStartDeleteAll,
            onBack = { onSetShowDeleteAllPage(false) },
            modifier = modifier
        )
        return
    }

    BackHandler(onBack = onBack)

    val colors = LocalRaavuColors.current
    val scrollState = rememberScrollState()
    val editable = settings.canSaveSettings
    val hasProblemMessage = !settings.settingsProblemMessage.isNullOrBlank()
    val errorNamesReset = !settingsSaveError.isNullOrBlank() &&
        settingsSaveError.contains("Start with fresh settings", ignoreCase = true)
    val offersReset = hasProblemMessage || settingsSaveErrorOffersReset || errorNamesReset

    var activePicker by rememberSaveable { mutableStateOf<String?>(null) }
    var confirmingReset by rememberSaveable { mutableStateOf(false) }
    var confirmingBackupFolder by rememberSaveable { mutableStateOf(false) }
    var confirmingStopBackups by rememberSaveable { mutableStateOf(false) }
    var confirmingResetBackupConfig by rememberSaveable { mutableStateOf(false) }
    var confirmingRestore by rememberSaveable { mutableStateOf(false) }

    androidx.compose.runtime.LaunchedEffect(settingsSaveErrorOffersReset, errorNamesReset) {
        if (settingsSaveErrorOffersReset || errorNamesReset) {
            scrollState.scrollTo(0)
        }
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            .testTag("settings_screen"),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = RaavuSpace.maxPageWidth)
                .fillMaxSize()
        ) {
            // Top navigation bar with Back button and "Settings" title.
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 52.dp)
                    .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.xs),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
            ) {
                Row(
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .clip(RoundedCornerShape(RaavuRadius.inner))
                        .clickable(role = Role.Button, onClick = onBack)
                        .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.s)
                        .testTag("settings_back_button"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    RaavuSymbol(name = "chevron.left", tint = colors.inkPrimary, size = 16.dp)
                    Text(text = "Ring", style = RaavuType.body, color = colors.inkPrimary)
                }
                Text(
                    text = settings.settingsTitle,
                    style = RaavuType.moduleTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier
                        .weight(1f)
                        .semantics { heading() }
                        .testTag("settings_header_title")
                )
            }
            RaavuHairline()

            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(scrollState)
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.l)
                    .testTag("settings_list"),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)
            ) {
                // Visible warning when raavu-settings.json was damaged, unreadable, or newer version,
                // plus confirmed "Start with fresh settings" recovery keeping the old file beside
                // the new one (shown whenever a settings problem exists OR a mid-Settings save error
                // requires starting fresh, Round 2 Addition A).
                if (offersReset) {
                    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                        if (hasProblemMessage) {
                            RaavuBanner(
                                text = settings.settingsProblemMessage!!,
                                modifier = Modifier.testTag("settings_problem_banner")
                            )
                        }
                        OutlinedButton(
                            onClick = { confirmingReset = true },
                            colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.inkPrimary),
                            border = BorderStroke(1.dp, colors.inkSecondary.copy(alpha = 0.45f)),
                            contentPadding = PaddingValues(horizontal = RaavuSpace.xl, vertical = 12.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .testTag("reset_settings_button")
                        ) {
                            Text(
                                text = "Start with fresh settings",
                                style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                                textAlign = TextAlign.Center
                            )
                        }
                    }
                }

                // 1. Mornings section (SettingsLayout.Part.mornings)
                SettingsSectionBlock(title = settings.mornings.title) {
                    DashCard {
                        SettingsPickerRow(
                            title = settings.mornings.wakeTitle,
                            value = settings.mornings.wakeValueLabel,
                            note = settings.mornings.wakeNote,
                            enabled = editable,
                            tag = "setting_wake_time",
                            onClick = { activePicker = "wake" }
                        )
                        RaavuHairline()
                        SettingsPickerRow(
                            title = settings.mornings.sleepNeedTitle,
                            value = settings.mornings.sleepNeedValueLabel,
                            note = settings.mornings.sleepNeedFooter,
                            enabled = editable,
                            tag = "setting_sleep_need",
                            onClick = { activePicker = "sleep_need" }
                        )
                    }
                }

                // 2. Display section (SettingsLayout.Part.display)
                SettingsSectionBlock(
                    title = settings.display.title,
                    footer = settings.display.footer
                ) {
                    DashCard {
                        val currentUnitsLabel = settings.display.unitsChoices
                            .firstOrNull { it.value == settings.display.effectiveUnits }?.label
                            ?: settings.display.effectiveUnits
                        SettingsPickerRow(
                            title = settings.display.unitsTitle,
                            value = currentUnitsLabel,
                            note = null,
                            enabled = editable,
                            tag = "setting_units",
                            onClick = { activePicker = "units" }
                        )
                        RaavuHairline()
                        val currentLookLabel = settings.display.lookChoices
                            .firstOrNull { it.value == settings.display.effectiveLook }?.label
                            ?: settings.display.effectiveLook
                        SettingsPickerRow(
                            title = settings.display.lookTitle,
                            value = currentLookLabel,
                            note = settings.display.lookNote,
                            enabled = editable,
                            tag = "setting_look",
                            onClick = { activePicker = "look" }
                        )
                        RaavuHairline()
                        SettingsSwitchRow(
                            title = settings.display.compactTitle,
                            note = null,
                            checked = settings.display.compactDashboard,
                            enabled = editable,
                            tag = "setting_compact_dashboard",
                            onCheckedChange = onSetCompactDashboard
                        )
                        RaavuHairline()
                        SettingsSwitchRow(
                            title = settings.display.foldCardsTitle,
                            note = null,
                            checked = settings.display.foldCards,
                            enabled = editable,
                            tag = "setting_fold_cards",
                            onCheckedChange = onSetFoldCards
                        )
                        RaavuHairline()
                        SettingsSwitchRow(
                            title = settings.display.sameOrderTitle,
                            note = settings.display.sameOrderNote,
                            checked = settings.display.sameOrderAllDay,
                            enabled = editable,
                            tag = "setting_same_order",
                            onCheckedChange = onSetSameOrderAllDay
                        )
                        RaavuHairline()
                        SettingsSwitchRow(
                            title = settings.display.hideStressTitle,
                            note = null,
                            checked = settings.display.hideStress,
                            enabled = editable,
                            tag = "setting_hide_stress",
                            onCheckedChange = onSetHideStress
                        )
                        RaavuHairline()
                        SettingsSwitchRow(
                            title = settings.display.hideCaloriesTitle,
                            note = null,
                            checked = settings.display.hideCalories,
                            enabled = editable,
                            tag = "setting_hide_calories",
                            onCheckedChange = onSetHideCalories
                        )
                        RaavuHairline()
                        SettingsSwitchRow(
                            title = settings.display.privacyModeTitle,
                            note = settings.display.privacyModeNote,
                            checked = settings.display.privacyMode,
                            enabled = editable,
                            tag = "setting_privacy_mode",
                            onCheckedChange = onSetPrivacyMode
                        )
                    }
                }

                // 3. Your backups section (SettingsLayout.Part.yourBackups)
                val backups = settings.backups
                val anyBusy = syncBusy || backupBusy || restoreBusy
                val backupConfigBroken = !backups.configProblemMessage.isNullOrBlank()
                SettingsSectionBlock(
                    title = backups.title,
                    footer = backups.footer
                ) {
                    DashCard(modifier = Modifier.testTag("settings_backups_card")) {
                        if (backupConfigBroken) {
                            SettingsProblemLine(
                                text = backups.configProblemMessage!!,
                                tag = "backup_config_problem_row"
                            )
                            if (backups.canResetConfig) {
                                RaavuHairline()
                                SettingsActionRow(
                                    title = backups.resetConfigButtonLabel,
                                    symbol = "arrow.counterclockwise",
                                    enabled = !anyBusy,
                                    tag = "backup_reset_config_button",
                                    onClick = { confirmingResetBackupConfig = true }
                                )
                            }
                            RaavuHairline()
                        }
                        if (backups.hasFolder && !backupConfigBroken) {
                            SettingsValueRow(
                                title = backups.folderLabel,
                                value = backups.folderName ?: "",
                                tag = "backup_folder_row"
                            )
                            RaavuHairline()
                            SettingsValueRow(
                                title = backups.lastBackupLabel,
                                value = backupLastTextOverride ?: backups.lastBackupText,
                                tag = "backup_last_row"
                            )
                            if (!backupProblem.isNullOrBlank()) {
                                RaavuHairline()
                                SettingsProblemLine(
                                    text = backupProblem,
                                    tag = "backup_problem_row"
                                )
                            } else if (!backupNote.isNullOrBlank()) {
                                RaavuHairline()
                                Text(
                                    text = backupNote,
                                    style = RaavuType.caption,
                                    color = colors.inkSecondary,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(vertical = 8.dp)
                                        .testTag("backup_note_row")
                                )
                            }
                            if (backupSaving) {
                                RaavuHairline()
                                SettingsProgressLine(
                                    text = backups.savingLabel,
                                    tag = "backup_saving_row"
                                )
                            }
                            RaavuHairline()
                            SettingsActionRow(
                                title = backups.backUpNowLabel,
                                symbol = "square.and.arrow.up",
                                enabled = !anyBusy && backups.hasRingData && backups.canBackUp,
                                tag = "backup_now_button",
                                onClick = onBackUpNow
                            )
                            RaavuHairline()
                            SettingsActionRow(
                                title = backups.chooseAnotherLabel,
                                symbol = "folder",
                                enabled = !backupBusy,
                                tag = "backup_choose_another_button",
                                onClick = { confirmingBackupFolder = true }
                            )
                            RaavuHairline()
                            SettingsActionRow(
                                title = backups.restoreButtonTitle,
                                symbol = "arrow.counterclockwise",
                                enabled = !anyBusy,
                                tag = "backup_restore_button",
                                onClick = { confirmingRestore = true }
                            )
                            if (restoreBusy) {
                                RaavuHairline()
                                SettingsProgressLine(
                                    text = backups.restoreWorkingLabel,
                                    tag = "restore_working_row"
                                )
                            } else if (restoreResult != null) {
                                RaavuHairline()
                                RestoreSummaryBlock(
                                    result = restoreResult,
                                    tag = "restore_summary_row"
                                )
                            }
                            RaavuHairline()
                            SettingsActionRow(
                                title = backups.stopLabel,
                                symbol = "xmark.circle",
                                enabled = !backupBusy,
                                tag = "backup_stop_button",
                                onClick = { confirmingStopBackups = true }
                            )
                        } else {
                            SettingsActionRow(
                                title = backups.chooseFolderLabel,
                                symbol = "folder.badge.plus",
                                enabled = !backupBusy && !backupConfigBroken,
                                tag = "backup_choose_folder_button",
                                onClick = { confirmingBackupFolder = true }
                            )
                            RaavuHairline()
                            SettingsActionRow(
                                title = backups.restoreButtonTitle,
                                symbol = "arrow.counterclockwise",
                                enabled = !anyBusy,
                                tag = "backup_restore_button",
                                onClick = { confirmingRestore = true }
                            )
                            if (restoreBusy) {
                                RaavuHairline()
                                SettingsProgressLine(
                                    text = backups.restoreWorkingLabel,
                                    tag = "restore_working_row"
                                )
                            } else if (restoreResult != null) {
                                RaavuHairline()
                                RestoreSummaryBlock(
                                    result = restoreResult,
                                    tag = "restore_summary_row"
                                )
                            }
                            if (backupSaving) {
                                RaavuHairline()
                                SettingsProgressLine(
                                    text = backups.savingLabel,
                                    tag = "backup_saving_row"
                                )
                            }
                            if (!backupProblem.isNullOrBlank()) {
                                RaavuHairline()
                                SettingsProblemLine(
                                    text = backupProblem,
                                    tag = "backup_problem_row"
                                )
                            } else if (!backupNote.isNullOrBlank()) {
                                RaavuHairline()
                                Text(
                                    text = backupNote,
                                    style = RaavuType.caption,
                                    color = colors.inkSecondary,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(vertical = 8.dp)
                                        .testTag("backup_note_row")
                                )
                            }
                        }
                    }
                }

                // 4. Delete all my data section (SettingsLayout.Part.deleteAll)
                DashCard(modifier = Modifier.testTag("settings_delete_all_card")) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = 48.dp)
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .clickable(role = Role.Button) { onSetShowDeleteAllPage(true) }
                            .padding(vertical = RaavuSpace.xs)
                            .semantics(mergeDescendants = true) {}
                            .testTag("setting_delete_all"),
                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RaavuSymbol(name = "trash", tint = colors.inkPrimary, size = 18.dp)
                        Text(
                            text = settings.deleteAll.title,
                            style = RaavuType.body,
                            color = colors.inkPrimary,
                            modifier = Modifier.weight(1f)
                        )
                        RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
                    }
                }

                // 5. About section (SettingsLayout.Part.about)
                SettingsSectionBlock(title = settings.about.title) {
                    DashCard(modifier = Modifier.testTag("settings_about_card")) {
                        SettingsValueRow(
                            title = settings.about.versionLabel,
                            value = settings.about.versionText,
                            tag = "setting_version"
                        )
                        RaavuHairline()
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .clip(RoundedCornerShape(RaavuRadius.inner))
                                .clickable(role = Role.Button) { onSetShowFeatureList(true) }
                                .padding(vertical = RaavuSpace.xs)
                                .semantics(mergeDescendants = true) {}
                                .testTag("setting_what_raavu_can_do"),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = settings.about.whatRaavuCanDoLabel,
                                style = RaavuType.body,
                                color = colors.inkPrimary,
                                modifier = Modifier.weight(1f)
                            )
                            RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
                        }
                        for (paragraph in settings.about.paragraphs) {
                            RaavuHairline()
                            Text(
                                text = paragraph,
                                style = RaavuType.body,
                                color = colors.inkPrimary
                            )
                        }
                    }
                }

                Spacer(modifier = Modifier.height(RaavuSpace.l))
            }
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

    if (confirmingBackupFolder) {
        val alertScroll = rememberScrollState()
        AlertDialog(
            onDismissRequest = { confirmingBackupFolder = false },
            properties = DialogProperties(usePlatformDefaultWidth = false),
            containerColor = colors.card,
            titleContentColor = colors.inkPrimary,
            textContentColor = colors.inkSecondary,
            modifier = Modifier
                .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s)
                .widthIn(max = 520.dp)
                .fillMaxWidth()
                .testTag("backup_folder_alert_dialog"),
            title = {
                Text(
                    text = settings.backups.alertTitle,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Column(modifier = Modifier.verticalScroll(alertScroll)) {
                    Text(
                        text = settings.backups.alertMessage,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmingBackupFolder = false
                        onChooseBackupFolder()
                    },
                    modifier = Modifier.testTag("backup_folder_alert_confirm")
                ) {
                    Text(
                        text = settings.backups.alertChooseLabel,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { confirmingBackupFolder = false },
                    modifier = Modifier.testTag("backup_folder_alert_cancel")
                ) {
                    Text(
                        text = settings.backups.alertCancelLabel,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
            }
        )
    }

    if (confirmingResetBackupConfig) {
        AlertDialog(
            onDismissRequest = { confirmingResetBackupConfig = false },
            containerColor = colors.card,
            titleContentColor = colors.inkPrimary,
            textContentColor = colors.inkSecondary,
            modifier = Modifier.testTag("backup_reset_config_dialog"),
            title = {
                Text(
                    text = settings.backups.resetConfigConfirmTitle,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Text(
                    text = settings.backups.resetConfigConfirmMessage,
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmingResetBackupConfig = false
                        onResetBackupConfig()
                    },
                    modifier = Modifier.testTag("backup_reset_config_confirm_button")
                ) {
                    Text(
                        text = settings.backups.resetConfigConfirmButton,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { confirmingResetBackupConfig = false },
                    modifier = Modifier.testTag("backup_reset_config_cancel_button")
                ) {
                    Text(
                        text = settings.backups.stopCancelLabel,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
            }
        )
    }

    if (confirmingStopBackups) {
        AlertDialog(
            onDismissRequest = { confirmingStopBackups = false },
            containerColor = colors.card,
            titleContentColor = colors.inkPrimary,
            textContentColor = colors.inkSecondary,
            modifier = Modifier.testTag("backup_stop_confirm_dialog"),
            title = {
                Text(
                    text = settings.backups.stopTitle,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Text(
                    text = settings.backups.stopMessage,
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmingStopBackups = false
                        onStopBackups()
                    },
                    modifier = Modifier.testTag("backup_stop_confirm_button")
                ) {
                    Text(
                        text = settings.backups.stopConfirmLabel,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.statusFairInk
                    )
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { confirmingStopBackups = false },
                    modifier = Modifier.testTag("backup_stop_cancel_button")
                ) {
                    Text(
                        text = settings.backups.stopCancelLabel,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
            }
        )
    }

    if (confirmingRestore) {
        val restoreScroll = rememberScrollState()
        val restoreBody = if (isDeviceSecure) {
            settings.backups.restoreConfirmMessage
        } else {
            "${settings.backups.restoreConfirmMessage}\n\n${settings.backups.restoreNoScreenLockNote}"
        }
        AlertDialog(
            onDismissRequest = { confirmingRestore = false },
            properties = DialogProperties(usePlatformDefaultWidth = false),
            containerColor = colors.card,
            titleContentColor = colors.inkPrimary,
            textContentColor = colors.inkSecondary,
            modifier = Modifier
                .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s)
                .widthIn(max = 520.dp)
                .fillMaxWidth()
                .testTag("restore_confirm_dialog"),
            title = {
                Text(
                    text = settings.backups.restoreConfirmTitle,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Column(modifier = Modifier.verticalScroll(restoreScroll)) {
                    Text(
                        text = restoreBody,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmingRestore = false
                        onPickRestoreFile()
                    },
                    modifier = Modifier.testTag("restore_confirm_choose_button")
                ) {
                    Text(
                        text = settings.backups.restoreConfirmChooseLabel,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { confirmingRestore = false },
                    modifier = Modifier.testTag("restore_confirm_cancel_button")
                ) {
                    Text(
                        text = settings.backups.restoreConfirmCancelLabel,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
            }
        )
    }

    if (showBackupPasswordCreate) {
        BackupPasswordCreateDialog(
            backups = settings.backups,
            keyFileCorrupt = backupPasswordCreateKeyCorrupt,
            busy = backupBusy,
            errorText = backupPasswordCreateError,
            onConfirm = onSubmitNewBackupPassword,
            onDismiss = onDismissBackupPasswordCreate
        )
    }

    if (showBackupPasswordReenter) {
        BackupPasswordReenterDialog(
            backups = settings.backups,
            busy = backupBusy,
            errorText = backupPasswordReenterError,
            onConfirm = onSubmitReenterBackupPassword,
            onChooseNewPassword = onChooseNewBackupPasswordInstead,
            onDismiss = onDismissBackupPasswordReenter
        )
    }

    if (showRestorePassword) {
        RestorePasswordDialog(
            backups = settings.backups,
            busy = restoreBusy,
            errorText = restorePasswordError,
            onConfirm = onSubmitRestorePassword,
            onDismiss = onDismissRestorePassword
        )
    }

    // Picker dialogs
    when (activePicker) {
        "wake" -> SettingsOptionDialog(
            title = settings.mornings.wakeTitle,
            options = settings.mornings.wakeChoices,
            selectedValue = settings.mornings.wakeMinute.toString(),
            onSelect = { value ->
                activePicker = null
                value.toIntOrNull()?.let(onSetWakeMinute)
            },
            onDismiss = { activePicker = null }
        )
        "sleep_need" -> SettingsOptionDialog(
            title = settings.mornings.sleepNeedTitle,
            options = settings.mornings.sleepNeedChoices,
            selectedValue = (settings.mornings.sleepNeedMinutes ?: 0).toString(),
            onSelect = { value ->
                activePicker = null
                value.toIntOrNull()?.let(onSetOwnSleepNeed)
            },
            onDismiss = { activePicker = null }
        )
        "units" -> SettingsOptionDialog(
            title = settings.display.unitsTitle,
            options = settings.display.unitsChoices,
            selectedValue = settings.display.effectiveUnits,
            onSelect = { value ->
                activePicker = null
                onSetUnits(value)
            },
            onDismiss = { activePicker = null }
        )
        "look" -> SettingsOptionDialog(
            title = settings.display.lookTitle,
            options = settings.display.lookChoices,
            selectedValue = settings.display.effectiveLook,
            onSelect = { value ->
                activePicker = null
                onSetLook(value)
            },
            onDismiss = { activePicker = null }
        )
    }
}

@Composable
fun FeatureListScreen(
    tour: FeatureTourInfo,
    onBack: () -> Unit,
    modifier: Modifier = Modifier
) {
    BackHandler(onBack = onBack)
    val colors = LocalRaavuColors.current
    val scrollState = rememberScrollState()

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            .testTag("feature_list_screen"),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = RaavuSpace.maxPageWidth)
                .fillMaxSize()
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 52.dp)
                    .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.xs),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
            ) {
                Row(
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .clip(RoundedCornerShape(RaavuRadius.inner))
                        .clickable(role = Role.Button, onClick = onBack)
                        .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.s)
                        .testTag("feature_list_back_button"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    RaavuSymbol(name = "chevron.left", tint = colors.inkPrimary, size = 16.dp)
                    Text(text = "Settings", style = RaavuType.body, color = colors.inkPrimary)
                }
                Text(
                    text = tour.title,
                    style = RaavuType.moduleTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier
                        .weight(1f)
                        .semantics { heading() }
                )
            }
            RaavuHairline()

            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(scrollState)
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.l),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)
            ) {
                for (page in tour.pages) {
                    SettingsSectionBlock(title = page.title) {
                        DashCard {
                            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)) {
                                for (feature in page.features) {
                                    FeatureItemRow(feature = feature, showsPlace = true)
                                }
                            }
                        }
                    }
                }
                Spacer(modifier = Modifier.height(RaavuSpace.l))
            }
        }
    }
}

/**
 * Confirmation dialog shared by Setup Question and Settings before replacing an unreadable,
 * damaged, or newer-version settings file with defaults while keeping the old file beside it.
 */
@Composable
fun ResetSettingsConfirmDialog(
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    hasEarlierSettingsFile: Boolean = EarlyPrivacyModeReader.hasSettingsEntry(LocalContext.current.filesDir)
) {
    val colors = LocalRaavuColors.current
    val bodyText = if (hasEarlierSettingsFile) {
        "Privacy mode will be off, so your readings show again. Raavu will keep your earlier settings file beside the new one and start with default settings. Your ring history and readings are not changed."
    } else {
        "Privacy mode will be off, so your readings show again. Raavu will start with default settings. Your ring history and readings are not changed."
    }
    val textScroll = rememberScrollState()
    AlertDialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
        containerColor = colors.card,
        titleContentColor = colors.inkPrimary,
        textContentColor = colors.inkSecondary,
        modifier = Modifier
            .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s)
            .widthIn(max = 520.dp)
            .fillMaxWidth()
            .testTag("reset_settings_confirm_dialog"),
        title = {
            Text(
                text = "Start with fresh settings?",
                style = RaavuType.cardTitle,
                color = colors.inkPrimary
            )
        },
        text = {
            Box(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .verticalScroll(textScroll)
                        .padding(bottom = if (textScroll.canScrollForward) 12.dp else 0.dp)
                        .testTag("reset_settings_confirm_text_scroll")
                ) {
                    Text(
                        text = bodyText,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
                if (textScroll.canScrollForward) {
                    Box(
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .fillMaxWidth()
                            .height(18.dp)
                            .background(
                                Brush.verticalGradient(
                                    colors = listOf(Color.Transparent, colors.card)
                                )
                            )
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = onConfirm,
                modifier = Modifier.testTag("confirm_reset_settings_button")
            ) {
                Text(
                    text = "Start fresh",
                    style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.inkPrimary
                )
            }
        },
        dismissButton = {
            TextButton(
                onClick = onDismiss,
                modifier = Modifier.testTag("cancel_reset_settings_button")
            ) {
                Text(text = "Cancel", style = RaavuType.body, color = colors.inkSecondary)
            }
        }
    )
}

/**
 * Full-page cover shown in place of Today and Trends readings when Privacy mode is on (Promise P2).
 * Draws zero scores, numbers, charts, rings, tints, or explainers.
 */
@Composable
fun PrivacyCoverCard(
    cover: PrivacyCoverInfo,
    onOpenSettings: (() -> Unit)? = null,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    DashCard(modifier = modifier.testTag("privacy_cover_card")) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = RaavuSpace.xl),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .semantics(mergeDescendants = true) {},
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
            ) {
                RaavuSymbol(name = cover.symbol, tint = colors.inkSecondary, size = 32.dp)
                Text(
                    text = cover.title,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.semantics { heading() }
                )
                Text(
                    text = cover.detail,
                    style = RaavuType.body,
                    color = colors.inkSecondary,
                    textAlign = TextAlign.Center
                )
            }
            if (onOpenSettings != null) {
                OutlinedButton(
                    onClick = onOpenSettings,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.inkPrimary),
                    border = BorderStroke(1.dp, colors.inkSecondary.copy(alpha = 0.45f)),
                    contentPadding = PaddingValues(horizontal = RaavuSpace.xl, vertical = 12.dp),
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("privacy_cover_open_settings_button")
                ) {
                    Text(
                        text = "Open Settings",
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        textAlign = TextAlign.Center
                    )
                }
            }
        }
    }
}

@Composable
private fun SettingsSectionBlock(
    title: String,
    footer: String? = null,
    content: @Composable () -> Unit
) {
    val colors = LocalRaavuColors.current
    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
        Text(
            text = title.uppercase(),
            style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
            color = colors.inkSecondary,
            modifier = Modifier
                .padding(horizontal = 4.dp)
                .semantics { heading() }
        )
        content()
        if (!footer.isNullOrBlank()) {
            Text(
                text = footer,
                style = RaavuType.footnote,
                color = colors.inkSecondary,
                modifier = Modifier.padding(horizontal = 4.dp)
            )
        }
    }
}

@Composable
private fun SettingsPickerRow(
    title: String,
    value: String,
    note: String?,
    enabled: Boolean,
    tag: String,
    onClick: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val stacked = fontScale >= 1.4f

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(RaavuRadius.inner))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .defaultMinSize(minHeight = 48.dp)
            .padding(vertical = RaavuSpace.xs)
            .semantics(mergeDescendants = true) {}
            .testTag(tag),
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs, Alignment.CenterVertically)
    ) {
        if (stacked) {
            Text(
                text = title,
                style = RaavuType.body,
                color = if (enabled) colors.inkPrimary else colors.inkSecondary
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text(
                    text = value,
                    style = RaavuType.body.copy(fontWeight = FontWeight.Medium),
                    color = colors.inkSecondary,
                    modifier = Modifier.weight(1f)
                )
                RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = title,
                    style = RaavuType.body,
                    color = if (enabled) colors.inkPrimary else colors.inkSecondary,
                    modifier = Modifier.weight(1f)
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Text(
                        text = value,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                    RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
                }
            }
        }
        if (!note.isNullOrBlank()) {
            Text(text = note, style = RaavuType.footnote, color = colors.inkSecondary)
        }
    }
}

@Composable
private fun SettingsSwitchRow(
    title: String,
    note: String?,
    checked: Boolean,
    enabled: Boolean,
    tag: String,
    onCheckedChange: (Boolean) -> Unit
) {
    val colors = LocalRaavuColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(RaavuRadius.inner))
            .toggleable(
                value = checked,
                enabled = enabled,
                role = Role.Switch,
                onValueChange = onCheckedChange
            )
            .defaultMinSize(minHeight = 48.dp)
            .padding(vertical = RaavuSpace.xs)
            .semantics(mergeDescendants = true) {
                stateDescription = if (checked) "On" else "Off"
            }
            .testTag(tag),
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs, Alignment.CenterVertically)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = title,
                style = RaavuType.body,
                color = if (enabled) colors.inkPrimary else colors.inkSecondary,
                modifier = Modifier
                    .weight(1f)
                    .padding(end = RaavuSpace.m)
            )
            Switch(
                checked = checked,
                onCheckedChange = null,
                enabled = enabled,
                colors = SwitchDefaults.colors(
                    checkedThumbColor = colors.card,
                    checkedTrackColor = colors.statusGood,
                    uncheckedThumbColor = colors.inkSecondary,
                    uncheckedTrackColor = colors.track
                )
            )
        }
        if (!note.isNullOrBlank()) {
            Text(text = note, style = RaavuType.footnote, color = colors.inkSecondary)
        }
    }
}

@Composable
private fun SettingsValueRow(
    title: String,
    value: String,
    tag: String
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    if (fontScale >= 1.4f) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .semantics(mergeDescendants = true) {}
                .testTag(tag),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(text = title, style = RaavuType.body, color = colors.inkPrimary)
            Text(text = value, style = RaavuType.body, color = colors.inkSecondary)
        }
    } else {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 40.dp)
                .semantics(mergeDescendants = true) {}
                .testTag(tag),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(text = title, style = RaavuType.body, color = colors.inkPrimary)
            Text(text = value, style = RaavuType.body, color = colors.inkSecondary)
        }
    }
}

@Composable
private fun SettingsOptionDialog(
    title: String,
    options: List<SettingsOption>,
    selectedValue: String,
    onSelect: (String) -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val scrollState = rememberScrollState()
    var initialScrollDone by remember(title, selectedValue) { mutableStateOf(false) }
    var selectedRowTopPx by remember(title, selectedValue) { mutableStateOf<Int?>(null) }
    var viewportHeightPx by remember(title, selectedValue) { mutableStateOf(0) }

    LaunchedEffect(selectedRowTopPx, viewportHeightPx) {
        val topPx = selectedRowTopPx
        if (!initialScrollDone && topPx != null && viewportHeightPx > 0) {
            val target = (topPx - viewportHeightPx / 3).coerceAtLeast(0)
            scrollState.scrollTo(target)
            initialScrollDone = true
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = colors.card,
        titleContentColor = colors.inkPrimary,
        textContentColor = colors.inkPrimary,
        title = { Text(text = title, style = RaavuType.cardTitle, color = colors.inkPrimary) },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 360.dp)
                    .onSizeChanged { size -> viewportHeightPx = size.height }
                    .verticalScroll(scrollState)
                    .testTag("settings_option_dialog_list")
            ) {
                for (opt in options) {
                    val isSelected = opt.value == selectedValue
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = 48.dp)
                            .then(
                                if (isSelected) {
                                    Modifier.onGloballyPositioned { coords ->
                                        if (!initialScrollDone && selectedRowTopPx == null) {
                                            selectedRowTopPx = coords.positionInParent().y.toInt()
                                        }
                                    }
                                } else {
                                    Modifier
                                }
                            )
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .clickable(role = Role.RadioButton) { onSelect(opt.value) }
                            .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.xs)
                            .semantics(mergeDescendants = true) {}
                            .testTag("option_${opt.value}"),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                    ) {
                        RadioButton(
                            selected = isSelected,
                            onClick = null,
                            colors = RadioButtonDefaults.colors(
                                selectedColor = colors.readinessInk,
                                unselectedColor = colors.inkSecondary
                            )
                        )
                        Text(
                            text = opt.label,
                            style = RaavuType.body,
                            color = colors.inkPrimary,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text(text = "Cancel", color = colors.inkSecondary)
            }
        }
    )
}

@Composable
private fun SettingsActionRow(
    title: String,
    symbol: String,
    enabled: Boolean,
    tag: String,
    onClick: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val tint = if (enabled) colors.inkPrimary else colors.inkSecondary.copy(alpha = 0.5f)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .clip(RoundedCornerShape(RaavuRadius.inner))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(vertical = RaavuSpace.xs)
            .semantics(mergeDescendants = true) {}
            .testTag(tag),
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
        verticalAlignment = Alignment.CenterVertically
    ) {
        RaavuSymbol(name = symbol, tint = tint, size = 18.dp)
        Text(
            text = title,
            style = RaavuType.body,
            color = tint,
            modifier = Modifier.weight(1f)
        )
    }
}

@Composable
private fun SettingsProblemLine(
    text: String,
    tag: String
) {
    val colors = LocalRaavuColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = RaavuSpace.xs)
            .semantics(mergeDescendants = true) {}
            .testTag(tag),
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
        verticalAlignment = Alignment.Top
    ) {
        RaavuSymbol(name = "exclamationmark.triangle", tint = colors.inkSecondary, size = 16.dp)
        Text(
            text = text,
            style = RaavuType.footnote,
            color = colors.inkSecondary,
            modifier = Modifier.weight(1f)
        )
    }
}

@Composable
private fun SettingsProgressLine(
    text: String,
    tag: String
) {
    val colors = LocalRaavuColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = RaavuSpace.xs)
            .testTag(tag),
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
        verticalAlignment = Alignment.CenterVertically
    ) {
        CircularProgressIndicator(
            modifier = Modifier.size(16.dp),
            strokeWidth = 2.dp,
            color = colors.inkSecondary
        )
        Text(
            text = text,
            style = RaavuType.body,
            color = colors.inkSecondary
        )
    }
}

@Composable
private fun RestoreSummaryBlock(
    result: RestoreResult,
    tag: String
) {
    val colors = LocalRaavuColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = RaavuSpace.xs)
            .semantics(mergeDescendants = true) {}
            .testTag(tag),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Text(
            text = result.title,
            style = RaavuType.footnote.copy(fontWeight = FontWeight.Medium),
            color = colors.inkSecondary
        )
        for (line in result.lines) {
            Text(
                text = line,
                style = RaavuType.footnote,
                color = colors.inkSecondary
            )
        }
    }
}
