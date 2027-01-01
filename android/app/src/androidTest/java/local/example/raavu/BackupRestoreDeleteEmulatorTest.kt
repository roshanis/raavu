package local.example.raavu

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Message
import android.os.Messenger
import android.os.ParcelFileDescriptor
import android.view.WindowManager
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import local.example.raavu.backup.BackupAndRestoreHost
import local.example.raavu.backup.BackupCrypto
import local.example.raavu.backup.BackupFolderCallbacks
import local.example.raavu.backup.BackupKeyStore
import local.example.raavu.backup.DeleteAllHost
import local.example.raavu.backup.DeviceLockPrompt
import local.example.raavu.backup.JcaBackupSealerCallbacks
import local.example.raavu.backup.LocalDirBackupFolderBridge
import local.example.raavu.backup.LockConfirmOutcome
import local.example.raavu.backup.SafBackupFolderBridge
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.DebugNativeEngine
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.ProcessRestartProbeService
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.engine.resetPretendRing
import local.example.raavu.engine.seedSampleDatabase
import local.example.raavu.engine.setPretendRingMode
import local.example.raavu.ui.SettingsPersistence
import local.example.raavu.ui.SleepTimesPersistence
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.KeyStore
import java.util.Calendar
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * End-to-end Android 16 emulator tests for Part 4b ("Your data"):
 * 1. Choosing a backup folder, creating a backup password (twice, min length, mismatch, FLAG_SECURE),
 *    writing a real 600,000-round PBKDF2 + AES-256-GCM key-kind-2 backup with D3 read-back,
 *    skipping unchanged same-day backups, recovering cleanly when Android Keystore loses its
 *    wrapping key, and stopping backups without deleting files in the chosen folder.
 * 2. Restoring from a backup file: screen-lock cancel guard, unsecured-phone warning note, wrong
 *    password, tampered ciphertext, iPhone key-kind-1 rejection, newer-version rejection,
 *    out-of-bounds PBKDF2 rounds rejection, non-backup file rejection, successful restore, and
 *    idempotent re-import ("already here").
 * 3. Moving to a new phone: back up synthetic history, wipe every app file and Keystore key to a
 *    clean fresh-install state, go through Setup without a ring, restore the backup, verify Today
 *    and Trends show the restored scores/readings and the Ring tab still requires choosing a ring.
 * 4. Delete all my data (Promise D8): UI screen with unsecured-phone note & cancelled screen-lock
 *    guard, PLUS genuine multi-process OS kills (`Process.killProcess`) and fresh-PID restarts via
 *    `ProcessRestartProbeService` after EVERY erase step (`mark_set`, `ring_data_deleted`,
 *    `settings_deleted`, `platform_deleted`, `close_raavu`), verifying `DataGate` refuses data
 *    access while finishing, all app files & temp copies & BOTH Keystore aliases are removed,
 *    fresh Setup appears, and backups in the chosen folder still open with their password.
 * 5. 200% font scale readability on Settings (`Units`, `Your backups`, `Delete all my data`) and
 *    `DeleteAllPage` on the small 320x640 screen.
 */
@RunWith(AndroidJUnit4::class)
class BackupRestoreDeleteEmulatorTest {
    companion object {
        private const val SAMPLE_DAY = "2026-11-16"
        private const val TIME_ZONE_CHICAGO = "America/Chicago"
        // Made-up synthetic passwords used strictly inside emulator tests.
        private const val MADE_UP_PASS_BACKUP = "synthetic-4b-backup-pass"
        private const val MADE_UP_PASS_RESTORE = "synthetic-4b-restore-pass"
        private const val MADE_UP_PASS_NEW_PHONE = "synthetic-4b-newphone-pass"
    }

    @get:Rule
    val composeRule = createEmptyComposeRule()

    private val tempArtifacts = mutableListOf<File>()
    private var initialFontScale: String? = null

    @Before
    fun setUp() {
        TodayTestOverrides.reset()
        SettingsPersistence.resetForTest()
        SleepTimesPersistence.resetForTest()
        BackupAndRestoreHost.resetForTest()
        initialFontScale = readCurrentFontScale()
        runShellCommand("wm dismiss-keyguard")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupAllFilesAndKeys(context)
        awaitMinuteHeadroom()
    }

    @After
    fun tearDown() {
        TodayTestOverrides.reset()
        initialFontScale?.let { restoreFontScale(it) }
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupAllFilesAndKeys(context)
        tempArtifacts.forEach { it.deleteRecursively() }
        tempArtifacts.clear()
    }

    private fun awaitMinuteHeadroom(minSecondsLeft: Int = 20) {
        val minRemainingMs = minSecondsLeft * 1000L
        val postTickSettleMs = 2_000L
        while (true) {
            val msInMinute = Math.floorMod(System.currentTimeMillis(), 60_000L)
            val remainingMs = 60_000L - msInMinute
            if (msInMinute >= postTickSettleMs && remainingMs >= minRemainingMs) {
                return
            }
            val waitMs = if (remainingMs < minRemainingMs) {
                remainingMs + postTickSettleMs
            } else {
                postTickSettleMs - msInMinute
            }
            Thread.sleep(waitMs.coerceIn(50L, 500L))
        }
    }

