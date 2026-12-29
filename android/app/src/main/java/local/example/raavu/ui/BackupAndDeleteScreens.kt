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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.SecureFlagPolicy
import local.example.raavu.backup.BackupCrypto
import local.example.raavu.engine.DeleteAllStatusInfo
import local.example.raavu.engine.SettingsBackupsSection
import local.example.raavu.engine.SettingsDeleteAllSection

/**
 * Password setup dialog for Android password-locked backups (key kind 2).
 *
 * Security hygiene (Issue #180):
 * - Uses `remember` (NEVER `rememberSaveable`), so passwords never enter `SavedStateHandle` or
 *   `onSaveInstanceState` Bundles.
 * - While open, `MainActivity` arms `FLAG_SECURE` so passwords cannot be screenshotted or shown
 *   in recent apps.
 * - Converts to `CharArray` on submit and clears in-memory fields immediately.
 */
@Composable
fun BackupPasswordCreateDialog(
    backups: SettingsBackupsSection,
    keyFileCorrupt: Boolean = false,
    busy: Boolean,
    errorText: String?,
    onConfirm: (CharArray) -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    var first by remember { mutableStateOf("") }
    var second by remember { mutableStateOf("") }
    var localError by remember { mutableStateOf<String?>(null) }
    val scrollState = rememberScrollState()

    val shownError = localError ?: errorText

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            securePolicy = SecureFlagPolicy.SecureOn
        ),
        containerColor = colors.card,
        titleContentColor = colors.inkPrimary,
        textContentColor = colors.inkSecondary,
        modifier = Modifier
            .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s)
            .widthIn(max = 520.dp)
            .fillMaxWidth()
            .testTag("backup_password_create_dialog"),
        title = {
            Text(
                text = backups.passwordCreateTitle,
                style = RaavuType.cardTitle,
                color = colors.inkPrimary
            )
        },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(scrollState),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
            ) {
                Text(
                    text = if (keyFileCorrupt) backups.passwordCreateCorruptBody else backups.passwordCreateBody,
                    style = RaavuType.body,
                    color = colors.inkSecondary,
                    modifier = Modifier.testTag("backup_password_create_body")
                )
                OutlinedTextField(
                    value = first,
                    onValueChange = {
                        first = it
                        localError = null
                    },
                    label = { Text(backups.passwordLabel) },
                    singleLine = true,
                    enabled = !busy,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(
                        autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Password
                    ),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedTextColor = colors.inkPrimary,
                        unfocusedTextColor = colors.inkPrimary,
                        focusedBorderColor = colors.inkPrimary,
                        unfocusedBorderColor = colors.inkSecondary.copy(alpha = 0.5f),
                        focusedLabelColor = colors.inkPrimary,
                        unfocusedLabelColor = colors.inkSecondary
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("backup_password_first_input")
                )
                OutlinedTextField(
                    value = second,
                    onValueChange = {
                        second = it
                        localError = null
                    },
                    label = { Text(backups.passwordConfirmLabel) },
                    singleLine = true,
                    enabled = !busy,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(
                        autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Password
                    ),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedTextColor = colors.inkPrimary,
                        unfocusedTextColor = colors.inkPrimary,
                        focusedBorderColor = colors.inkPrimary,
                        unfocusedBorderColor = colors.inkSecondary.copy(alpha = 0.5f),
                        focusedLabelColor = colors.inkPrimary,
                        unfocusedLabelColor = colors.inkSecondary
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("backup_password_second_input")
                )
                if (!shownError.isNullOrBlank()) {
                    Text(
                        text = shownError,
                        style = RaavuType.footnote,
                        color = colors.statusFairInk,
                        modifier = Modifier.testTag("backup_password_create_error")
                    )
                }
                if (busy) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                        modifier = Modifier.testTag("backup_password_create_working_row")
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.dp,
                            color = colors.inkSecondary
                        )
                        Text(
                            text = backups.savingLabel,
                            style = RaavuType.footnote,
                            color = colors.inkSecondary
                        )
                    }
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = !busy,
                onClick = {
                    val trimmedLen = first.trim().length
                    if (trimmedLen < BackupCrypto.MIN_PASSWORD_LENGTH) {
                        localError = backups.passwordTooShort
                        return@TextButton
                    }
                    if (first != second) {
                        localError = backups.passwordMismatch
                        return@TextButton
                    }
                    val chars = first.toCharArray()
                    first = ""
                    second = ""
                    onConfirm(chars)
                },
                modifier = Modifier.testTag("backup_password_create_confirm")
            ) {
                Text(
                    text = backups.passwordSaveButton,
                    style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.inkPrimary
                )
            }
        },
        dismissButton = {
            TextButton(
                enabled = !busy,
                onClick = {
                    first = ""
                    second = ""
                    onDismiss()
                },
                modifier = Modifier.testTag("backup_password_create_cancel")
            ) {
                Text(
                    text = backups.alertCancelLabel,
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
            }
        }
    )
}

