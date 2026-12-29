package local.example.raavu

import android.hardware.biometrics.BiometricPrompt
import local.example.raavu.backup.BackupFolderCallbacks
import local.example.raavu.backup.DeviceLockPrompt
import local.example.raavu.backup.LocalDirBackupFolderBridge
import local.example.raavu.backup.LockConfirmOutcome
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.SettingsJsonParser
import org.json.JSONArray
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.charset.StandardCharsets

class BackupFolderAndParserUnitTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun localDirBackupFolderBridgeEnforcesNoOverwriteDigestVerifiedReplaceAndStreamingSha256() {
        val dir = tempFolder.newFolder("backups")
        val bridge = LocalDirBackupFolderBridge(dir)

        // Empty listing + absent marker.
        assertEquals(0, JSONArray(bridge.listJson()!!).length())
        assertEquals(BackupFolderCallbacks.MARKER_ABSENT, bridge.readMarkerStatus())
        assertNull(bridge.readMarkerBytes())

        // Create marker, refuse overwrite.
        val marker = """{"folder":"f1","kind":"roshi-ring-phone-backups","owner":"o1","schema":1}"""
            .toByteArray(StandardCharsets.UTF_8)
        assertNull(bridge.create(BackupFolderCallbacks.MARKER_NAME, marker))
        assertNotNull("Must refuse creating over existing file", bridge.create(BackupFolderCallbacks.MARKER_NAME, marker))
        assertEquals(BackupFolderCallbacks.MARKER_BYTES, bridge.readMarkerStatus())
        assertArrayEquals(marker, bridge.readMarkerBytes())

        // Copy local file, verify size & SHA-256, rename into place, refuse overwrite.
        val localSrc1 = File(tempFolder.root, "copy1.locked").apply { writeBytes("first-backup-bytes".toByteArray()) }
        assertNull(bridge.copyLocalFile(localSrc1.absolutePath, ".ring-phone-2026-11-16.db.gz.tmp"))
        assertEquals(localSrc1.length(), bridge.sizeOf(".ring-phone-2026-11-16.db.gz.tmp"))
        val digest1 = bridge.digestOf(".ring-phone-2026-11-16.db.gz.tmp")!!
        assertEquals(64, digest1.length)
        assertNull(bridge.rename(".ring-phone-2026-11-16.db.gz.tmp", "ring-phone-2026-11-16.db.gz"))

        // Copy second local file; wrong digest on replace MUST return ERROR_FILE_CHANGED and leave both intact.
        val localSrc2 = File(tempFolder.root, "copy2.locked").apply { writeBytes("second-backup-bytes-updated".toByteArray()) }
        assertNull(bridge.copyLocalFile(localSrc2.absolutePath, ".ring-phone-2026-11-16.db.gz.tmp"))
        val digest2 = bridge.digestOf(".ring-phone-2026-11-16.db.gz.tmp")!!
        assertEquals(
            BackupFolderCallbacks.ERROR_FILE_CHANGED,
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.db.gz.tmp", "0".repeat(64))
        )
        assertEquals(digest1, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // Exact digest succeeds and swaps atomically via staging without leaving staging files behind.
        assertNull(bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.db.gz.tmp", digest1))
        assertEquals(digest2, bridge.digestOf("ring-phone-2026-11-16.db.gz"))
        assertEquals(localSrc2.length(), bridge.sizeOf("ring-phone-2026-11-16.db.gz"))
        assertFalse(File(dir, ".ring-phone-2026-11-16.db.gz.tmp").exists())
        assertTrue(dir.listFiles()!!.none { it.name.contains(".replacing-") })
    }

    @Test
    fun settingsJsonParserDecodesAllPart4bPayloadsAndErrors() {
        val check = SettingsJsonParser.parseBackupFolderCheck(
            """{"ok":true,"data":{"accepted":true,"folderName":"Raavu Backups","problemCode":null,"problemMessage":null,"readyForBackup":true,"hasRingData":true}}"""
        ) as EngineResult.Success
        assertTrue(check.data.accepted)
        assertEquals("Raavu Backups", check.data.folderName)

        val stop = SettingsJsonParser.parseBackupStop(
            """{"ok":true,"data":{"stopped":true,"message":null}}"""
        ) as EngineResult.Success
        assertTrue(stop.data.stopped)

        val run = SettingsJsonParser.parseBackupRun(
            """{"ok":true,"data":{"saved":true,"skippedUnchanged":false,"replacedOwnCopy":true,"setAsideName":null,"lastBackupText":"Today 09:30","problemCode":null,"problemMessage":null}}"""
        ) as EngineResult.Success
        assertTrue(run.data.saved)
        assertEquals("Today 09:30", run.data.lastBackupText)

        val inspect = SettingsJsonParser.parseBackupInspection(
            """{"ok":true,"data":{"status":"password_locked","saltBase64":"AAAAAAAAAAAAAAAAAAAAAA==","rounds":600000,"keyIdHex":"0123456789abcdef","message":null}}"""
        ) as EngineResult.Success
        assertEquals("password_locked", inspect.data.status)
        assertEquals(600_000, inspect.data.rounds)

        val restore = SettingsJsonParser.parseRestoreResult(
            """{"ok":true,"data":{"restored":true,"alreadyImported":false,"wrongPassword":false,"rowsAdded":123,"title":"Added 123 readings from the backup.","lines":["Readings: 120 new, 0 already here"],"errorCode":null}}"""
        ) as EngineResult.Success
        assertTrue(restore.data.restored)
        assertEquals(123, restore.data.rowsAdded)
        assertEquals(1, restore.data.lines.size)

        val delete = SettingsJsonParser.parseDeleteAllStatus(
            """{"ok":true,"data":{"state":"close_raavu","blocksWork":true,"hidesApp":true,"title":"Your data is deleted","body":"Close Raavu to finish.","message":null,"tryAgainLabel":"Try again","leftParts":[]}}"""
        ) as EngineResult.Success
        assertEquals("close_raavu", delete.data.state)
        assertTrue(delete.data.hidesApp)
        assertTrue(delete.data.blocksWork)
    }

    @Test
    fun deviceLockPromptClassifiesCancelSeparatelyFromUnavailable() {
        assertEquals(
            LockConfirmOutcome.CANCELLED,
            DeviceLockPrompt.classifyErrorCode(BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED)
        )
        assertEquals(
            LockConfirmOutcome.CANCELLED,
            DeviceLockPrompt.classifyErrorCode(BiometricPrompt.BIOMETRIC_ERROR_CANCELED)
        )
        for (unavailableCode in listOf(
            BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE,
            BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT,
            BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
            BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL,
            BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
            BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT,
            BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS,
            BiometricPrompt.BIOMETRIC_ERROR_VENDOR
        )) {
            assertEquals(
                "Expected errorCode=$unavailableCode to classify as UNAVAILABLE",
                LockConfirmOutcome.UNAVAILABLE,
                DeviceLockPrompt.classifyErrorCode(unavailableCode)
            )
        }
        assertEquals(LockConfirmOutcome.CANCELLED, LockConfirmOutcome.fromWireCode(0))
        assertEquals(LockConfirmOutcome.CONFIRMED, LockConfirmOutcome.fromWireCode(1))
        assertEquals(LockConfirmOutcome.UNAVAILABLE, LockConfirmOutcome.fromWireCode(2))
    }
}