    private fun cleanupAllFilesAndKeys(context: Context) {
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        listOf(
            syncDb,
            File("${syncDb.absolutePath}-wal"),
            File("${syncDb.absolutePath}-shm"),
            File(context.filesDir, "ring.db"),
            File(context.filesDir, "ring.db-wal"),
            File(context.filesDir, "ring.db-shm"),
            File(context.filesDir, "raavu-sync-state.json"),
            File(context.filesDir, "raavu-settings.json"),
            File(context.filesDir, "raavu-privacy-on"),
            File(context.filesDir, "raavu-backups.json"),
            File(context.filesDir, "raavu-backup-key.json"),
            File(context.filesDir, "sleep-times.json"),
            File(context.filesDir, "score-revisions.json"),
            File(context.filesDir, "delete-all-confirmed")
        ).forEach { it.deleteRecursively() }
        context.filesDir.listFiles { _, name ->
            name.startsWith("raavu-settings.json.") ||
                name.startsWith("sample-") ||
                name.startsWith("probe-del-")
        }?.forEach { it.deleteRecursively() }
        context.cacheDir.listFiles { _, name ->
            name.startsWith("phone-backup-") ||
                name.startsWith("phone-restore-") ||
                name.startsWith("ring-import-gz-")
        }?.forEach { it.deleteRecursively() }
        try {
            BackupKeyStore().deleteForErase(context.filesDir)
            AndroidKeyStoreIdentity().deleteForErase()
        } catch (_: Throwable) {
        }
        // Ensure native library is loaded, then reset process-level DeleteAllFlow / DataGate state in DEBUG tests.
        NativeEngine.configureTempDirectory(context.cacheDir, overwrite = true)
        RaavuSyncHost.engineClient.engineInfo()
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            DebugNativeEngine.nativeResetDeleteAllForTests()
        }
        DeleteAllHost.clearCachedStatusForTest()
        RaavuSyncHost.resetAndReconfigure(context)
        RaavuSyncHost.engineClient.setPretendRingMode(enabled = false, fastPace = false)
        RaavuSyncHost.engineClient.resetPretendRing()
        SettingsPersistence.resetForTest()
        SleepTimesPersistence.resetForTest()
        BackupAndRestoreHost.resetForTest()
    }

    private fun seedRealSyncDatabase(context: Context, throughDay: String = SAMPLE_DAY): File {
        val tmpSample = File(context.filesDir, "sample-seed-4b-${UUID.randomUUID()}.db")
        val seeded = RaavuSyncHost.engineClient.seedSampleDatabase(tmpSample.absolutePath, throughDay)
        assertTrue("Failed to seed synthetic DB: $seeded", seeded is EngineResult.Success)
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        syncDb.delete()
        File("${syncDb.absolutePath}-wal").delete()
        File("${syncDb.absolutePath}-shm").delete()
        assertTrue("Failed to move seeded DB to sync DB path", tmpSample.renameTo(syncDb))
        val reinit = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Failed to reconfigure sync host after seeding: $reinit", reinit is EngineResult.Success)
        return syncDb
    }

    private fun markSetupCompleteAndFeaturesSeen(context: Context) {
        val r1 = RaavuSyncHost.engineClient.updateSettings(
            context.filesDir.absolutePath,
            """{"action":"finish_setup"}"""
        )
        assertTrue("Expected finish_setup to succeed: $r1", r1 is EngineResult.Success)
        val r2 = RaavuSyncHost.engineClient.updateSettings(
            context.filesDir.absolutePath,
            """{"action":"note_features_seen"}"""
        )
        assertTrue("Expected note_features_seen to succeed: $r2", r2 is EngineResult.Success)
    }

    private fun newExternalTempDir(context: Context, prefix: String): File {
        val dir = File(context.cacheDir, "$prefix-${UUID.randomUUID()}").apply { mkdirs() }
        tempArtifacts.add(dir)
        return dir
    }

    private fun unixSeconds(year: Int, month: Int, day: Int, hour: Int, minute: Int, tzId: String): Long {
        val cal = Calendar.getInstance(TimeZone.getTimeZone(tzId))
        cal.set(year, month - 1, day, hour, minute, 0)
        cal.set(Calendar.MILLISECOND, 0)
        return cal.timeInMillis / 1000L
    }

    private fun runShellCommand(command: String): String {
        val pfd: ParcelFileDescriptor =
            InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)
        return ParcelFileDescriptor.AutoCloseInputStream(pfd).bufferedReader().use { it.readText() }
    }

    private fun readCurrentFontScale(): String =
        runShellCommand("settings get system font_scale").trim().ifBlank { "1.0" }

    private fun restoreFontScale(scale: String) {
        val clean = scale.toFloatOrNull()?.let { scale } ?: "1.0"
        runShellCommand("settings put system font_scale $clean")
        val target = clean.toFloatOrNull() ?: 1.0f
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val deadline = System.currentTimeMillis() + 5_000L
        while (System.currentTimeMillis() < deadline) {
            if (kotlin.math.abs(context.resources.configuration.fontScale - target) < 0.15f) return
            Thread.sleep(30L)
        }
    }

    private fun isActivityFlagSecureSet(scenario: ActivityScenario<MainActivity>): Boolean {
        var secure = false
        scenario.onActivity { activity ->
            secure = (activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
        }
        return secure
    }

    private fun openSettingsFromMainTabs() {
        composeRule.waitUntil(15_000L) {
            composeRule.onAllNodesWithTag("tab_ring").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("tab_ring").performClick()
        composeRule.waitUntil(10_000L) {
            composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("ring_settings_button").performClick()
        composeRule.waitUntil(10_000L) {
            composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
        }
    }

    private fun buildSyntheticLockedHeaderFile(
        file: File,
        version: Int = 1,
        keyKind: Int = 2,
        rounds: Int = BackupCrypto.DEFAULT_PBKDF2_ROUNDS
    ) {
        val header = ByteBuffer.allocate(34 + 28).order(ByteOrder.BIG_ENDIAN)
        header.put(byteArrayOf('R'.code.toByte(), 'R'.code.toByte(), 'B'.code.toByte(), 'K'.code.toByte()))
        header.put(version.toByte())
        header.put(keyKind.toByte())
        header.put(ByteArray(8) { 0x11 }) // keyId
        header.put(ByteArray(16) { 0x22 }) // salt
        header.putInt(rounds)
        header.put(ByteArray(28) { 0x33 }) // dummy nonce + tag
        file.writeBytes(header.array())
    }

    @Test
    fun backupFlowKeystoreRecoveryAndStopBackups() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val backupDir = newExternalTempDir(context, "ext-backup-test")
        seedRealSyncDatabase(context, SAMPLE_DAY)
        markSetupCompleteAndFeaturesSeen(context)

        val noonUnix = unixSeconds(2026, 11, 16, 12, 0, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { noonUnix }
        TodayTestOverrides.use24HourClockOverride = true
        TodayTestOverrides.allowLocalBackupFileUris = true
        TodayTestOverrides.pickedBackupFolderUriOverride = { Uri.fromFile(backupDir) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            openSettingsFromMainTabs()

            // Tap Choose a folder -> info alert mentions MB size, no password recovery, and no uploads.
            composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            val inAlert = hasAnyAncestor(hasTestTag("backup_folder_alert_dialog"))
            composeRule.onNode(hasText("MB", substring = true) and inAlert).assertExists()
            composeRule.onNode(hasText("Nobody can recover that password", substring = true) and inAlert).assertExists()
            composeRule.onNode(
                hasText(
                    "Raavu doesn't upload the copies. To be ready for a lost or broken phone, copy all the files in the folder to a computer or another safe place yourself, and keep every backup password you used for them.",
                    substring = true
                ) and inAlert
            ).assertExists()
            assertTrue(
                "backupAlertMessage must not mention online drives",
                composeRule.onAllNodes(hasText("online drive", substring = true) and inAlert).fetchSemanticsNodes().isEmpty()
            )

            // Confirm alert -> folder picker override returns backupDir -> password creation opens.
            composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "FLAG_SECURE must be set on Activity Window while password creation dialog is open",
                isActivityFlagSecureSet(scenario)
            )

            // Short password rejected.
            composeRule.onNodeWithTag("backup_password_first_input").performTextInput("short")
            composeRule.onNodeWithTag("backup_password_second_input").performTextInput("short")
            composeRule.onNodeWithTag("backup_password_create_confirm").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("backup_password_create_error").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_password_create_error")
                .assertTextContains("at least 8 characters", substring = true)

            // Mismatched passwords rejected.
            composeRule.onNodeWithTag("backup_password_first_input").performTextClearance()
            composeRule.onNodeWithTag("backup_password_second_input").performTextClearance()
            composeRule.onNodeWithTag("backup_password_first_input").performTextInput(MADE_UP_PASS_BACKUP)
            composeRule.onNodeWithTag("backup_password_second_input").performTextInput("mismatch-pass-4b")
            composeRule.onNodeWithTag("backup_password_create_confirm").performClick()
            composeRule.onNodeWithTag("backup_password_create_error")
                .assertTextContains("don't match", substring = true)

            // Enter matching made-up password twice -> real 600,000-round PBKDF2 + AES-GCM + D3 backup runs.
            composeRule.onNodeWithTag("backup_password_second_input").performTextClearance()
            composeRule.onNodeWithTag("backup_password_second_input").performTextInput(MADE_UP_PASS_BACKUP)
            composeRule.onNodeWithTag("backup_password_create_confirm").performClick()

            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                    backupDir.listFiles()?.any { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") } == true
            }
            assertFalse(
                "FLAG_SECURE should clear after password dialog closes when Privacy mode is off",
                isActivityFlagSecureSet(scenario)
            )
            assertTrue(
                "Expected no backup problem after first backup",
                composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty()
            )
            composeRule.onNodeWithTag("backup_folder_row").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("backup_last_row").performScrollTo()
                .assertTextContains("Today", substring = true)

            // Inspect written locked backup header on disk: magic "RRBK", version 1, key kind 2, rounds 600,000.
            val writtenFile = backupDir.listFiles()
                ?.firstOrNull { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") }
            assertNotNull("Expected ring-phone-*.db.gz in backup folder", writtenFile)
            val bytes = writtenFile!!.readBytes()
            assertTrue("Expected locked backup > 34 bytes, got ${bytes.size}", bytes.size > 64)
            assertEquals("RRBK", String(bytes.copyOfRange(0, 4), Charsets.US_ASCII))
            assertEquals(1, bytes[4].toInt() and 0xFF)
            assertEquals(2, bytes[5].toInt() and 0xFF)
            val rounds = ByteBuffer.wrap(bytes, 30, 4).order(ByteOrder.BIG_ENDIAN).int
            assertEquals(BackupCrypto.DEFAULT_PBKDF2_ROUNDS, rounds)

            // Verify D5 temp cleanup: no phone-backup-* directory left behind in cacheDir.
            val leftoverTemps = context.cacheDir.listFiles { _, name ->
                name.startsWith("phone-backup-") || name.startsWith("phone-restore-")
            }?.toList() ?: emptyList()
            assertTrue("Expected zero leftover temp backup dirs, found $leftoverTemps", leftoverTemps.isEmpty())

            // Tap Back up now again -> unchanged DB skips cleanly with no error.
            composeRule.onNodeWithTag("backup_now_button").performScrollTo().assertIsEnabled().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_now_button").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty())

            // Simulate Android Keystore losing the wrapping key -> Back up now asks to re-enter password!
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            assertTrue(ks.containsAlias(BackupKeyStore.DEFAULT_KEY_ALIAS))
            ks.deleteEntry(BackupKeyStore.DEFAULT_KEY_ALIAS)
            assertFalse(ks.containsAlias(BackupKeyStore.DEFAULT_KEY_ALIAS))

            composeRule.onNodeWithTag("backup_now_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("backup_password_reenter_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "FLAG_SECURE must be set while password re-entry dialog is open",
                isActivityFlagSecureSet(scenario)
            )

            // Wrong password rejected with clear message.
            composeRule.onNodeWithTag("backup_password_reenter_input").performTextInput("wrong-reentry-pass")
            composeRule.onNodeWithTag("backup_password_reenter_confirm").performClick()
            composeRule.waitUntil(25_000L) {
                composeRule.onAllNodesWithTag("backup_password_reenter_error").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_password_reenter_error")
                .assertTextContains("doesn't match", substring = true)

            // Correct password re-wraps under a fresh Keystore key and completes backup!
            composeRule.onNodeWithTag("backup_password_reenter_input").performTextClearance()
            composeRule.onNodeWithTag("backup_password_reenter_input").performTextInput(MADE_UP_PASS_BACKUP)
            composeRule.onNodeWithTag("backup_password_reenter_confirm").performClick()
            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("backup_password_reenter_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty()
            }
            val ksAfter = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            assertTrue("Keystore wrapping key must be recreated after password re-entry",
                ksAfter.containsAlias(BackupKeyStore.DEFAULT_KEY_ALIAS))
            assertTrue(composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty())

            // Stop backups -> forgets folder, leaves backup file untouched on disk!
            composeRule.onNodeWithTag("backup_stop_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("backup_stop_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_stop_confirm_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("backup_choose_folder_button").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("Stop backups must NEVER delete backup files in the chosen folder", writtenFile.isFile)
        }
    }

    @Test
    fun restoreFlowLockGuardsAndErrorCases() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val backupDir = newExternalTempDir(context, "ext-restore-cases")

        // Create one real password-locked backup from a synthetic DB, then clear the phone's DB.
        val seededDb = seedRealSyncDatabase(context, SAMPLE_DAY)
        val passChars = MADE_UP_PASS_RESTORE.toCharArray()
        val unwrapped = try {
            BackupKeyStore().setNewPassword(context.filesDir, passChars)
        } finally {
            passChars.fill('\u0000')
        }
        val bridge = LocalDirBackupFolderBridge(backupDir)
        val checked = RaavuSyncHost.engineClient.checkBackupFolder(
            context.filesDir.absolutePath, seededDb.absolutePath,
            "file://${backupDir.absolutePath}", "Backups", TIME_ZONE_CHICAGO, bridge
        )
        assertTrue("checkBackupFolder failed: $checked", checked is EngineResult.Success && checked.data.accepted)
        val backed = unwrapped.use { k ->
            RaavuSyncHost.engineClient.runBackup(
                context.filesDir.absolutePath, seededDb.absolutePath,
                "file://${backupDir.absolutePath}", TIME_ZONE_CHICAGO, true, "en-US",
                k.key, k.salt, k.rounds, bridge, JcaBackupSealerCallbacks()
            )
        }
        assertTrue("runBackup failed: $backed", backed is EngineResult.Success && backed.data.saved)
        val validBackup = backupDir.listFiles()!!
            .first { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") }

        // Craft every error fixture alongside validBackup.
        val tamperedBackup = File(backupDir, "ring-phone-2026-11-15-tampered.db.gz").apply {
            val raw = validBackup.readBytes()
            raw[raw.size - 1] = (raw[raw.size - 1].toInt() xor 0xFF).toByte()
            writeBytes(raw)
        }
        val iphoneKey1File = File(backupDir, "ring-phone-2026-11-14-iphone.db.gz").apply {
            buildSyntheticLockedHeaderFile(this, version = 1, keyKind = 1, rounds = 0)
        }
        val newerVersionFile = File(backupDir, "ring-phone-2026-11-13-newer.db.gz").apply {
            buildSyntheticLockedHeaderFile(this, version = 99, keyKind = 2, rounds = 600_000)
        }
        val hugeRoundsFile = File(backupDir, "ring-phone-2026-11-12-rounds.db.gz").apply {
            buildSyntheticLockedHeaderFile(this, version = 1, keyKind = 2, rounds = BackupCrypto.MAX_PBKDF2_ROUNDS + 1)
        }
        val plainTextFile = File(backupDir, "not-a-backup.txt").apply {
            writeText("hello plain text, definitely not a ring backup")
        }

        // Wipe phone's DB and backup config so Restore runs into an empty phone.
        cleanupAllFilesAndKeys(context)
        markSetupCompleteAndFeaturesSeen(context)

        val noonUnix = unixSeconds(2026, 11, 16, 12, 0, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { noonUnix }
        TodayTestOverrides.use24HourClockOverride = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            openSettingsFromMainTabs()

            fun startRestoreExpectingSummary(file: File, expectedSubstring: String) {
                TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(file) }
                composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                    .assertTextContains(expectedSubstring, substring = true)
            }

            // A. Cancelled screen lock changes nothing.
            val syncDb = SampleDataSupport.syncDatabaseFile(context)
            val beforeBytes = if (syncDb.isFile) syncDb.readBytes() else ByteArray(0)
            TodayTestOverrides.deviceSecureOverride = true
            TodayTestOverrides.deviceLockPromptOverride = { _, _ -> false }
            startRestoreExpectingSummary(validBackup, "Not confirmed, so nothing was changed.")
            val scoresAfterCancel = RaavuSyncHost.engineClient.dayScores(
                syncDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
            )
            assertTrue("Expected readable empty DB after cancelled lock: $scoresAfterCancel", scoresAfterCancel is EngineResult.Success)
            assertFalse("Cancelled lock must leave DB with zero readings", (scoresAfterCancel as EngineResult.Success).data.hasData)
            val afterBytes = if (syncDb.isFile) syncDb.readBytes() else ByteArray(0)
            assertTrue("Cancelled lock must not modify DB bytes", beforeBytes.contentEquals(afterBytes))

            // B. Phone without screen lock shows explicit note in confirm dialog, then rejects non-backup file.
            TodayTestOverrides.deviceSecureOverride = false
            TodayTestOverrides.deviceLockPromptOverride = null
            TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(plainTextFile) }
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("This phone has no screen lock set", substring = true).assertExists()
            composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                .assertTextContains("isn't a ring backup", substring = true)

            // C. iPhone key-kind-1 backup gets specific iPhone explanation.
            startRestoreExpectingSummary(
                iphoneKey1File,
                "That backup was locked on an iPhone with a key Android can't have. Nothing was changed."
            )

            // D. Newer backup format version rejected cleanly.
            startRestoreExpectingSummary(newerVersionFile, "newer version of the app")

            // E. Out-of-bounds PBKDF2 rounds (> 5,000,000) rejected immediately without hanging.
            startRestoreExpectingSummary(hugeRoundsFile, "didn't pass its check")

            // F. Tampered ciphertext rejected after password entry.
            TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(tamperedBackup) }
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("FLAG_SECURE must be set while restore password dialog is open", isActivityFlagSecureSet(scenario))
            composeRule.onNodeWithTag("restore_password_input").performTextInput(MADE_UP_PASS_RESTORE)
            composeRule.onNodeWithTag("restore_password_confirm").performClick()
            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                .assertTextContains("didn't pass its check", substring = true)

            // G. Valid backup: wrong password stays in dialog with error, right password restores!
            TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(validBackup) }
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_password_input").performTextInput("wrong-password-4b")
            composeRule.onNodeWithTag("restore_password_confirm").performClick()
            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("restore_password_error").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_password_error")
                .assertTextContains("That password didn't open the backup", substring = true)

            // Now enter the real made-up password -> restores rows cleanly!
            composeRule.onNodeWithTag("restore_password_input").performTextClearance()
            composeRule.onNodeWithTag("restore_password_input").performTextInput(MADE_UP_PASS_RESTORE)
            composeRule.onNodeWithTag("restore_password_confirm").performClick()
            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                .assertTextContains("from the backup.", substring = true)

            // H. Restoring the exact same valid backup a second time adds nothing ("already here").
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_password_input").performTextInput(MADE_UP_PASS_RESTORE)
            composeRule.onNodeWithTag("restore_password_confirm").performClick()
            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                .assertTextContains("already here", substring = true)
        }
    }

    @Test
    fun movingToNewPhoneBackupFreshInstallAndRestoreRequiresChoosingRingAgain() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val externalFolder = newExternalTempDir(context, "ext-new-phone-backup")

        // 1. Phone A: seed synthetic history and record exact scores, then write a locked backup.
        val oldDb = seedRealSyncDatabase(context, SAMPLE_DAY)
        val originalScores = (RaavuSyncHost.engineClient.dayScores(
            oldDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
        ) as EngineResult.Success).data
        assertTrue(originalScores.hasData)
        assertNotNull(originalScores.readiness)
        assertNotNull(originalScores.sleep)

        val passChars = MADE_UP_PASS_NEW_PHONE.toCharArray()
        val unwrapped = try {
            BackupKeyStore().setNewPassword(context.filesDir, passChars)
        } finally {
            passChars.fill('\u0000')
        }
        val bridge = LocalDirBackupFolderBridge(externalFolder)
        val checked = RaavuSyncHost.engineClient.checkBackupFolder(
            context.filesDir.absolutePath, oldDb.absolutePath,
            "file://${externalFolder.absolutePath}", "Backups", TIME_ZONE_CHICAGO, bridge
        )
        assertTrue("checkBackupFolder failed: $checked", checked is EngineResult.Success && checked.data.accepted)
        val backed = unwrapped.use { k ->
            RaavuSyncHost.engineClient.runBackup(
                context.filesDir.absolutePath, oldDb.absolutePath,
                "file://${externalFolder.absolutePath}", TIME_ZONE_CHICAGO, true, "en-US",
                k.key, k.salt, k.rounds, bridge, JcaBackupSealerCallbacks()
            )
        }
        assertTrue("runBackup failed: $backed", backed is EngineResult.Success && backed.data.saved)
        val backupFile = externalFolder.listFiles()!!
            .first { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") }

        // 2. Phone B (fresh install): wipe every app file and Keystore key completely!
        cleanupAllFilesAndKeys(context)

        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true
        TodayTestOverrides.deviceSecureOverride = true
        TodayTestOverrides.deviceLockPromptOverride = { _, _ -> true }
        TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(backupFile) }

        ActivityScenario.launch(MainActivity::class.java).use {
            // Fresh install starts on Setup ("Do you have a ring?").
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_no_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_example_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_example_continue").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_tour_screen").fetchSemanticsNodes().isNotEmpty()
            }
            for (nextPageLabel in listOf("2 of 4", "3 of 4", "4 of 4")) {
                composeRule.onNodeWithTag("setup_tour_next_button").performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithText(nextPageLabel, substring = true).fetchSemanticsNodes().isNotEmpty()
                }
            }
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_tour_open_without_ring_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_open_without_ring_button").performClick()

            // Go to Ring tab -> Settings -> Restore from backup.
            openSettingsFromMainTabs()
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_password_input").performTextInput(MADE_UP_PASS_NEW_PHONE)
            composeRule.onNodeWithTag("restore_password_confirm").performClick()
            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                .assertTextContains("from the backup.", substring = true)

            // Go back to Ring tab -> saved ring MUST NOT have been restored (ring must be chosen again!).
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_status_label").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_status_label").performScrollTo()
                .assertTextContains(context.getString(R.string.ring_none_chosen))

            // Switch to Today -> restored Readiness & Sleep scores match original Phone A exactly!
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo()
                .assertTextContains(originalScores.readiness.toString(), substring = true)
            composeRule.onNodeWithTag("hero_score_Sleep").performScrollTo()
                .assertTextContains(originalScores.sleep.toString(), substring = true)

            // Switch to Trends -> restored charts render (not empty state).
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("trends_scores_card").assertIsDisplayed()
        }
    }

    @Test
    fun deleteAllUiGuardsAndMultiProcessKillRestartAfterEveryStep() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val syncDb = seedRealSyncDatabase(context, SAMPLE_DAY)
        markSetupCompleteAndFeaturesSeen(context)

        val noonUnix = unixSeconds(2026, 11, 16, 12, 0, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { noonUnix }
        TodayTestOverrides.deviceSecureOverride = false
        TodayTestOverrides.deviceLockPromptOverride = { _, _ -> false }

        // Part A: UI DeleteAllPage shows unsecured-phone note and cancelled lock deletes nothing.
        ActivityScenario.launch(MainActivity::class.java).use {
            openSettingsFromMainTabs()
            composeRule.onNodeWithTag("setting_delete_all").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("delete_all_page").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("delete_all_no_lock_note").performScrollTo()
                .assertTextContains("This phone has no screen lock set", substring = true)
            composeRule.onNodeWithTag("delete_all_start_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("delete_all_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("delete_all_confirm_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("delete_all_message").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("delete_all_message").performScrollTo()
                .assertTextContains("Not confirmed, so nothing was deleted.", substring = true)
            assertTrue("Cancelled Delete All must leave ring DB intact", syncDb.isFile)
        }

        // Part B: Real OS process death (`Process.killProcess`) and fresh-PID restart after EVERY step!
        val steps = listOf(
            "mark_set",
            "ring_data_deleted",
            "settings_deleted",
            "platform_deleted",
            "close_raavu"
        )
        val replyThread = HandlerThread("delete-all-probe-reply").apply { start() }
        try {
            for (step in steps) {
                val probeStorage = File(context.filesDir, "probe-del-$step-${UUID.randomUUID()}").apply { mkdirs() }
                val probeBackup = newExternalTempDir(context, "ext-probe-del-$step")
                val probeDb = File(probeStorage, "ring.db")
                tempArtifacts.add(probeStorage)

                fun callProbe(command: Int, waitForDisconnect: Boolean): Bundle {
                    val bindLatch = CountDownLatch(1)
                    val disconnectLatch = CountDownLatch(1)
                    val messengerRef = AtomicReference<Messenger?>()
                    val conn = object : ServiceConnection {
                        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                            messengerRef.set(Messenger(service))
                            bindLatch.countDown()
                        }
                        override fun onServiceDisconnected(name: ComponentName?) {
                            disconnectLatch.countDown()
                        }
                    }
                    val intent = Intent(context, ProcessRestartProbeService::class.java)
                    assertTrue("Failed to bind probe for step=$step", context.bindService(intent, conn, Context.BIND_AUTO_CREATE))
                    assertTrue("Timed out binding probe for step=$step", bindLatch.await(15, TimeUnit.SECONDS))

                    val replyLatch = CountDownLatch(1)
                    val replyRef = AtomicReference<Bundle>()
                    val replyMessenger = Messenger(object : Handler(replyThread.looper) {
                        override fun handleMessage(msg: Message) {
                            replyRef.set(Bundle(msg.data))
                            replyLatch.countDown()
                        }
                    })
                    val req = Message.obtain(null, command).apply {
                        replyTo = replyMessenger
                        data = Bundle().apply {
                            putString(ProcessRestartProbeService.KEY_STORAGE_DIR, probeStorage.absolutePath)
                            putString(ProcessRestartProbeService.KEY_DB_PATH, probeDb.absolutePath)
                            putString(ProcessRestartProbeService.KEY_BACKUP_DIR, probeBackup.absolutePath)
                            putString(ProcessRestartProbeService.KEY_KILL_STEP, step)
                            putString(ProcessRestartProbeService.KEY_TIME_ZONE, TIME_ZONE_CHICAGO)
                            putString(ProcessRestartProbeService.KEY_BACKUP_PASSWORD, MADE_UP_PASS_BACKUP)
                        }
                    }
                    messengerRef.get()!!.send(req)
                    assertTrue("Timed out waiting probe reply for step=$step cmd=$command", replyLatch.await(45, TimeUnit.SECONDS))
                    if (waitForDisconnect) {
                        assertTrue(
                            "Expected :restart_probe OS process to die at step=$step",
                            disconnectLatch.await(15, TimeUnit.SECONDS)
                        )
                    }
                    try {
                        context.unbindService(conn)
                    } catch (_: Exception) {
                    }
                    return replyRef.get()!!
                }

                val killed = callProbe(ProcessRestartProbeService.MSG_DELETE_ALL_KILL_AT_STEP, waitForDisconnect = true)
                assertTrue(
                    "Kill-at-step=$step failed: ${killed.getString(ProcessRestartProbeService.KEY_ERROR)}",
                    killed.getBoolean(ProcessRestartProbeService.KEY_OK)
                )
                assertTrue("Expected delete-all-confirmed mark present at step=$step",
                    killed.getBoolean(ProcessRestartProbeService.KEY_MARK_PRESENT))
                val pid1 = killed.getInt(ProcessRestartProbeService.KEY_PID)

                val finished = callProbe(ProcessRestartProbeService.MSG_DELETE_ALL_FINISH_AFTER_RESTART, waitForDisconnect = false)
                assertTrue(
                    "Restart finish after step=$step failed: ${finished.getString(ProcessRestartProbeService.KEY_ERROR)}",
                    finished.getBoolean(ProcessRestartProbeService.KEY_OK)
                )
                val pid2 = finished.getInt(ProcessRestartProbeService.KEY_PID)
                assertNotEquals("Expected brand-new OS PID after kill at step=$step", pid1, pid2)
                assertTrue("DataGate must refuse DB/settings before retry finishes (step=$step)",
                    finished.getBoolean(ProcessRestartProbeService.KEY_BLOCKED_BEFORE_RETRY))
                assertTrue("Fresh Setup must appear after Delete All finishes (step=$step)",
                    finished.getBoolean(ProcessRestartProbeService.KEY_SETUP_SHOWN_AFTER_DELETE))
                assertTrue("Backup file in chosen folder must still open with password after Delete All (step=$step)",
                    finished.getBoolean(ProcessRestartProbeService.KEY_RESTORED_AFTER_DELETE))

                // Stop :restart_probe cleanly before next step so each step gets its own fresh process.
                callProbe(ProcessRestartProbeService.MSG_KILL_SELF, waitForDisconnect = true)
            }
        } finally {
            replyThread.quitSafely()
        }
    }

    @Test
    fun settingsBackupsAndDeleteAllReadableAt200PercentFontScale() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val backupDir = newExternalTempDir(context, "ext-200pct-backup")
        val seededDb = seedRealSyncDatabase(context, SAMPLE_DAY)
        markSetupCompleteAndFeaturesSeen(context)

        // Pre-configure a backup folder so all Your backups rows render on Settings.
        val bridge = LocalDirBackupFolderBridge(backupDir)
        val checked = RaavuSyncHost.engineClient.checkBackupFolder(
            context.filesDir.absolutePath, seededDb.absolutePath,
            "file://${backupDir.absolutePath}", "Raavu Backups", TIME_ZONE_CHICAGO, bridge
        )
        assertTrue("checkBackupFolder failed: $checked", checked is EngineResult.Success && checked.data.accepted)

        runShellCommand("settings put system font_scale 2.0")
        val deadline = System.currentTimeMillis() + 5_000L
        while (System.currentTimeMillis() < deadline &&
            kotlin.math.abs(context.resources.configuration.fontScale - 2.0f) >= 0.15f
        ) {
            Thread.sleep(30L)
        }

        val noonUnix = unixSeconds(2026, 11, 16, 12, 0, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { noonUnix }

        ActivityScenario.launch(MainActivity::class.java).use {
            openSettingsFromMainTabs()
            val rootWidth = composeRule.onNodeWithTag("settings_screen").getUnclippedBoundsInRoot().right

            for (tag in listOf(
                "setting_units",
                "backup_folder_row",
                "backup_last_row",
                "backup_now_button",
                "backup_choose_another_button",
                "backup_restore_button",
                "backup_stop_button",
                "setting_delete_all"
            )) {
                val bounds = composeRule.onNodeWithTag(tag).performScrollTo().assertIsDisplayed().getUnclippedBoundsInRoot()
                assertTrue("Expected $tag width > 0 at 200% scale", bounds.right > bounds.left)
                assertTrue("Expected $tag height > 0 at 200% scale", bounds.bottom > bounds.top)
                assertTrue("Expected $tag not clipped past root right ($bounds vs $rootWidth)", bounds.right <= rootWidth)
            }

            composeRule.onNodeWithTag("setting_delete_all").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("delete_all_page").fetchSemanticsNodes().isNotEmpty()
            }
            val delWidth = composeRule.onNodeWithTag("delete_all_page").getUnclippedBoundsInRoot().right
            val headerBounds = composeRule.onNodeWithTag("delete_all_header_title").assertIsDisplayed().getUnclippedBoundsInRoot()
            assertTrue("DeleteAll header clipped at 200% scale", headerBounds.right <= delWidth)
            val btnBounds = composeRule.onNodeWithTag("delete_all_start_button").performScrollTo()
                .assertIsDisplayed().assertIsEnabled().getUnclippedBoundsInRoot()
            assertTrue("DeleteAll button clipped at 200% scale", btnBounds.right <= delWidth)
        }
    }

    private fun isSystemCredentialPromptVisible(): Boolean {
        val uiAutomation = InstrumentationRegistry.getInstrumentation().uiAutomation
        val roots = buildList {
            uiAutomation.rootInActiveWindow?.let { add(it) }
            for (window in uiAutomation.windows) {
                window.root?.let { add(it) }
            }
        }
        for (root in roots) {
            val pkg = root.packageName?.toString().orEmpty()
            if (pkg == "com.android.systemui" || pkg == "com.android.settings" || pkg == "android") {
                if (containsCredentialNode(root)) return true
            }
        }
        return false
    }

    private fun containsCredentialNode(node: android.view.accessibility.AccessibilityNodeInfo?): Boolean {
        if (node == null) return false
        val id = node.viewIdResourceName.orEmpty().lowercase()
        val cls = node.className?.toString().orEmpty()
        val text = node.text?.toString().orEmpty().lowercase()
        if (cls == "android.widget.EditText" && (node.isPassword || id.contains("password") || id.contains("pin"))) {
            return true
        }
        if (id.contains("lockpassword") || id.contains("pinentry") || id.contains("auth_credential") ||
            id.contains("biometric") || text.contains("enter your pin") || text.contains("confirm your pin")
        ) {
            return true
        }
        for (i in 0 until node.childCount) {
            if (containsCredentialNode(node.getChild(i))) return true
        }
        return false
    }

    private fun waitForSystemCredentialPrompt(timeoutMs: Long = 10_000L) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (isSystemCredentialPromptVisible()) {
                Thread.sleep(250L)
                return
            }
            Thread.sleep(100L)
        }
        throw AssertionError("Expected Android's real system screen-lock prompt to appear within ${timeoutMs}ms")
    }

    private fun waitForSystemCredentialPromptDismissed(timeoutMs: Long = 10_000L) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (!isSystemCredentialPromptVisible()) return
            Thread.sleep(100L)
        }
        throw AssertionError("Expected Android's system screen-lock prompt to dismiss within ${timeoutMs}ms")
    }

    private fun cancelRealSystemCredentialPrompt() {
        waitForSystemCredentialPrompt()
        runShellCommand("input keyevent 4")
        val deadline = System.currentTimeMillis() + 2_500L
        while (System.currentTimeMillis() < deadline && isSystemCredentialPromptVisible()) {
            Thread.sleep(100L)
        }
        if (isSystemCredentialPromptVisible()) {
            runShellCommand("input keyevent 4")
        }
        waitForSystemCredentialPromptDismissed()
    }

    private fun confirmRealSystemCredentialPromptWithPin(pin: String) {
        waitForSystemCredentialPrompt()
        runShellCommand("input text $pin")
        Thread.sleep(150L)
        runShellCommand("input keyevent 66")
        waitForSystemCredentialPromptDismissed()
    }

    @Test
    fun realSystemPinPromptConfirmsAndCancelsRestoreAndDeleteAllAndDistinguishesUnavailable() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val externalDir = newExternalTempDir(context, "ext-real-pin-backup")

        // 1. Create a valid locked backup from synthetic data, then wipe local DB so Restore starts clean.
        val seedDb = seedRealSyncDatabase(context, SAMPLE_DAY)
        val passChars = MADE_UP_PASS_RESTORE.toCharArray()
        val unwrapped = try {
            BackupKeyStore().setNewPassword(context.filesDir, passChars)
        } finally {
            passChars.fill('\u0000')
        }
        val bridge = LocalDirBackupFolderBridge(externalDir)
        val checked = RaavuSyncHost.engineClient.checkBackupFolder(
            context.filesDir.absolutePath, seedDb.absolutePath,
            "file://${externalDir.absolutePath}", "Backups", TIME_ZONE_CHICAGO, bridge
        )
        assertTrue("checkBackupFolder failed: $checked", checked is EngineResult.Success && checked.data.accepted)
        val backed = unwrapped.use { k ->
            RaavuSyncHost.engineClient.runBackup(
                context.filesDir.absolutePath, seedDb.absolutePath,
                "file://${externalDir.absolutePath}", TIME_ZONE_CHICAGO, true, "en-US",
                k.key, k.salt, k.rounds, bridge, JcaBackupSealerCallbacks()
            )
        }
        assertTrue("runBackup failed: $backed", backed is EngineResult.Success && backed.data.saved)
        val validBackup = externalDir.listFiles()!!
            .first { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") }

        cleanupAllFilesAndKeys(context)
        markSetupCompleteAndFeaturesSeen(context)

        val noonUnix = unixSeconds(2026, 11, 16, 12, 0, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { noonUnix }
        TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(validBackup) }

        val syntheticEmulatorPin = "1234"
        runShellCommand("locksettings set-pin $syntheticEmulatorPin")
        runShellCommand("wm dismiss-keyguard")
        try {
            assertTrue(
                "Expected emulator KeyguardManager.isDeviceSecure to be true after setting synthetic PIN",
                DeviceLockPrompt.isDeviceSecure(context)
            )
            assertNull("Must NOT override deviceSecure during real PIN test", TodayTestOverrides.deviceSecureOverride)
            assertNull("Must NOT override deviceLockPrompt during real PIN test", TodayTestOverrides.deviceLockPromptOverride)
            assertNull("Must NOT override deviceLockOutcome during real PIN test", TodayTestOverrides.deviceLockOutcomeOverride)

            ActivityScenario.launch(MainActivity::class.java).use {
                openSettingsFromMainTabs()

                // A. Unavailable prompt on Restore shows distinct message (not "Not confirmed").
                TodayTestOverrides.deviceLockOutcomeOverride = { _, _ -> LockConfirmOutcome.UNAVAILABLE.wireCode }
                composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                    .assertTextContains("Android couldn't show the screen-lock prompt just now", substring = true)
                TodayTestOverrides.deviceLockOutcomeOverride = null

                // B. Real PIN prompt cancelled on Restore -> "Not confirmed, so nothing was changed."
                val syncDb = SampleDataSupport.syncDatabaseFile(context)
                val beforeCancel = RaavuSyncHost.engineClient.dayScores(
                    syncDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
                )
                assertTrue("Expected empty DB before Restore: $beforeCancel", beforeCancel is EngineResult.Success && !beforeCancel.data.hasData)
                composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
                cancelRealSystemCredentialPrompt()
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                    .assertTextContains("Not confirmed, so nothing was changed.", substring = true)
                val emptyAfterCancel = RaavuSyncHost.engineClient.dayScores(
                    syncDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
                )
                assertTrue(emptyAfterCancel is EngineResult.Success && !emptyAfterCancel.data.hasData)

                // C. Real PIN prompt confirmed on Restore -> opens password prompt and restores cleanly!
                composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
                confirmRealSystemCredentialPromptWithPin(syntheticEmulatorPin)
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_password_input").performTextInput(MADE_UP_PASS_RESTORE)
                composeRule.onNodeWithTag("restore_password_confirm").performClick()
                composeRule.waitUntil(30_000L) {
                    composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                    .assertTextContains("from the backup.", substring = true)
                val restoredScores = RaavuSyncHost.engineClient.dayScores(
                    syncDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
                )
                assertTrue("Expected restored readings in DB: $restoredScores", restoredScores is EngineResult.Success && restoredScores.data.hasData)

                // D. Open Delete all -> Unavailable prompt shows distinct message (not "Not confirmed").
                composeRule.onNodeWithTag("setting_delete_all").performScrollTo().performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("delete_all_page").fetchSemanticsNodes().isNotEmpty()
                }
                TodayTestOverrides.deviceLockOutcomeOverride = { _, _ -> LockConfirmOutcome.UNAVAILABLE.wireCode }
                composeRule.onNodeWithTag("delete_all_start_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("delete_all_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("delete_all_confirm_button").performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("delete_all_message").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("delete_all_message").performScrollTo()
                    .assertTextContains("Android couldn't show the screen-lock prompt just now", substring = true)
                assertTrue("Unavailable prompt must not delete DB", syncDb.isFile)
                TodayTestOverrides.deviceLockOutcomeOverride = null

                // E. Real PIN prompt cancelled on Delete all -> "Not confirmed, so nothing was deleted."
                composeRule.onNodeWithTag("delete_all_start_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("delete_all_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("delete_all_confirm_button").performClick()
                cancelRealSystemCredentialPrompt()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("delete_all_message").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("delete_all_message").performScrollTo()
                    .assertTextContains("Not confirmed, so nothing was deleted.", substring = true)
                assertTrue("Cancelled real PIN must not delete DB", syncDb.isFile)

                // F. Real PIN prompt confirmed on Delete all -> proceeds and deletes everything!
                composeRule.onNodeWithTag("delete_all_start_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("delete_all_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("delete_all_confirm_button").performClick()
                confirmRealSystemCredentialPromptWithPin(syntheticEmulatorPin)
                composeRule.waitUntil(20_000L) {
                    composeRule.onAllNodesWithTag("delete_all_blocking_screen").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("delete_all_blocking_title")
                    .assertTextContains("Your data is deleted", substring = true)
                composeRule.onNodeWithTag("delete_all_blocking_body")
                    .assertTextContains("swipe Raavu away", substring = true)
                var closeClicked = false
                TodayTestOverrides.closeAppOverride = { closeClicked = true }
                composeRule.onNodeWithTag("delete_all_close_button")
                    .assertIsDisplayed()
                    .assertIsEnabled()
                    .assertTextContains("Close Raavu", substring = true)
                    .performClick()
                assertTrue("Expected Close Raavu button to invoke close handler", closeClicked)
                assertFalse("Confirmed real PIN Delete all must remove ring DB", syncDb.isFile)
            }
        } finally {
            TodayTestOverrides.deviceLockOutcomeOverride = null
            TodayTestOverrides.closeAppOverride = null
            runShellCommand("locksettings clear --old $syntheticEmulatorPin")
        }
    }

    private fun findAccessibilityNode(
        packageFilter: (String) -> Boolean,
        predicate: (android.view.accessibility.AccessibilityNodeInfo) -> Boolean
    ): android.view.accessibility.AccessibilityNodeInfo? {
        val uiAutomation = InstrumentationRegistry.getInstrumentation().uiAutomation
        val roots = buildList {
            uiAutomation.rootInActiveWindow?.let { add(it) }
            for (window in uiAutomation.windows) {
                window.root?.let { add(it) }
            }
        }
        fun dfs(node: android.view.accessibility.AccessibilityNodeInfo?): android.view.accessibility.AccessibilityNodeInfo? {
            if (node == null) return null
            if (predicate(node)) return node
            for (i in 0 until node.childCount) {
                dfs(node.getChild(i))?.let { return it }
            }
            return null
        }
        for (root in roots) {
            val pkg = root.packageName?.toString().orEmpty()
            if (packageFilter(pkg)) {
                dfs(root)?.let { return it }
            }
        }
        return null
    }

    private fun isDocumentsUiOpen(): Boolean {
        val uiAutomation = InstrumentationRegistry.getInstrumentation().uiAutomation
        val activePkg = uiAutomation.rootInActiveWindow?.packageName?.toString().orEmpty()
        if (activePkg.contains("documentsui")) return true
        return uiAutomation.windows.any { w ->
            val pkg = w.root?.packageName?.toString().orEmpty()
            pkg.contains("documentsui")
        }
    }

    private fun tapNodeCenter(node: android.view.accessibility.AccessibilityNodeInfo) {
        val rect = android.graphics.Rect()
        node.getBoundsInScreen(rect)
        assertTrue("Expected non-empty screen bounds for node: $rect", rect.width() > 0 && rect.height() > 0)
        val cx = (rect.left + rect.right) / 2
        val cy = (rect.top + rect.bottom) / 2
        runShellCommand("input tap $cx $cy")
    }

    private fun waitForAndTapDocumentsUiItem(
        label: String,
        timeoutMs: Long = 10_000L,
        resourceIdSuffix: String? = "title",
        requireEnabled: Boolean = false
    ) {
        val deadline = System.currentTimeMillis() + timeoutMs
        var attempts = 0
        while (System.currentTimeMillis() < deadline) {
            val node = findAccessibilityNode(
                packageFilter = { it.contains("documentsui") || it == "android" }
            ) { n ->
                val text = n.text?.toString()?.trim().orEmpty()
                val resId = n.viewIdResourceName.orEmpty()
                val idOk = resourceIdSuffix == null || resId.endsWith(resourceIdSuffix)
                val enabledOk = !requireEnabled || n.isEnabled
                text.equals(label, ignoreCase = true) && idOk && enabledOk && n.isVisibleToUser
            }
            if (node != null) {
                tapNodeCenter(node)
                Thread.sleep(450L)
                return
            }
            attempts++
            if (attempts % 5 == 0) {
                val scrollable = findAccessibilityNode({ it.contains("documentsui") }) { n ->
                    n.viewIdResourceName.orEmpty().endsWith("dir_list") ||
                        n.viewIdResourceName.orEmpty().endsWith("roots_list")
                }
                scrollable?.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
            }
            Thread.sleep(150L)
        }
        throw AssertionError("Could not find DocumentsUI item '$label' (resSuffix=$resourceIdSuffix) within ${timeoutMs}ms")
    }

    private fun openDocumentsUiDocumentsFolder() {
        val deadline = System.currentTimeMillis() + 10_000L
        while (System.currentTimeMillis() < deadline) {
            // 1. If breadcrumb already ends with "Documents", check if it's the active folder or tap it.
            val docsBreadcrumb = findAccessibilityNode({ it.contains("documentsui") }) { n ->
                n.viewIdResourceName.orEmpty().endsWith("breadcrumb_text") &&
                    n.text?.toString()?.trim() == "Documents" &&
                    n.isVisibleToUser
            }
            if (docsBreadcrumb != null) {
                tapNodeCenter(docsBreadcrumb)
                Thread.sleep(450L)
                return
            }

            // 2. If "Documents" folder item is visible in the current directory list, tap it.
            val docsDirItem = findAccessibilityNode({ it.contains("documentsui") }) { n ->
                n.text?.toString()?.trim() == "Documents" &&
                    n.viewIdResourceName.orEmpty().endsWith("title") &&
                    n.isVisibleToUser
            }
            if (docsDirItem != null) {
                tapNodeCenter(docsDirItem)
                Thread.sleep(450L)
                return
            }

            // 3. Otherwise open the "Show roots" drawer and choose device storage root (Build.MODEL),
            //    then open "Documents" from there.
            val showRoots = findAccessibilityNode({ it.contains("documentsui") }) { n ->
                n.contentDescription?.toString()?.equals("Show roots", ignoreCase = true) == true && n.isVisibleToUser
            }
            if (showRoots != null) {
                tapNodeCenter(showRoots)
                Thread.sleep(500L)
                val model = android.os.Build.MODEL
                val rootNode = findAccessibilityNode({ it.contains("documentsui") }) { n ->
                    val text = n.text?.toString()?.trim().orEmpty()
                    val resId = n.viewIdResourceName.orEmpty()
                    resId.endsWith("title") && n.isVisibleToUser &&
                        (text.equals(model, ignoreCase = true) ||
                            text.contains("sdk_gphone", ignoreCase = true) ||
                            text.contains("Android SDK", ignoreCase = true))
                }
                if (rootNode != null) {
                    tapNodeCenter(rootNode)
                    Thread.sleep(500L)
                    waitForAndTapDocumentsUiItem("Documents", resourceIdSuffix = "title")
                    return
                }
            }
            Thread.sleep(150L)
        }
        throw AssertionError("Could not navigate to Documents folder inside DocumentsUI")
    }

    private fun pickSafFolderThroughDocumentsUi(folderName: String) {
        val waitOpenDeadline = System.currentTimeMillis() + 10_000L
        while (System.currentTimeMillis() < waitOpenDeadline && !isDocumentsUiOpen()) {
            Thread.sleep(150L)
        }
        assertTrue("Expected real DocumentsUI folder picker to open", isDocumentsUiOpen())
        openDocumentsUiDocumentsFolder()
        waitForAndTapDocumentsUiItem(folderName, resourceIdSuffix = "title")
        waitForAndTapDocumentsUiItem("USE THIS FOLDER", resourceIdSuffix = "button1", requireEnabled = true)
        // Android 11+ shows an "Allow Raavu to access files in <folder>?" confirmation dialog.
        waitForAndTapDocumentsUiItem("ALLOW", resourceIdSuffix = "button1", requireEnabled = true)
        val waitCloseDeadline = System.currentTimeMillis() + 10_000L
        while (System.currentTimeMillis() < waitCloseDeadline && isDocumentsUiOpen()) {
            Thread.sleep(150L)
        }
        assertFalse("Expected DocumentsUI to close after ALLOW", isDocumentsUiOpen())
    }

    private fun pickSafFileThroughDocumentsUi(folderName: String, fileName: String) {
        val waitOpenDeadline = System.currentTimeMillis() + 10_000L
        while (System.currentTimeMillis() < waitOpenDeadline && !isDocumentsUiOpen()) {
            Thread.sleep(150L)
        }
        assertTrue("Expected real DocumentsUI file picker to open", isDocumentsUiOpen())
        openDocumentsUiDocumentsFolder()
        waitForAndTapDocumentsUiItem(folderName, resourceIdSuffix = "title")
        waitForAndTapDocumentsUiItem(fileName, resourceIdSuffix = "title")
        val waitCloseDeadline = System.currentTimeMillis() + 10_000L
        while (System.currentTimeMillis() < waitCloseDeadline && isDocumentsUiOpen()) {
            Thread.sleep(150L)
        }
        assertFalse("Expected DocumentsUI file picker to close after selecting file", isDocumentsUiOpen())
    }

    private fun writeShellFile(path: String, text: String) {
        val fds = InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommandRw("tee $path")
        ParcelFileDescriptor.AutoCloseOutputStream(fds[1]).use { out ->
            out.write(text.toByteArray(Charsets.UTF_8))
            out.flush()
        }
        ParcelFileDescriptor.AutoCloseInputStream(fds[0]).bufferedReader().use { it.readText() }
    }

    private fun sha256HexOfShellFile(path: String): String {
        val out = runShellCommand("sha256sum $path").trim()
        return out.substringBefore(' ').trim()
    }

    private fun listShellDirNames(path: String): List<String> {
        val out = runShellCommand("ls -A $path").trim()
        if (out.isEmpty()) return emptyList()
        return out.lines().map { it.trim() }.filter { it.isNotEmpty() }
    }

    @Test
    fun realSafDocumentsUiFolderAndFilePickerHandlesBackupReplaceOtherOwnerMovedAndRestore() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val suffix = UUID.randomUUID().toString().take(8)
        val newFolderName = "RaavuSafNew_$suffix"
        val movedFolderName = "RaavuSafMoved_$suffix"
        val otherFolderName = "RaavuSafOther_$suffix"
        val newFolderPath = "/sdcard/Documents/$newFolderName"
        val movedFolderPath = "/sdcard/Documents/$movedFolderName"
        val otherFolderPath = "/sdcard/Documents/$otherFolderName"
        val todayIso = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).apply {
            timeZone = TimeZone.getTimeZone(TIME_ZONE_CHICAGO)
        }.format(java.util.Date())
        val expectedBackupFileName = "ring-phone-$todayIso.db.gz"

        runShellCommand("mkdir -p $newFolderPath $otherFolderPath")
        assertTrue(
            "Expected $newFolderName to exist under /sdcard/Documents: ${listShellDirNames("/sdcard/Documents")}",
            newFolderName in listShellDirNames("/sdcard/Documents")
        )
        // Seed "other install" folder with a different owner marker + existing backup file.
        val otherMarkerJson = """{"folder":"other-folder-1","kind":"roshi-ring-phone-backups","owner":"other-owner-uuid-1","schema":1}"""
        writeShellFile("$otherFolderPath/roshi-ring-backups.json", otherMarkerJson)
        writeShellFile("$otherFolderPath/ring-phone-2026-11-10.db.gz", "other-install-backup")

        try {
            val seededDb = seedRealSyncDatabase(context, SAMPLE_DAY)
            val originalScores = (RaavuSyncHost.engineClient.dayScores(
                seededDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
            ) as EngineResult.Success).data
            assertTrue(originalScores.hasData)
            markSetupCompleteAndFeaturesSeen(context)

            val noonUnix = unixSeconds(2026, 11, 16, 12, 0, TIME_ZONE_CHICAGO)
            TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
            TodayTestOverrides.clockUnixSecondsProvider = { noonUnix }
            TodayTestOverrides.use24HourClockOverride = true
            // Real SAF pickers ONLY: ZERO folder/file URI overrides, allowLocalBackupFileUris = false!
            TodayTestOverrides.allowLocalBackupFileUris = false
            TodayTestOverrides.pickedBackupFolderUriOverride = null
            TodayTestOverrides.pickedRestoreFileUriOverride = null
            TodayTestOverrides.deviceSecureOverride = false

            var persistedTreeUri: String? = null
            var digestAfterFirstBackup = ""
            var digestAfterSecondBackup = ""

            ActivityScenario.launch(MainActivity::class.java).use {
                openSettingsFromMainTabs()

                // 1. Choose new folder through Android's real OpenDocumentTree -> first backup via SafBackupFolderBridge!
                composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
                pickSafFolderThroughDocumentsUi(newFolderName)

                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_password_first_input").performTextInput(MADE_UP_PASS_BACKUP)
                composeRule.onNodeWithTag("backup_password_second_input").performTextInput(MADE_UP_PASS_BACKUP)
                composeRule.onNodeWithTag("backup_password_create_confirm").performClick()
                composeRule.waitUntil(35_000L) {
                    composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_folder_row").performScrollTo()
                    .assertTextContains(newFolderName, substring = true)
                composeRule.onNodeWithTag("backup_last_row").performScrollTo()
                    .assertTextContains("Today ", substring = true)
                assertTrue(
                    "Unexpected problem after first real SAF backup",
                    composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty()
                )

                val filesAfterFirst = listShellDirNames(newFolderPath)
                assertEquals(
                    "Expected only marker + today's backup after first SAF backup, got $filesAfterFirst",
                    setOf(BackupFolderCallbacks.MARKER_NAME, expectedBackupFileName),
                    filesAfterFirst.toSet()
                )
                digestAfterFirstBackup = sha256HexOfShellFile("$newFolderPath/$expectedBackupFileName")
                assertEquals(64, digestAfterFirstBackup.length)

                // Record the real persisted content:// tree URI saved by Raavu.
                val settingsAfterFirst = RaavuSyncHost.engineClient.settingsSnapshot(
                    context.filesDir.absolutePath, "0.7.5", "1", true, false, "en-US", TIME_ZONE_CHICAGO
                ) as EngineResult.Success
                persistedTreeUri = settingsAfterFirst.data.backups.folderUri
                assertTrue(
                    "Expected real content:// SAF tree URI, got $persistedTreeUri",
                    persistedTreeUri?.startsWith("content://") == true
                )

                // 2. Append new synthetic readings to the existing DB (normal same-day growth holding
                //    everything in the first copy) -> exercises real SafBackupFolderBridge.replace!
                val liveDb = SampleDataSupport.syncDatabaseFile(context)
                android.database.sqlite.SQLiteDatabase.openDatabase(
                    liveDb.absolutePath,
                    null,
                    android.database.sqlite.SQLiteDatabase.OPEN_READWRITE
                ).use { sq ->
                    sq.execSQL("INSERT OR REPLACE INTO samples (kind, ts, value) VALUES ('hr', '2026-11-17T08:05', 73)")
                    sq.execSQL("INSERT OR REPLACE INTO samples (kind, ts, value) VALUES ('steps', '2026-11-17T08:00', 420)")
                }
                assertTrue(
                    "Failed to refresh sync host after appending readings",
                    RaavuSyncHost.resetAndReconfigure(context) is EngineResult.Success
                )

                composeRule.onNodeWithTag("backup_now_button").performScrollTo().performClick()
                composeRule.waitUntil(35_000L) {
                    composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_last_row").performScrollTo()
                    .assertTextContains("Today ", substring = true)
                assertTrue(
                    "Unexpected problem after second same-day SAF backup",
                    composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty()
                )

                val filesAfterSecond = listShellDirNames(newFolderPath)
                assertEquals(
                    "Second same-day SAF backup must leave exactly 1 backup file + marker and 0 hidden files, got $filesAfterSecond",
                    setOf(BackupFolderCallbacks.MARKER_NAME, expectedBackupFileName),
                    filesAfterSecond.toSet()
                )
                digestAfterSecondBackup = sha256HexOfShellFile("$newFolderPath/$expectedBackupFileName")
                assertEquals(64, digestAfterSecondBackup.length)
                assertNotEquals(
                    "Second same-day SAF backup must replace today's file with new content",
                    digestAfterFirstBackup,
                    digestAfterSecondBackup
                )

                // 3. Choose a folder belonging to another install through real OpenDocumentTree -> refused cleanly!
                composeRule.onNodeWithTag("backup_choose_another_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
                pickSafFolderThroughDocumentsUi(otherFolderName)
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_problem_row").performScrollTo()
                    .assertTextContains("can't confirm as this phone's own", substring = true)
                // Previous chosen folder stays selected, and other install's folder is untouched.
                composeRule.onNodeWithTag("backup_folder_row").performScrollTo()
                    .assertTextContains(newFolderName, substring = true)
                assertEquals(
                    setOf(BackupFolderCallbacks.MARKER_NAME, "ring-phone-2026-11-10.db.gz"),
                    listShellDirNames(otherFolderPath).toSet()
                )
                // Point 11d: Rejected other-owner folder's persisted SAF grant must be released
                // while preserving the accepted folder's grant.
                val persistedAfterReject = context.contentResolver.persistedUriPermissions.map { it.uri.toString() }
                assertEquals(
                    "Only the accepted folder's persisted SAF grant may remain after rejecting another folder",
                    listOf(persistedTreeUri!!),
                    persistedAfterReject
                )

                // 4. Rename the chosen folder out from under Raavu -> Back up now reports a clear problem,
                //    and SafBackupFolderBridge.readMarkerStatus() reports MARKER_NOT_DOWNLOADED (never ABSENT)!
                runShellCommand("mv $newFolderPath $movedFolderPath")
                val directSafBridge = SafBackupFolderBridge(context, Uri.parse(persistedTreeUri!!))
                assertNull("Expected listJson() == null for moved SAF folder", directSafBridge.listJson())
                assertEquals(
                    "Moved/missing SAF folder must return MARKER_NOT_DOWNLOADED, never MARKER_ABSENT",
                    BackupFolderCallbacks.MARKER_NOT_DOWNLOADED,
                    directSafBridge.readMarkerStatus()
                )

                composeRule.onNodeWithTag("backup_now_button").performScrollTo().performClick()
                composeRule.waitUntil(20_000L) {
                    composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_problem_row").performScrollTo()
                    .assertTextContains("can't reach", substring = true)
            }

            // 5. Wipe local app data + keys, then restore the real SAF backup file through Android's real OpenDocument!
            cleanupAllFilesAndKeys(context)
            markSetupCompleteAndFeaturesSeen(context)
            TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
            TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 14, 0, TIME_ZONE_CHICAGO) }
            TodayTestOverrides.allowLocalBackupFileUris = false
            TodayTestOverrides.pickedBackupFolderUriOverride = null
            TodayTestOverrides.pickedRestoreFileUriOverride = null
            TodayTestOverrides.deviceSecureOverride = false

            ActivityScenario.launch(MainActivity::class.java).use {
                openSettingsFromMainTabs()
                composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
                pickSafFileThroughDocumentsUi(movedFolderName, expectedBackupFileName)

                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_password_input").performTextInput(MADE_UP_PASS_BACKUP)
                composeRule.onNodeWithTag("restore_password_confirm").performClick()
                composeRule.waitUntil(35_000L) {
                    composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                    .assertTextContains("from the backup.", substring = true)

                val restoredDb = SampleDataSupport.syncDatabaseFile(context)
                val restoredDay16 = (RaavuSyncHost.engineClient.dayScores(
                    restoredDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
                ) as EngineResult.Success).data
                val restoredDay17 = (RaavuSyncHost.engineClient.dayScores(
                    restoredDb.absolutePath, "2026-11-17", TIME_ZONE_CHICAGO
                ) as EngineResult.Success).data
                assertTrue("Expected restored SAMPLE_DAY readings", restoredDay16.hasData)
                assertTrue("Expected restored 2026-11-17 readings from second same-day SAF backup", restoredDay17.hasData)
                assertEquals(originalScores.readiness, restoredDay16.readiness)
                assertEquals(originalScores.sleep, restoredDay16.sleep)
            }
        } finally {
            runShellCommand("rm -rf $newFolderPath $movedFolderPath $otherFolderPath")
        }
    }

    @Test
    fun rotationKeepsRunningBackupRunningRestoreAndOpenPasswordDialogsEmpty() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val backupDir = newExternalTempDir(context, "ext-rotation-backup")
        val seededDb = seedRealSyncDatabase(context, SAMPLE_DAY)
        val originalScores = (RaavuSyncHost.engineClient.dayScores(
            seededDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
        ) as EngineResult.Success).data
        assertTrue(originalScores.hasData)
        markSetupCompleteAndFeaturesSeen(context)

        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true
        TodayTestOverrides.allowLocalBackupFileUris = true
        TodayTestOverrides.pickedBackupFolderUriOverride = { Uri.fromFile(backupDir) }
        TodayTestOverrides.deviceSecureOverride = false

        var firstDigest = ""
        var backupFilePath = ""
        var expectedScoresAfterSecond = originalScores

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            openSettingsFromMainTabs()

            // 1. Open create-backup password dialog, type text, rotate -> dialog stays open, FLAG_SECURE stays set, inputs come back EMPTY!
            composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_password_first_input").performTextInput("typed-before-turn")
            assertTrue("FLAG_SECURE must be set before rotation", isActivityFlagSecureSet(scenario))

            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("FLAG_SECURE must remain set immediately after rotation", isActivityFlagSecureSet(scenario))
            val firstFieldAfterTurn = composeRule.onNodeWithTag("backup_password_first_input")
                .fetchSemanticsNode().config.getOrElse(androidx.compose.ui.semantics.SemanticsProperties.EditableText) {
                    androidx.compose.ui.text.AnnotatedString("")
                }.text
            val secondFieldAfterTurn = composeRule.onNodeWithTag("backup_password_second_input")
                .fetchSemanticsNode().config.getOrElse(androidx.compose.ui.semantics.SemanticsProperties.EditableText) {
                    androidx.compose.ui.text.AnnotatedString("")
                }.text
            assertEquals("Typed password must NEVER survive rotation", "", firstFieldAfterTurn)
            assertEquals("Confirm password must come back empty after rotation", "", secondFieldAfterTurn)

            // Enter password after rotation -> first backup finishes cleanly!
            composeRule.onNodeWithTag("backup_password_first_input").performTextInput(MADE_UP_PASS_BACKUP)
            composeRule.onNodeWithTag("backup_password_second_input").performTextInput(MADE_UP_PASS_BACKUP)
            composeRule.onNodeWithTag("backup_password_create_confirm").performClick()
            composeRule.waitUntil(35_000L) {
                composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty()
            }
            val firstFile = backupDir.listFiles()!!
                .first { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") }
            backupFilePath = firstFile.absolutePath
            firstDigest = LocalDirBackupFolderBridge(backupDir).digestOf(firstFile.name)!!

            // 2. Rotate MID-BACKUP -> "Saving a backup..." stays visible after recreate and finishes with updated copy!
            val updatedDb = seedRealSyncDatabase(context, "2026-11-17")
            expectedScoresAfterSecond = (RaavuSyncHost.engineClient.dayScores(
                updatedDb.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO
            ) as EngineResult.Success).data
            assertTrue(expectedScoresAfterSecond.hasData)
            TodayTestOverrides.backupDelayMs = 2_000L
            composeRule.onNodeWithTag("backup_now_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.recreate()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.waitUntil(35_000L) {
                composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty()
            }
            TodayTestOverrides.backupDelayMs = 0L
            assertTrue(
                "Unexpected problem after mid-backup rotation",
                composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty()
            )
            val secondDigest = LocalDirBackupFolderBridge(backupDir).digestOf(firstFile.name)!!
            assertNotEquals("Expected second backup to replace file after mid-backup rotation", firstDigest, secondDigest)
        }

        // 3 & 4. Fresh phone: rotate with restore password dialog open AND rotate MID-RESTORE!
        val backupFile = File(backupFilePath)
        assertTrue("Expected locked backup file to exist", backupFile.isFile)
        cleanupAllFilesAndKeys(context)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.deviceSecureOverride = false
        TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(backupFile) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            openSettingsFromMainTabs()
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
            }

            // 3. Type text in restore password dialog and rotate -> dialog stays open, FLAG_SECURE stays set, field EMPTY!
            composeRule.onNodeWithTag("restore_password_input").performTextInput("typed-restore-before-turn")
            assertTrue("FLAG_SECURE must be set while restore password dialog is open", isActivityFlagSecureSet(scenario))
            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("FLAG_SECURE must remain set after rotation", isActivityFlagSecureSet(scenario))
            val restoreFieldAfterTurn = composeRule.onNodeWithTag("restore_password_input")
                .fetchSemanticsNode().config.getOrElse(androidx.compose.ui.semantics.SemanticsProperties.EditableText) {
                    androidx.compose.ui.text.AnnotatedString("")
                }.text
            assertEquals("Typed restore password must NEVER survive rotation", "", restoreFieldAfterTurn)

            // 4. Enter password and rotate MID-RESTORE -> staged file survives onDestroy, "Restoring..." stays visible,
            //    summary appears, and Today + Trends reload with the restored scores/readings!
            TodayTestOverrides.restoreDelayMs = 2_000L
            composeRule.onNodeWithTag("restore_password_input").performTextInput(MADE_UP_PASS_BACKUP)
            composeRule.onNodeWithTag("restore_password_confirm").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("restore_password_working_row").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.recreate()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("restore_password_working_row").fetchSemanticsNodes().isNotEmpty() ||
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.waitUntil(35_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
            }
            TodayTestOverrides.restoreDelayMs = 0L
            composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                .assertTextContains("from the backup.", substring = true)

            // Verify Today and Trends reloaded automatically after mid-restore rotation!
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo()
                .assertTextContains(expectedScoresAfterSecond.readiness.toString(), substring = true)
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("trends_scores_card").assertIsDisplayed()
        }
    }

    @Test
    fun damagedAndNewerBackupConfigShownInSettingsWithoutOverwritingAndOversizedLockedBackupRefused() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        markSetupCompleteAndFeaturesSeen(context)
        val cfgFile = File(context.filesDir, "raavu-backups.json")
        val noonUnix = unixSeconds(2026, 11, 16, 12, 0, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { noonUnix }
        TodayTestOverrides.deviceSecureOverride = false

        // 1. Point 5 (newer version): Settings explains newer version, disables choosing a folder,
        //    leaves Restore enabled, and NEVER overwrites raavu-backups.json.
        val newerText = """{"kind":"raavu-android-backups","schema":99,"owner":"future-owner-1","folderUri":"content://future"}"""
        cfgFile.writeText(newerText)
        ActivityScenario.launch(MainActivity::class.java).use {
            openSettingsFromMainTabs()
            composeRule.onNodeWithTag("backup_config_problem_row").performScrollTo()
                .assertIsDisplayed()
                .assertTextContains("newer version of Raavu", substring = true)
            assertTrue(
                "Newer-version backup config must NOT show Start backup settings again button",
                composeRule.onAllNodesWithTag("backup_reset_config_button").fetchSemanticsNodes().isEmpty()
            )
            composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo()
                .assertIsNotEnabled()
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo()
                .assertIsEnabled()
        }
        assertEquals("Newer raavu-backups.json must remain byte-for-byte unchanged", newerText, cfgFile.readText())

        // 2. Point 5 & Round 1 Point 7 (damaged file): Settings explains backup settings couldn't be
        //    read, disables choosing a folder, leaves file untouched until confirmed, and offers
        //    "Start backup settings again" which keeps the damaged file aside and recovers cleanly.
        val damagedText = "{corrupt-backup-config"
        cfgFile.writeText(damagedText)
        ActivityScenario.launch(MainActivity::class.java).use {
            openSettingsFromMainTabs()
            composeRule.onNodeWithTag("backup_config_problem_row").performScrollTo()
                .assertIsDisplayed()
                .assertTextContains(
                    "Your backup settings couldn't be read, so Raavu stopped backups. Start backup settings again to choose a folder.",
                    substring = true
                )
            composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo()
                .assertIsNotEnabled()
            assertEquals("Damaged raavu-backups.json must not be silently replaced before confirmation", damagedText, cfgFile.readText())

            composeRule.onNodeWithTag("backup_reset_config_button").performScrollTo()
                .assertIsDisplayed()
                .performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("backup_reset_config_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_reset_config_confirm_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("backup_config_problem_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_choose_folder_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo()
                .assertIsEnabled()
        }
        val savedDamaged = File(context.filesDir, "raavu-backups.json.damaged-1")
        assertTrue("Expected damaged backup config copy kept aside", savedDamaged.isFile)
        assertEquals(damagedText, savedDamaged.readText())
        savedDamaged.delete()
        cfgFile.delete()

        // 3. Point 9 & Round 2 A1 (192 MiB emulator heap limit):
        //    (a) Exact 32 MiB direct AES-GCM seal + open round-trip works cleanly.
        //    (b) End-to-end A1 replace backup near the 32 MiB limit (~31.5 MiB locked old copy
        //        copied out, unlocked, and checked via RingDatabase.importHistory BEFORE the
        //        ~31.5 MiB new snapshot is read and sealed) proves old and new locked copies never
        //        coexist in JVM/native RAM on the 192 MiB emulator.
        //    (c) A >32 MiB locked file is refused cleanly in Restore UI before asking for password.
        val runtime = Runtime.getRuntime()
        val maxHeapMiB = runtime.maxMemory() / (1024.0 * 1024.0)
        val sealer = JcaBackupSealerCallbacks()
        val testKey = ByteArray(BackupCrypto.KEY_BYTES) { (it + 9).toByte() }
        val testSalt = ByteArray(BackupCrypto.SALT_BYTES) { (it + 3).toByte() }
        val testAad = "RRBK-32mb-emulator-check".toByteArray()
        run {
            val exact32MiB = ByteArray(32 * 1024 * 1024) { (it and 0x7F).toByte() }
            val sealed32MiB = sealer.seal(exact32MiB, testKey, testAad)
            assertNotNull("Expected 32 MiB locked backup seal to succeed on emulator heap", sealed32MiB)
            val opened32MiB = sealer.open(sealed32MiB!!, testKey, testAad)
            assertNotNull("Expected 32 MiB locked backup open to succeed on emulator heap", opened32MiB)
            assertEquals(exact32MiB.size, opened32MiB!!.size)
        }
        System.gc()

        // (b) Real end-to-end A1 replace through JNI + AndroidBackupRuntime.runBackup at ~31.5 MiB.
        val a1WorkDir = File(context.cacheDir, "a1-32mib-replace-test").apply {
            deleteRecursively()
            mkdirs()
        }
        val a1FolderDir = newExternalTempDir(context, "ext-a1-32mib-folder")
        try {
            val a1DbFile = File(a1WorkDir, "ring.db")
            val seededSrc = seedRealSyncDatabase(context, SAMPLE_DAY)
            seededSrc.copyTo(a1DbFile, overwrite = true)
            // Pad ring.db with 31 MiB of incompressible random bytes in an auxiliary table so
            // RingDatabase.writeBackup produces a ~31.1 MiB .db.gz and BackupLock.lock produces a
            // ~31.1 MiB locked RRBK file right near AndroidBackupStore.maxLockedBackupBytes (32 MiB).
            android.database.sqlite.SQLiteDatabase.openDatabase(
                a1DbFile.absolutePath,
                null,
                android.database.sqlite.SQLiteDatabase.OPEN_READWRITE
            ).use { sq ->
                sq.execSQL("CREATE TABLE IF NOT EXISTS _a1_size_pad (id INTEGER PRIMARY KEY, payload BLOB)")
                val rng = java.util.Random(42L)
                val chunk = ByteArray(1024 * 1024)
                val stmt = sq.compileStatement("INSERT INTO _a1_size_pad (payload) VALUES (?)")
                sq.beginTransaction()
                try {
                    for (i in 0 until 31) {
                        rng.nextBytes(chunk)
                        stmt.clearBindings()
                        stmt.bindBlob(1, chunk)
                        stmt.executeInsert()
                    }
                    sq.setTransactionSuccessful()
                } finally {
                    sq.endTransaction()
                    stmt.close()
                }
            }
            val a1Bridge = LocalDirBackupFolderBridge(a1FolderDir)
            val a1FolderUri = Uri.fromFile(a1FolderDir).toString()
            val selRes = RaavuSyncHost.engineClient.checkBackupFolder(
                storageDir = a1WorkDir.absolutePath,
                dbPath = a1DbFile.absolutePath,
                folderUri = a1FolderUri,
                folderName = "A1-32MiB",
                timeZoneId = TIME_ZONE_CHICAGO,
                folderHost = a1Bridge
            )
            assertTrue("Expected A1 32 MiB folder select to succeed: $selRes", selRes is EngineResult.Success && selRes.data.accepted)

            val tFirstStart = android.os.SystemClock.elapsedRealtime()
            val firstRun = RaavuSyncHost.engineClient.runBackup(
                storageDir = a1WorkDir.absolutePath,
                dbPath = a1DbFile.absolutePath,
                folderUri = a1FolderUri,
                timeZoneId = TIME_ZONE_CHICAGO,
                use24HourClock = true,
                localeId = "en-US",
                keyBytes = testKey,
                saltBytes = testSalt,
                rounds = 600_000,
                folderHost = a1Bridge,
                sealerHost = sealer
            )
            val firstMs = android.os.SystemClock.elapsedRealtime() - tFirstStart
            assertTrue("Expected first ~31 MiB locked backup to succeed: $firstRun", firstRun is EngineResult.Success && firstRun.data.saved)
            val backupFiles1 = a1FolderDir.listFiles()!!.filter { it.name.startsWith("ring-phone-") }
            assertEquals("Expected 1 backup file after first ~31 MiB run", 1, backupFiles1.size)
            val oldFileBytes = backupFiles1.single().length()
            assertTrue("Expected locked backup > 30 MiB, got $oldFileBytes", oldFileBytes > 30L * 1024L * 1024L)
            assertTrue("Expected locked backup <= 32 MiB, got $oldFileBytes", oldFileBytes <= 32L * 1024L * 1024L)

            // Add one genuine reading on the same day so the second backup MUST take the A1 replace path
            // (copy out ~31.1 MiB old copy -> unlock -> importHistory -> release -> read & seal ~31.1 MiB new copy -> replace).
            android.database.sqlite.SQLiteDatabase.openDatabase(
                a1DbFile.absolutePath,
                null,
                android.database.sqlite.SQLiteDatabase.OPEN_READWRITE
            ).use { sq ->
                sq.execSQL("INSERT OR REPLACE INTO samples (kind, ts, value) VALUES ('hr', '2026-11-16T11:45', 74)")
            }

            val tReplaceStart = android.os.SystemClock.elapsedRealtime()
            val replaceRun = RaavuSyncHost.engineClient.runBackup(
                storageDir = a1WorkDir.absolutePath,
                dbPath = a1DbFile.absolutePath,
                folderUri = a1FolderUri,
                timeZoneId = TIME_ZONE_CHICAGO,
                use24HourClock = true,
                localeId = "en-US",
                keyBytes = testKey,
                saltBytes = testSalt,
                rounds = 600_000,
                folderHost = a1Bridge,
                sealerHost = sealer
            )
            val replaceMs = android.os.SystemClock.elapsedRealtime() - tReplaceStart
            assertTrue("Expected ~31 MiB A1 replace backup to succeed without OOM: $replaceRun", replaceRun is EngineResult.Success && replaceRun.data.saved)
            val replaceData = (replaceRun as EngineResult.Success).data
            assertTrue("Expected normal growth ~31 MiB backup to replace in place (replacedOwnCopy=true): $replaceData", replaceData.replacedOwnCopy)
            assertNull("Expected no set-aside copy on ~31 MiB normal growth replace: $replaceData", replaceData.setAsideName)
            val backupFiles2 = a1FolderDir.listFiles()!!.filter { it.name.startsWith("ring-phone-") }
            assertEquals("Expected exactly 1 backup file after ~31 MiB A1 replace", 1, backupFiles2.size)
            val newFileBytes = backupFiles2.single().length()
            android.util.Log.i(
                "RaavuA1Mem",
                "A1_32MIB_REPLACE maxHeapMiB=${"%.1f".format(maxHeapMiB)} oldBytes=$oldFileBytes newBytes=$newFileBytes firstMs=$firstMs replaceMs=$replaceMs"
            )
        } finally {
            a1WorkDir.deleteRecursively()
            a1FolderDir.deleteRecursively()
        }

        // Create a sparse >32 MiB file with a valid RRBK key-kind-2 header and pick it in Restore UI.
        val externalDir = newExternalTempDir(context, "ext-oversized-locked")
        val oversizedFile = File(externalDir, "ring-phone-2026-11-16-oversized.db.gz")
        val header = ByteBuffer.allocate(34).order(ByteOrder.BIG_ENDIAN).apply {
            put("RRBK".toByteArray(Charsets.US_ASCII))
            put(1.toByte())
            put(2.toByte())
            put(ByteArray(8) { 0x11 })
            put(ByteArray(16) { 0x22 })
            putInt(600_000)
        }.array()
        java.io.RandomAccessFile(oversizedFile, "rw").use { raf ->
            raf.write(header)
            raf.setLength(32L * 1024L * 1024L + 4096L)
        }
        TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(oversizedFile) }
        ActivityScenario.launch(MainActivity::class.java).use {
            openSettingsFromMainTabs()
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                .assertTextContains("32 MB limit", substring = true)
            assertTrue(
                "Oversized locked backup must be refused before asking for password",
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty()
            )
        }
    }

    @Test
    fun deleteAllThenNewProcessFinishesAndAllowsRestoreChooseFolderAndBackupWithoutReset() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        val priorBackupDir = newExternalTempDir(context, "ext-post-del-prior-backup")
        val afterDeleteBackupDir = newExternalTempDir(context, "ext-post-del-new-folder")

        // 1. Process 1 (:restart_probe separate OS PID): seed data in context.filesDir, save a
        //    locked backup in priorBackupDir, run Delete all my data through close_raavu (leaving
        //    delete-all-confirmed on disk), and kill itself.
        val replyThread = HandlerThread("post-del-probe-reply").apply { start() }
        val pid1: Int
        try {
            val bindLatch = CountDownLatch(1)
            val disconnectLatch = CountDownLatch(1)
            val messengerRef = AtomicReference<Messenger?>()
            val conn = object : ServiceConnection {
                override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                    messengerRef.set(Messenger(service))
                    bindLatch.countDown()
                }
                override fun onServiceDisconnected(name: ComponentName?) {
                    disconnectLatch.countDown()
                }
            }
            val intent = Intent(context, ProcessRestartProbeService::class.java)
            assertTrue("Failed to bind restart probe", context.bindService(intent, conn, Context.BIND_AUTO_CREATE))
            assertTrue("Timed out binding restart probe", bindLatch.await(15, TimeUnit.SECONDS))

            val replyLatch = CountDownLatch(1)
            val replyRef = AtomicReference<Bundle>()
            val replyMessenger = Messenger(object : Handler(replyThread.looper) {
                override fun handleMessage(msg: Message) {
                    replyRef.set(Bundle(msg.data))
                    replyLatch.countDown()
                }
            })
            val req = Message.obtain(null, ProcessRestartProbeService.MSG_DELETE_ALL_KILL_AT_STEP).apply {
                replyTo = replyMessenger
                data = Bundle().apply {
                    putString(ProcessRestartProbeService.KEY_STORAGE_DIR, context.filesDir.absolutePath)
                    putString(ProcessRestartProbeService.KEY_DB_PATH, syncDb.absolutePath)
                    putString(ProcessRestartProbeService.KEY_BACKUP_DIR, priorBackupDir.absolutePath)
                    putString(ProcessRestartProbeService.KEY_KILL_STEP, "close_raavu")
                    putString(ProcessRestartProbeService.KEY_TIME_ZONE, TIME_ZONE_CHICAGO)
                    putString(ProcessRestartProbeService.KEY_BACKUP_PASSWORD, MADE_UP_PASS_BACKUP)
                }
            }
            messengerRef.get()!!.send(req)
            assertTrue("Timed out waiting for Process 1 delete-all", replyLatch.await(45, TimeUnit.SECONDS))
            assertTrue("Expected Process 1 (:restart_probe) to exit after close_raavu", disconnectLatch.await(15, TimeUnit.SECONDS))
            try {
                context.unbindService(conn)
            } catch (_: Exception) {
            }
            val killed = replyRef.get()!!
            assertTrue(
                "Process 1 delete-all failed: ${killed.getString(ProcessRestartProbeService.KEY_ERROR)}",
                killed.getBoolean(ProcessRestartProbeService.KEY_OK)
            )
            assertTrue(
                "Expected delete-all-confirmed mark left by Process 1",
                killed.getBoolean(ProcessRestartProbeService.KEY_MARK_PRESENT)
            )
            pid1 = killed.getInt(ProcessRestartProbeService.KEY_PID)
        } finally {
            replyThread.quitSafely()
        }
        assertNotEquals("Process 2 must be a different OS process than Process 1", pid1, android.os.Process.myPid())

        val priorBackupFile = priorBackupDir.listFiles()!!
            .first { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") }

        val morningUnix = unixSeconds(2026, 11, 16, 9, 0, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true
        TodayTestOverrides.deviceSecureOverride = true
        TodayTestOverrides.deviceLockPromptOverride = { _, _ -> true }
        TodayTestOverrides.allowLocalBackupFileUris = true
        TodayTestOverrides.pickedRestoreFileUriOverride = { Uri.fromFile(priorBackupFile) }
        TodayTestOverrides.pickedBackupFolderUriOverride = { Uri.fromFile(afterDeleteBackupDir) }

        // 2. Process 2 (real MainActivity launch, ZERO resetForTest() calls!):
        //    MainActivity detects delete-all-confirmed, automatically finishes the delete
        //    (running eraseAndroidPlatformData -> BackupAndRestoreHost.clearAllForErase),
        //    clears the mark, publishes blocksWork=false, and opens fresh Setup.
        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(25_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty()
            }
            assertFalse(
                "delete-all-confirmed mark must be removed once Process 2 finishes deletion",
                File(context.filesDir, "delete-all-confirmed").exists()
            )

            // Skip Setup -> Ring -> Settings (still in Process 2, NO resetForTest()!).
            composeRule.onNodeWithTag("setup_no_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_example_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_example_continue").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_tour_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_skip_button").performClick()

            openSettingsFromMainTabs()

            // A. Restore the prior backup in this SAME process right after deletion finished!
            composeRule.onNodeWithTag("backup_restore_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("restore_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_confirm_choose_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_password_input").performTextInput(MADE_UP_PASS_BACKUP)
            composeRule.onNodeWithTag("restore_password_confirm").performClick()
            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("restore_password_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_working_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("restore_summary_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("restore_summary_row").performScrollTo()
                .assertTextContains("from the backup.", substring = true)

            // B. Choose a new backups folder and save a new backup in this SAME process!
            composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("backup_password_first_input").performTextInput(MADE_UP_PASS_NEW_PHONE)
            composeRule.onNodeWithTag("backup_password_second_input").performTextInput(MADE_UP_PASS_NEW_PHONE)
            composeRule.onNodeWithTag("backup_password_create_confirm").performClick()
            composeRule.waitUntil(30_000L) {
                composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_folder_row").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty()
            }
            val newBackupFiles = afterDeleteBackupDir.listFiles().orEmpty()
                .filter { it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") }
            assertEquals("Expected 1 new backup file after choosing folder & backing up", 1, newBackupFiles.size)

            // C. Back up now works in this SAME process too.
            composeRule.onNodeWithTag("backup_now_button").performScrollTo().performClick()
            composeRule.waitUntil(20_000L) {
                composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "Expected no backup error after post-delete Back up now",
                composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty()
            )
        }
    }

    @Test
    fun round3NewUncheckedEarlierCopySentencesShownInSettingsOnAndroid() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val backupDir = newExternalTempDir(context, "ext-r3-unchecked-wording")
        val seededDb = seedRealSyncDatabase(context, SAMPLE_DAY)
        markSetupCompleteAndFeaturesSeen(context)

        val t1Unix = unixSeconds(2026, 11, 16, 9, 0, TIME_ZONE_CHICAGO)
        var currentClock = t1Unix
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { currentClock }
        TodayTestOverrides.use24HourClockOverride = true
        TodayTestOverrides.allowLocalBackupFileUris = true
        TodayTestOverrides.pickedBackupFolderUriOverride = { Uri.fromFile(backupDir) }
        TodayTestOverrides.deviceSecureOverride = false

        val prevFactory = BackupAndRestoreHost.folderBridgeFactory
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                openSettingsFromMainTabs()

                // 1. Choose folder and save the first backup cleanly.
                composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_password_first_input").performTextInput(MADE_UP_PASS_BACKUP)
                composeRule.onNodeWithTag("backup_password_second_input").performTextInput(MADE_UP_PASS_BACKUP)
                composeRule.onNodeWithTag("backup_password_create_confirm").performClick()
                composeRule.waitUntil(35_000L) {
                    !BackupAndRestoreHost.currentState().backupBusy &&
                        composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty() &&
                        backupDir.listFiles().orEmpty().any {
                            it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") && !it.name.contains(".set-aside-")
                        }
                }
                // Round 4 Point B footer wording check in live Settings UI:
                composeRule.onNodeWithText("Raavu deletes no other backup in this folder.", substring = true)
                    .performScrollTo()
                    .assertIsDisplayed()

                val todayFile = backupDir.listFiles()!!.first {
                    it.name.startsWith("ring-phone-") && it.name.endsWith(".db.gz") && !it.name.contains(".set-aside-")
                }
                val dayPrefix = todayFile.name.removeSuffix(".db.gz")
                val setAside1 = "$dayPrefix.set-aside-1.db.gz"
                val setAside2 = "$dayPrefix.set-aside-2.db.gz"

                // 2. Round 3 Point 3 Case 2: Flip 1 byte of today's copy in place (same byte count so
                //    isOwnCopy passes, digest no longer matches recorded copies), then tap Back up now ->
                //    new copy is STILL saved and Settings shows the exact unchecked earlier-copy warning!
                val bytes = todayFile.readBytes()
                bytes[bytes.size - 1] = (bytes[bytes.size - 1].toInt() xor 0x5A).toByte()
                todayFile.writeBytes(bytes)
                composeRule.onNodeWithTag("backup_now_button").performScrollTo().performClick()
                composeRule.waitUntil(35_000L) {
                    !BackupAndRestoreHost.currentState().backupBusy &&
                        composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_note_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_note_row").performScrollTo()
                    .assertTextContains(
                        "The new copy was saved. Raavu tried to keep the earlier backup as $setAside1 but couldn't check it, so it may not open.",
                        substring = false
                    )
                assertTrue(
                    "Expected no backup_problem_row when new copy succeeded",
                    composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty()
                )

                // 3. Round 3 Point 3 Case 5: Add a new reading so replace runs, simulate provider moving
                //    today's copy to set-aside-2 and corrupting 1 byte on a failed replace -> Settings
                //    shows the exact unconfirmed failure sentence (never "still safe")!
                android.database.sqlite.SQLiteDatabase.openDatabase(
                    seededDb.absolutePath,
                    null,
                    android.database.sqlite.SQLiteDatabase.OPEN_READWRITE
                ).use { sqlDb ->
                    sqlDb.execSQL(
                        "INSERT OR REPLACE INTO samples (kind, ts, value) VALUES ('hr', '2026-11-16T10:30', 71.0)"
                    )
                }
                val realLocal = LocalDirBackupFolderBridge(backupDir)
                BackupAndRestoreHost.folderBridgeFactory = { _, _, _ ->
                    object : BackupFolderCallbacks by realLocal {
                        override fun replace(
                            targetName: String,
                            fromName: String,
                            expectedOldDigest: String,
                            expectedNewDigest: String,
                            expectedNewBytes: Long,
                            setAsideCandidates: Array<String>
                        ): String {
                            val srcFile = File(backupDir, targetName)
                            val dstFile = File(backupDir, setAside2)
                            assertTrue(srcFile.renameTo(dstFile))
                            val corrupted = dstFile.readBytes()
                            corrupted[corrupted.size - 1] = (corrupted[corrupted.size - 1].toInt() xor 0x33).toByte()
                            dstFile.writeBytes(corrupted)
                            return "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAside2"
                        }
                    }
                }
                composeRule.onNodeWithTag("backup_now_button").performScrollTo().performClick()
                composeRule.waitUntil(35_000L) {
                    !BackupAndRestoreHost.currentState().backupBusy &&
                        composeRule.onAllNodesWithTag("backup_saving_row").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_problem_row").performScrollTo()
                    .assertTextContains(
                        "The new backup couldn't be saved, and Raavu couldn't check the earlier copy. Leave the files in your backups folder as they are.",
                        substring = false
                    )

                // 4. Round 4 Point C: A "today_taken" ("again tomorrow") message clears automatically
                //    when the wall day crosses midnight and Settings refreshes!
                BackupAndRestoreHost.folderBridgeFactory = prevFactory
                todayFile.writeBytes("foreign-other-backup-file".toByteArray())
                composeRule.onNodeWithTag("backup_now_button").performScrollTo().performClick()
                composeRule.waitUntil(35_000L) {
                    !BackupAndRestoreHost.currentState().backupBusy &&
                        BackupAndRestoreHost.currentState().backupProblemCode == "today_taken" &&
                        composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_problem_row").performScrollTo()
                    .assertTextContains("again tomorrow", substring = true)

                currentClock = unixSeconds(2026, 11, 17, 8, 30, TIME_ZONE_CHICAGO)
                scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = false) }
                composeRule.waitUntil(15_000L) {
                    BackupAndRestoreHost.currentState().backupProblem == null &&
                        composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isEmpty()
                }
            }
        } finally {
            BackupAndRestoreHost.folderBridgeFactory = prevFactory
        }
    }

    @Test
    fun round5PhoneOnlyFolderWordingAndCursorGuardsOnAndroid() {
        // 1. Round 5 B1 (Codex 1): Real Android MatrixCursor + Bundle checks in parseChildDocumentsCursor!
        val cols = arrayOf(
            android.provider.DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            android.provider.DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            android.provider.DocumentsContract.Document.COLUMN_MIME_TYPE,
            android.provider.DocumentsContract.Document.COLUMN_SIZE
        )
        val mkEntry = { id: String, name: String, mime: String, size: Long? ->
            local.example.raavu.backup.SafChildEntry(id, id, name, mime, size)
        }
        android.database.MatrixCursor(cols).apply {
            addRow(arrayOf<Any?>("doc-1", "ring-phone-2026-11-16.db.gz", "application/octet-stream", 123L))
            extras = android.os.Bundle().apply {
                putBoolean(android.provider.DocumentsContract.EXTRA_LOADING, true)
            }
        }.use { loadingCursor ->
            assertNull(
                "Cursor with EXTRA_LOADING=true MUST count as a failed listing (null)",
                local.example.raavu.backup.parseChildDocumentsCursor(loadingCursor, mkEntry)
            )
        }
        android.database.MatrixCursor(cols).apply {
            addRow(arrayOf<Any?>("doc-1", "ring-phone-2026-11-16.db.gz", "application/octet-stream", 123L))
            extras = android.os.Bundle().apply {
                putString(android.provider.DocumentsContract.EXTRA_ERROR, "Provider failed")
            }
        }.use { errorCursor ->
            assertNull(
                "Cursor with EXTRA_ERROR MUST count as a failed listing (null)",
                local.example.raavu.backup.parseChildDocumentsCursor(errorCursor, mkEntry)
            )
        }
        android.database.MatrixCursor(cols).apply {
            addRow(arrayOf<Any?>("doc-1", "ring-phone-2026-11-16.db.gz", "application/octet-stream", 123L))
            extras = android.os.Bundle().apply {
                putString(android.provider.DocumentsContract.EXTRA_ERROR, "")
            }
        }.use { emptyErrorCursor ->
            assertNull(
                "Cursor with present-but-empty EXTRA_ERROR MUST also count as a failed listing (null)",
                local.example.raavu.backup.parseChildDocumentsCursor(emptyErrorCursor, mkEntry)
            )
        }
        android.database.MatrixCursor(cols).apply {
            addRow(arrayOf<Any?>("", "ring-phone-2026-11-16.db.gz", "application/octet-stream", 123L))
        }.use { emptyIdCursor ->
            assertNull(
                "Cursor row with empty document_id MUST count as a failed listing (null)",
                local.example.raavu.backup.parseChildDocumentsCursor(emptyIdCursor, mkEntry)
            )
        }
        android.database.MatrixCursor(cols).apply {
            addRow(arrayOf<Any?>("doc-1", "", "application/octet-stream", 123L))
        }.use { emptyNameCursor ->
            assertNull(
                "Cursor row with empty display_name MUST count as a failed listing (null)",
                local.example.raavu.backup.parseChildDocumentsCursor(emptyNameCursor, mkEntry)
            )
        }
        android.database.MatrixCursor(arrayOf(android.provider.DocumentsContract.Document.COLUMN_DOCUMENT_ID)).apply {
            addRow(arrayOf<Any?>("doc-1"))
        }.use { missingColCursor ->
            assertNull(
                "Cursor missing COLUMN_DISPLAY_NAME MUST count as a failed listing (null)",
                local.example.raavu.backup.parseChildDocumentsCursor(missingColCursor, mkEntry)
            )
        }
        android.database.MatrixCursor(cols).apply {
            addRow(arrayOf<Any?>("doc-1", "ring-phone-2026-11-16.db.gz", "application/octet-stream", 123L))
        }.use { okCursor ->
            val parsed = local.example.raavu.backup.parseChildDocumentsCursor(okCursor, mkEntry)
            assertNotNull(parsed)
            assertEquals(1, parsed!!.size)
            assertEquals("doc-1", parsed[0].documentId)
            assertEquals("ring-phone-2026-11-16.db.gz", parsed[0].name)
        }

        // 2. Round 5 A1 / A2 / A3 / A4: Verify EXTRA_LOCAL_ONLY on backup folder picker (and NOT on
        //    restore picker), live Settings UI phone-only wording, and non-local provider rejection
        //    before reading/writing while preserving any earlier chosen local folder.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val treeIntent = MainActivity.LocalOnlyOpenDocumentTreeContract().createIntent(context, null)
        assertTrue(
            "Backup folder picker MUST set Intent.EXTRA_LOCAL_ONLY = true (Part A1)",
            treeIntent.getBooleanExtra(android.content.Intent.EXTRA_LOCAL_ONLY, false)
        )
        val restoreIntent = androidx.activity.result.contract.ActivityResultContracts.OpenDocument()
            .createIntent(context, arrayOf("*/*"))
        assertFalse(
            "Restore file picker MUST NOT restrict to EXTRA_LOCAL_ONLY (Part A2)",
            restoreIntent.getBooleanExtra(android.content.Intent.EXTRA_LOCAL_ONLY, false)
        )
        val backupDir = newExternalTempDir(context, "ext-r5-phone-only")
        seedRealSyncDatabase(context, SAMPLE_DAY)
        markSetupCompleteAndFeaturesSeen(context)

        val noonUnix = unixSeconds(2026, 11, 16, 12, 0, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { noonUnix }
        TodayTestOverrides.use24HourClockOverride = true
        TodayTestOverrides.allowLocalBackupFileUris = true
        TodayTestOverrides.deviceSecureOverride = false

        val uploadAndKeepSentence =
            "Raavu doesn't upload the copies. To be ready for a lost or broken phone, copy all the files in the folder to a computer or another safe place yourself, and keep every backup password you used for them."
        val phoneOnlyRefusal =
            "Raavu can't save backups there. Choose a folder in this phone's own storage, such as a new one inside Documents."

        val nonLocalUri = Uri.parse("content://com.google.android.apps.docs.storage/tree/acc%3ARaavuBackups")
        val downloadsUri = Uri.parse("content://com.android.providers.downloads.documents/tree/downloads")
        val bridgeCallsForRefused = java.util.concurrent.atomic.AtomicInteger(0)
        val prevFactory = BackupAndRestoreHost.folderBridgeFactory
        BackupAndRestoreHost.folderBridgeFactory = { appCtx, uriString, allowLocal ->
            if (uriString.contains("com.google.android.apps.docs.storage") ||
                uriString.contains("com.android.providers.downloads.documents")
            ) {
                bridgeCallsForRefused.incrementAndGet()
            }
            prevFactory(appCtx, uriString, allowLocal)
        }
        try {
            TodayTestOverrides.pickedBackupFolderUriOverride = { nonLocalUri }
            ActivityScenario.launch(MainActivity::class.java).use {
                openSettingsFromMainTabs()

                // Verify backupFooterOff and aboutParagraphs show the updated texts with no online drive wording.
                composeRule.onNodeWithText(uploadAndKeepSentence, substring = true)
                    .performScrollTo()
                    .assertIsDisplayed()
                composeRule.onNodeWithText(
                    "Raavu has no internet permission, so it can't upload your data. Backups go only into the folder you choose.",
                    substring = true
                ).performScrollTo().assertIsDisplayed()
                assertTrue(
                    "Settings before picking must not mention online drives",
                    composeRule.onAllNodesWithText("online drive", substring = true).fetchSemanticsNodes().isEmpty()
                )

                // Attempt to choose a non-local folder -> refused immediately, zero bridge calls, no folder saved.
                composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_problem_row").performScrollTo()
                    .assertTextContains(phoneOnlyRefusal, substring = false)
                assertEquals("Non-local folder must never instantiate a bridge", 0, bridgeCallsForRefused.get())
                assertTrue(
                    "No folder should be saved after non-local refusal",
                    composeRule.onAllNodesWithTag("backup_folder_row").fetchSemanticsNodes().isEmpty()
                )

                // Now choose a valid local folder and save a real backup -> backupFooterOn updates cleanly.
                TodayTestOverrides.pickedBackupFolderUriOverride = { Uri.fromFile(backupDir) }
                composeRule.onNodeWithTag("backup_choose_folder_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_password_first_input").performTextInput(MADE_UP_PASS_BACKUP)
                composeRule.onNodeWithTag("backup_password_second_input").performTextInput(MADE_UP_PASS_BACKUP)
                composeRule.onNodeWithTag("backup_password_create_confirm").performClick()
                composeRule.waitUntil(35_000L) {
                    !BackupAndRestoreHost.currentState().backupBusy &&
                        composeRule.onAllNodesWithTag("backup_password_create_dialog").fetchSemanticsNodes().isEmpty() &&
                        composeRule.onAllNodesWithTag("backup_folder_row").fetchSemanticsNodes().isNotEmpty() &&
                        composeRule.onAllNodesWithTag("backup_last_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithText(uploadAndKeepSentence, substring = true)
                    .performScrollTo()
                    .assertIsDisplayed()

                // Tap Choose another folder and pick the Downloads provider URI -> refused, earlier local folder STAYS chosen!
                TodayTestOverrides.pickedBackupFolderUriOverride = { downloadsUri }
                composeRule.onNodeWithTag("backup_choose_another_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("backup_folder_alert_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_folder_alert_confirm").performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("backup_problem_row").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("backup_problem_row").performScrollTo()
                    .assertTextContains(phoneOnlyRefusal, substring = false)
                assertEquals("Refused folder must never instantiate a bridge on change", 0, bridgeCallsForRefused.get())
                composeRule.onNodeWithTag("backup_folder_row").performScrollTo()
                    .assertTextContains(backupDir.name, substring = true)
            }
        } finally {
            BackupAndRestoreHost.folderBridgeFactory = prevFactory
        }
    }
}