/**
 * Shown when Android's keystore lost the wrapping key (`raavu.backup.wrap.v1`): asks for the
 * backup password once to re-wrap under a fresh keystore key, or lets the user set a new password
 * for future backups. Uses `remember` only (never saved to Bundles).
 */
@Composable
fun BackupPasswordReenterDialog(
    backups: SettingsBackupsSection,
    busy: Boolean,
    errorText: String?,
    onConfirm: (CharArray) -> Unit,
    onChooseNewPassword: () -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    var password by remember { mutableStateOf("") }
    val scrollState = rememberScrollState()

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            securePolicy = SecureFlagPolicy.SecureOn
        ),
        containerColor = colors.card,
        titleContentColor = colors.inkPrimary,
        textContentColor = colors.inkSecondary,
        modifier = Modifier
            .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s)
            .widthIn(max = 520.dp)
            .fillMaxWidth()
            .testTag("backup_password_reenter_dialog"),
        title = {
            Text(
                text = backups.passwordReenterTitle,
                style = RaavuType.cardTitle,
                color = colors.inkPrimary
            )
        },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(scrollState),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
            ) {
                Text(
                    text = backups.passwordReenterBody,
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    label = { Text(backups.passwordLabel) },
                    singleLine = true,
                    enabled = !busy,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(
                        autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Password
                    ),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedTextColor = colors.inkPrimary,
                        unfocusedTextColor = colors.inkPrimary,
                        focusedBorderColor = colors.inkPrimary,
                        unfocusedBorderColor = colors.inkSecondary.copy(alpha = 0.5f),
                        focusedLabelColor = colors.inkPrimary,
                        unfocusedLabelColor = colors.inkSecondary
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("backup_password_reenter_input")
                )
                if (!errorText.isNullOrBlank()) {
                    Text(
                        text = errorText,
                        style = RaavuType.footnote,
                        color = colors.statusFairInk,
                        modifier = Modifier.testTag("backup_password_reenter_error")
                    )
                }
                TextButton(
                    enabled = !busy,
                    onClick = {
                        password = ""
                        onChooseNewPassword()
                    },
                    contentPadding = PaddingValues(horizontal = 0.dp, vertical = 4.dp),
                    modifier = Modifier.testTag("backup_password_choose_new_button")
                ) {
                    Text(
                        text = backups.passwordUseNewButton,
                        style = RaavuType.footnote.copy(fontWeight = FontWeight.Medium),
                        color = colors.inkSecondary
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = !busy && password.isNotEmpty(),
                onClick = {
                    val chars = password.toCharArray()
                    password = ""
                    onConfirm(chars)
                },
                modifier = Modifier.testTag("backup_password_reenter_confirm")
            ) {
                Text(
                    text = backups.passwordReenterButton,
                    style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.inkPrimary
                )
            }
        },
        dismissButton = {
            TextButton(
                enabled = !busy,
                onClick = {
                    password = ""
                    onDismiss()
                },
                modifier = Modifier.testTag("backup_password_reenter_cancel")
            ) {
                Text(
                    text = backups.alertCancelLabel,
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
            }
        }
    )
}

/**
 * Password prompt shown when inspecting a chosen restore file reveals a password-locked backup
 * (key kind 2). Uses `remember` only (never saved to Bundles); `FLAG_SECURE` armed while open.
 */
@Composable
fun RestorePasswordDialog(
    backups: SettingsBackupsSection,
    busy: Boolean,
    errorText: String?,
    onConfirm: (CharArray) -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    var password by remember { mutableStateOf("") }
    val scrollState = rememberScrollState()

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            securePolicy = SecureFlagPolicy.SecureOn
        ),
        containerColor = colors.card,
        titleContentColor = colors.inkPrimary,
        textContentColor = colors.inkSecondary,
        modifier = Modifier
            .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s)
            .widthIn(max = 520.dp)
            .fillMaxWidth()
            .testTag("restore_password_dialog"),
        title = {
            Text(
                text = backups.restorePasswordTitle,
                style = RaavuType.cardTitle,
                color = colors.inkPrimary
            )
        },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(scrollState),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
            ) {
                Text(
                    text = backups.restorePasswordBody,
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    label = { Text(backups.passwordLabel) },
                    singleLine = true,
                    enabled = !busy,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(
                        autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Password
                    ),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedTextColor = colors.inkPrimary,
                        unfocusedTextColor = colors.inkPrimary,
                        focusedBorderColor = colors.inkPrimary,
                        unfocusedBorderColor = colors.inkSecondary.copy(alpha = 0.5f),
                        focusedLabelColor = colors.inkPrimary,
                        unfocusedLabelColor = colors.inkSecondary
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("restore_password_input")
                )
                if (!errorText.isNullOrBlank()) {
                    Text(
                        text = errorText,
                        style = RaavuType.footnote,
                        color = colors.statusFairInk,
                        modifier = Modifier.testTag("restore_password_error")
                    )
                }
                if (busy) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                        modifier = Modifier.testTag("restore_password_working_row")
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.dp,
                            color = colors.inkSecondary
                        )
                        Text(
                            text = backups.restoreWorkingLabel,
                            style = RaavuType.footnote,
                            color = colors.inkSecondary
                        )
                    }
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = !busy && password.isNotEmpty(),
                onClick = {
                    val chars = password.toCharArray()
                    password = ""
                    onConfirm(chars)
                },
                modifier = Modifier.testTag("restore_password_confirm")
            ) {
                Text(
                    text = backups.restorePasswordButton,
                    style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.inkPrimary
                )
            }
        },
        dismissButton = {
            TextButton(
                enabled = !busy,
                onClick = {
                    password = ""
                    onDismiss()
                },
                modifier = Modifier.testTag("restore_password_cancel")
            ) {
                Text(
                    text = backups.restoreConfirmCancelLabel,
                    style = RaavuType.body,
                    color = colors.inkSecondary
                )
            }
        }
    )
}

/**
 * Ring tab > Settings > Delete all my data (Promise D8), mirroring `DeleteAllPage.swift` with
 * Android-accurate wording and 200% text-scale layout.
 */
@Composable
fun DeleteAllPage(
    section: SettingsDeleteAllSection,
    status: DeleteAllStatusInfo?,
    isDeviceSecure: Boolean,
    onStartDelete: () -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier
) {
    val blocksWork = status?.blocksWork == true
    BackHandler(enabled = !blocksWork, onBack = onBack)

    val colors = LocalRaavuColors.current
    val scrollState = rememberScrollState()
    var confirming by rememberSaveable { mutableStateOf(false) }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            .testTag("delete_all_page"),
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
                if (!blocksWork) {
                    Row(
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .clickable(role = Role.Button, onClick = onBack)
                            .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.s)
                            .testTag("delete_all_back_button"),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        RaavuSymbol(name = "chevron.left", tint = colors.inkPrimary, size = 16.dp)
                        Text(text = "Settings", style = RaavuType.body, color = colors.inkPrimary)
                    }
                }
                Text(
                    text = section.title,
                    style = RaavuType.moduleTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier
                        .weight(1f)
                        .semantics { heading() }
                        .testTag("delete_all_header_title")
                )
            }
            RaavuHairline()

            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(scrollState)
                    .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.l)
                    .testTag("delete_all_scroll"),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)
            ) {
                DashCard {
                    Text(
                        text = section.intro,
                        style = RaavuType.body,
                        color = colors.inkPrimary
                    )
                }

                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                    Text(
                        text = section.staysHeader.uppercase(),
                        style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkSecondary,
                        modifier = Modifier
                            .padding(horizontal = 4.dp)
                            .semantics { heading() }
                    )
                    DashCard {
                        section.stays.forEachIndexed { idx, line ->
                            if (idx > 0) RaavuHairline()
                            Text(
                                text = line,
                                style = RaavuType.body,
                                color = colors.inkPrimary
                            )
                        }
                    }
                }

                DashCard {
                    OutlinedButton(
                        enabled = !blocksWork,
                        onClick = { confirming = true },
                        colors = ButtonDefaults.outlinedButtonColors(
                            contentColor = colors.statusFairInk
                        ),
                        border = BorderStroke(1.dp, colors.statusFair.copy(alpha = 0.65f)),
                        contentPadding = PaddingValues(horizontal = RaavuSpace.xl, vertical = 12.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = 48.dp)
                            .testTag("delete_all_start_button")
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                        ) {
                            Text(
                                text = if (blocksWork) section.workingLabel else section.buttonLabel,
                                style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                                textAlign = TextAlign.Center
                            )
                            if (blocksWork) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(18.dp),
                                    strokeWidth = 2.dp,
                                    color = colors.statusFairInk
                                )
                            }
                        }
                    }

                    if (!isDeviceSecure) {
                        Text(
                            text = section.noScreenLockNote,
                            style = RaavuType.footnote,
                            color = colors.inkSecondary,
                            modifier = Modifier.testTag("delete_all_no_lock_note")
                        )
                    }

                    val msg = status?.message
                    if (!msg.isNullOrBlank()) {
                        Row(
                            verticalAlignment = Alignment.Top,
                            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                            modifier = Modifier
                                .semantics(mergeDescendants = true) {}
                                .testTag("delete_all_message")
                        ) {
                            RaavuSymbol(
                                name = "exclamationmark.triangle",
                                tint = colors.statusFair,
                                size = 18.dp
                            )
                            Text(
                                text = msg,
                                style = RaavuType.body,
                                color = colors.statusFairInk
                            )
                        }
                    }
                }

                Spacer(modifier = Modifier.height(RaavuSpace.l))
            }
        }
    }

    if (confirming) {
        val confirmBody = if (isDeviceSecure) {
            section.confirmMessage
        } else {
            "${section.confirmMessage}\n\n${section.noScreenLockNote}"
        }
        val dialogScroll = rememberScrollState()
        AlertDialog(
            onDismissRequest = { confirming = false },
            properties = DialogProperties(usePlatformDefaultWidth = false),
            containerColor = colors.card,
            titleContentColor = colors.inkPrimary,
            textContentColor = colors.inkSecondary,
            modifier = Modifier
                .padding(horizontal = RaavuSpace.l, vertical = RaavuSpace.s)
                .widthIn(max = 520.dp)
                .fillMaxWidth()
                .testTag("delete_all_confirm_dialog"),
            title = {
                Text(
                    text = section.confirmTitle,
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary
                )
            },
            text = {
                Column(modifier = Modifier.verticalScroll(dialogScroll)) {
                    Text(
                        text = confirmBody,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirming = false
                        onStartDelete()
                    },
                    modifier = Modifier.testTag("delete_all_confirm_button")
                ) {
                    Text(
                        text = section.confirmButtonLabel,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.statusFairInk
                    )
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { confirming = false },
                    modifier = Modifier.testTag("delete_all_cancel_button")
                ) {
                    Text(
                        text = section.cancelLabel,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
            }
        )
    }
}

/**
 * Full-screen blocking view rendered in place of the entire app whenever shared
 * `DeleteAllFlow.state.hidesApp` is true (`finishing`, `erasing`, `close_raavu`, `failed`,
 * `unknown`). Draws zero tabs, zero readings, and automatically retries `finishing` / `unknown`
 * once on screen.
 */
@Composable
fun DeleteAllBlockingScreen(
    status: DeleteAllStatusInfo,
    isResumed: Boolean,
    onRetry: () -> Unit,
    onCloseApp: () -> Unit = {},
    modifier: Modifier = Modifier
) {
    // Intercept back press so the person cannot back out into uninitialized/erased app screens.
    BackHandler(enabled = true) {}

    LaunchedEffect(status.state, isResumed) {
        if (isResumed && (status.state == "finishing" || status.state == "unknown")) {
            onRetry()
        }
    }

    val colors = LocalRaavuColors.current
    val scrollState = rememberScrollState()

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.page)
            .statusBarsPadding()
            .navigationBarsPadding()
            .testTag("delete_all_blocking_screen"),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = RaavuSpace.maxPageWidth)
                .fillMaxSize()
                .verticalScroll(scrollState)
                .padding(horizontal = RaavuSpace.xl, vertical = RaavuSpace.xxl),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
        ) {
            Text(
                text = status.title,
                style = RaavuType.cardTitle,
                color = colors.inkPrimary,
                modifier = Modifier
                    .semantics { heading() }
                    .testTag("delete_all_blocking_title")
            )
            if (status.body.isNotBlank()) {
                Text(
                    text = status.body,
                    style = RaavuType.body,
                    color = colors.inkPrimary,
                    modifier = Modifier.testTag("delete_all_blocking_body")
                )
            }
            if (status.state == "finishing" || status.state == "erasing") {
                CircularProgressIndicator(
                    modifier = Modifier.size(28.dp),
                    strokeWidth = 2.5.dp,
                    color = colors.inkSecondary
                )
            }
            if (status.state == "close_raavu") {
                OutlinedButton(
                    onClick = onCloseApp,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.inkPrimary),
                    border = BorderStroke(1.dp, colors.inkSecondary.copy(alpha = 0.45f)),
                    contentPadding = PaddingValues(horizontal = RaavuSpace.xl, vertical = 12.dp),
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("delete_all_close_button")
                ) {
                    Text(
                        text = status.closeLabel,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold)
                    )
                }
            }
            if (status.state == "failed" || status.state == "unknown") {
                OutlinedButton(
                    onClick = onRetry,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.inkPrimary),
                    border = BorderStroke(1.dp, colors.inkSecondary.copy(alpha = 0.45f)),
                    contentPadding = PaddingValues(horizontal = RaavuSpace.xl, vertical = 12.dp),
                    modifier = Modifier
                        .defaultMinSize(minHeight = 48.dp)
                        .testTag("delete_all_retry_button")
                ) {
                    Text(
                        text = status.tryAgainLabel,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold)
                    )
                }
            }
        }
    }
}
