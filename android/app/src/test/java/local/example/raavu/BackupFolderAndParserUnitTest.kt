package local.example.raavu

import android.content.Context
import android.content.ContextWrapper
import android.hardware.biometrics.BiometricPrompt
import local.example.raavu.backup.BackupAndRestoreHost
import local.example.raavu.backup.BackupCrypto
import local.example.raavu.backup.BackupDecryptionException
import local.example.raavu.backup.BackupFolderCallbacks
import local.example.raavu.backup.BackupKeyStore
import local.example.raavu.backup.BackupKeyStoreAccess
import local.example.raavu.backup.BackupPasswordPromptKind
import local.example.raavu.backup.BackupRestoreUiState
import local.example.raavu.backup.BackupSealerCallbacks
import local.example.raavu.backup.BackupWrapBackend
import local.example.raavu.backup.DeleteAllHost
import local.example.raavu.backup.DeviceLockPrompt
import local.example.raavu.backup.DeviceLockStatus
import local.example.raavu.backup.JcaBackupSealerCallbacks
import local.example.raavu.backup.LocalDirBackupFolderBridge
import local.example.raavu.backup.LockConfirmOutcome
import local.example.raavu.backup.SafBackupFolderBridge
import local.example.raavu.backup.SafChildEntry
import local.example.raavu.backup.SafDocumentOps
import local.example.raavu.backup.UnwrappedBackupKey
import local.example.raavu.engine.DeleteAllStatusInfo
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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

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

        // Copy second local file; wrong old digest on replace MUST return ERROR_FILE_CHANGED and leave both intact.
        val localSrc2 = File(tempFolder.root, "copy2.locked").apply { writeBytes("second-backup-bytes-updated".toByteArray()) }
        assertNull(bridge.copyLocalFile(localSrc2.absolutePath, ".ring-phone-2026-11-16.db.gz.tmp"))
        val digest2 = bridge.digestOf(".ring-phone-2026-11-16.db.gz.tmp")!!
        val bytes2 = localSrc2.length()
        assertEquals(
            BackupFolderCallbacks.ERROR_FILE_CHANGED,
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.db.gz.tmp", "0".repeat(64), digest2, bytes2)
        )
        assertEquals(digest1, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // Wrong expected new digest or size MUST fail BEFORE moving or deleting original!
        assertEquals(
            "new_file_mismatch",
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.db.gz.tmp", digest1, "f".repeat(64), bytes2)
        )
        assertEquals(digest1, bridge.digestOf("ring-phone-2026-11-16.db.gz"))
        assertEquals(
            "new_file_mismatch",
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.db.gz.tmp", digest1, digest2, bytes2 + 1)
        )
        assertEquals(digest1, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // Exact old + new digest & bytes succeeds and swaps atomically via staging without leaving staging files behind.
        assertNull(bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.db.gz.tmp", digest1, digest2, bytes2))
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

    @Test
    fun safBackupFolderBridgeTreatsListingFailureAsNotReadableAndDeletesEmptyDocsWhenOutputStreamIsNull() {
        val deletedHandles = mutableListOf<Any>()
        val createdNames = mutableListOf<String>()
        var failListing = true
        var failOpenOutputWithNull = false
        var failOpenOutputWithNoSpace = false
        var providerAppendsBin = false
        val docs = linkedMapOf<String, Pair<String, ByteArray>>()
        var nextId = 1

        val fakeOps = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry>? {
                if (failListing) return null
                return docs.entries.map { (id, pair) ->
                    SafChildEntry(id, id, pair.first, "application/octet-stream", pair.second.size.toLong())
                }
            }

            override fun queryDisplayName(handle: Any): String? = docs[handle as String]?.first

            override fun createDocument(mimeType: String, displayName: String): Any? {
                val id = "doc-${nextId++}"
                val actualName = if (providerAppendsBin) "$displayName.bin" else displayName
                docs[id] = actualName to ByteArray(0)
                createdNames.add(actualName)
                return id
            }

            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val existing = docs[id] ?: return null
                docs[id] = displayName to existing.second
                return id
            }

            override fun deleteDocument(handle: Any): Boolean {
                deletedHandles.add(handle)
                return docs.remove(handle as String) != null
            }

            override fun openInputStream(handle: Any): java.io.InputStream? {
                val bytes = docs[handle as String]?.second ?: return null
                return java.io.ByteArrayInputStream(bytes)
            }

            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                if (failOpenOutputWithNull) return null
                if (failOpenOutputWithNoSpace) {
                    return object : java.io.OutputStream() {
                        override fun write(b: Int) {
                            throw java.io.IOException("write failed: ENOSPC (No space left on device)")
                        }
                    }
                }
                val id = handle as String
                val name = docs[id]?.first ?: return null
                return object : java.io.ByteArrayOutputStream() {
                    override fun close() {
                        super.close()
                        docs[id] = name to toByteArray()
                    }
                }
            }

            override fun queryAssetLength(handle: Any): Long? = docs[handle as String]?.second?.size?.toLong()
        }

        val bridge = SafBackupFolderBridge(fakeOps)

        // 1. Listing failure MUST report MARKER_NOT_DOWNLOADED (never MARKER_ABSENT!).
        assertNull(bridge.listJson())
        assertEquals(
            "Listing failure must report MARKER_NOT_DOWNLOADED, never MARKER_ABSENT",
            BackupFolderCallbacks.MARKER_NOT_DOWNLOADED,
            bridge.readMarkerStatus()
        )

        // Missing local directory must also report MARKER_NOT_DOWNLOADED.
        val missingDir = File(tempFolder.root, "does-not-exist-folder")
        assertEquals(
            BackupFolderCallbacks.MARKER_NOT_DOWNLOADED,
            LocalDirBackupFolderBridge(missingDir).readMarkerStatus()
        )

        // 2. Listing succeeds on empty folder -> MARKER_ABSENT.
        failListing = false
        assertEquals(BackupFolderCallbacks.MARKER_ABSENT, bridge.readMarkerStatus())

        // 3. create() when openOutputStream returns null MUST delete the empty document it just created!
        failOpenOutputWithNull = true
        assertEquals("open_output_failed", bridge.create("roshi-ring-backups.json.tmp", "hello".toByteArray()))
        assertTrue("Empty document left behind after openOutputStream == null in create()", docs.isEmpty())
        assertEquals(1, deletedHandles.size)

        // 4. copyLocalFile() when openOutputStream returns null MUST also delete the empty document it just created!
        val srcFile = tempFolder.newFile("local-copy.bin").apply { writeBytes("payload".toByteArray()) }
        assertEquals(
            "open_output_failed",
            bridge.copyLocalFile(srcFile.absolutePath, ".ring-phone-2026-11-16.db.gz.tmp")
        )
        assertTrue("Empty document left behind after openOutputStream == null in copyLocalFile()", docs.isEmpty())
        assertEquals(2, deletedHandles.size)

        // 5. Out-of-space write deletes partial document and returns ERROR_NO_SPACE.
        failOpenOutputWithNull = false
        failOpenOutputWithNoSpace = true
        assertEquals(
            BackupFolderCallbacks.ERROR_NO_SPACE,
            bridge.copyLocalFile(srcFile.absolutePath, ".ring-phone-2026-11-16.db.gz.tmp")
        )
        assertTrue("Partial document left behind after ENOSPC", docs.isEmpty())
        assertEquals(3, deletedHandles.size)

        // 6. Provider silently appending .bin deletes the misnamed document and returns provider_renamed.
        failOpenOutputWithNoSpace = false
        providerAppendsBin = true
        assertEquals("provider_renamed", bridge.create(".roshi-ring-backups.json.tmp", "hi".toByteArray()))
        assertTrue("Misnamed document left behind", docs.isEmpty())
        assertEquals(4, deletedHandles.size)
    }

    @Test
    fun safReplaceRejectsMutatedNewFileAndRollsBackOriginalWithoutDeletingIt() {
        val docs = linkedMapOf<String, Pair<String, ByteArray>>()
        var nextId = 1
        var mutateSourceDuringRenameToTarget = false
        var failSwapRenameWithThrow = false
        var falseSuccessOnSwapRename = false
        var throwAfterStageMove = false

        val fakeOps = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> =
                docs.entries.map { (id, pair) ->
                    SafChildEntry(id, id, pair.first, "application/octet-stream", pair.second.size.toLong())
                }

            override fun queryDisplayName(handle: Any): String? = docs[handle as String]?.first

            override fun createDocument(mimeType: String, displayName: String): Any {
                val id = "doc-${nextId++}"
                docs[id] = displayName to ByteArray(0)
                return id
            }

            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val existing = docs[id] ?: return null
                if (throwAfterStageMove && displayName.contains(".replacing-")) {
                    throwAfterStageMove = false
                    docs[id] = displayName to existing.second
                    throw RuntimeException("simulated provider throw after moving target to staging")
                }
                if (failSwapRenameWithThrow && displayName == "ring-phone-2026-11-16.db.gz" && existing.first.endsWith(".tmp") && !existing.first.contains(".replacing-")) {
                    failSwapRenameWithThrow = false
                    throw RuntimeException("simulated provider throw during swap")
                }
                if (falseSuccessOnSwapRename && displayName == "ring-phone-2026-11-16.db.gz" && existing.first.endsWith(".tmp") && !existing.first.contains(".replacing-")) {
                    falseSuccessOnSwapRename = false
                    // Provider claims success (returns handle) without actually renaming!
                    return id
                }
                val bytes = if (mutateSourceDuringRenameToTarget && displayName == "ring-phone-2026-11-16.db.gz") {
                    mutateSourceDuringRenameToTarget = false
                    "corrupted-after-readback".toByteArray()
                } else {
                    existing.second
                }
                docs[id] = displayName to bytes
                return id
            }

            override fun deleteDocument(handle: Any): Boolean = docs.remove(handle as String) != null

            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }

            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                val id = handle as String
                val name = docs[id]?.first ?: return null
                return object : java.io.ByteArrayOutputStream() {
                    override fun close() {
                        super.close()
                        docs[id] = name to toByteArray()
                    }
                }
            }

            override fun queryAssetLength(handle: Any): Long? = docs[handle as String]?.second?.size?.toLong()
        }

        val bridge = SafBackupFolderBridge(fakeOps)
        val goodOriginal = "good-original-backup-bytes".toByteArray()
        val goodNew = "good-new-backup-bytes-12345".toByteArray()
        assertNull(bridge.create("ring-phone-2026-11-16.db.gz", goodOriginal))
        val oldDigest = bridge.digestOf("ring-phone-2026-11-16.db.gz")!!

        // 1. Source temp file mutated after read-back, BEFORE replace runs -> rejected before staging!
        assertNull(bridge.create(".ring-phone-2026-11-16.db.gz.tmp", goodNew))
        val expectedNewDigest = bridge.digestOf(".ring-phone-2026-11-16.db.gz.tmp")!!
        val expectedNewBytes = goodNew.size.toLong()
        val tmpId = docs.entries.first { it.value.first == ".ring-phone-2026-11-16.db.gz.tmp" }.key
        docs[tmpId] = ".ring-phone-2026-11-16.db.gz.tmp" to "mutated-before-replace".toByteArray()
        assertEquals(
            "new_file_mismatch",
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.db.gz.tmp", oldDigest, expectedNewDigest, expectedNewBytes)
        )
        assertEquals(oldDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // Restore goodNew bytes for the remaining fault-injection checks.
        docs[tmpId] = ".ring-phone-2026-11-16.db.gz.tmp" to goodNew

        // 2. Provider mutates bytes DURING swap rename -> final verify fails, original rolled back cleanly!
        mutateSourceDuringRenameToTarget = true
        assertEquals(
            "final_verify_failed",
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.db.gz.tmp", oldDigest, expectedNewDigest, expectedNewBytes)
        )
        assertEquals(
            "Original good backup must remain intact under targetName after final verification failure",
            oldDigest,
            bridge.digestOf("ring-phone-2026-11-16.db.gz")
        )

        // 3. Provider throws during swap rename -> original rolled back cleanly!
        assertNull(bridge.create(".ring-phone-2026-11-16.1.db.gz.tmp", goodNew))
        failSwapRenameWithThrow = true
        assertEquals(
            "swap_rename_failed",
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.1.db.gz.tmp", oldDigest, expectedNewDigest, expectedNewBytes)
        )
        assertEquals(oldDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // 4. Provider returns false success on swap rename (claims success without renaming) -> original rolled back cleanly!
        falseSuccessOnSwapRename = true
        assertEquals(
            "swap_rename_failed",
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.1.db.gz.tmp", oldDigest, expectedNewDigest, expectedNewBytes)
        )
        assertEquals(oldDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // 5. Provider throws on staging rename AFTER moving target to staging -> original rolled back cleanly!
        throwAfterStageMove = true
        assertEquals(
            "stage_rename_failed",
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.1.db.gz.tmp", oldDigest, expectedNewDigest, expectedNewBytes)
        )
        assertEquals(oldDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // 6. Clean replace with matching final bytes succeeds and deletes only the staged old copy!
        assertNull(
            bridge.replace("ring-phone-2026-11-16.db.gz", ".ring-phone-2026-11-16.1.db.gz.tmp", oldDigest, expectedNewDigest, expectedNewBytes)
        )
        assertEquals(expectedNewDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))
        assertTrue(docs.values.none { it.first.contains(".replacing-") })
    }

    @Test
    fun backupSequenceCountersResetAcrossProcessDeathAndPreserveWithinSameProcess() {
        val current = BackupRestoreUiState(settingsReloadSeq = 0L, restoreSuccessSeq = 0L)
        val livePid = "proc-live-1"

        // Same process (rotation): keep saved seqs so already-handled events don't re-fire.
        val sameProc = BackupAndRestoreHost.resolveRestoredSequences(
            savedProcessId = livePid,
            savedSettingsSeq = 2L,
            savedRestoreSeq = 1L,
            current = current,
            liveProcessId = livePid
        )
        assertEquals(2L to 1L, sameProc)

        // Different process (after Android reclaimed process): reset to fresh host's 0L so seq 1 & 2 aren't ignored!
        val newProc = BackupAndRestoreHost.resolveRestoredSequences(
            savedProcessId = "proc-dead-old",
            savedSettingsSeq = 2L,
            savedRestoreSeq = 1L,
            current = current,
            liveProcessId = livePid
        )
        assertEquals(0L to 0L, newProc)

        // Missing processId (older state): also reset safely to current host's seqs.
        val missingPid = BackupAndRestoreHost.resolveRestoredSequences(
            savedProcessId = null,
            savedSettingsSeq = 2L,
            savedRestoreSeq = 1L,
            current = current,
            liveProcessId = livePid
        )
        assertEquals(0L to 0L, missingPid)
    }

    @Test
    fun backupLastTextOverrideClearsWhenFreshSettingsLoadArrives() {
        BackupAndRestoreHost.resetForTest()
        try {
            BackupAndRestoreHost.setLastTextOverrideForTest("Today 09:30", seq = 2L)
            assertEquals("Today 09:30", BackupAndRestoreHost.currentState().backupLastTextOverride)

            // Stale settings load started before backup completed (seq 1 < 2) must NOT clear override.
            BackupAndRestoreHost.clearLastTextOverrideIfSuperseded(loadedAtBackupSeq = 1L)
            assertEquals("Today 09:30", BackupAndRestoreHost.currentState().backupLastTextOverride)

            // Fresh settings load started at or after seq 2 clears override so "Yesterday 09:30" wins!
            BackupAndRestoreHost.clearLastTextOverrideIfSuperseded(loadedAtBackupSeq = 2L)
            assertNull(BackupAndRestoreHost.currentState().backupLastTextOverride)
        } finally {
            BackupAndRestoreHost.resetForTest()
        }
    }

    @Test
    fun jcaBackupSealerCallbacksReportsOutOfMemorySeparatelyFromAuthFailure() {
        val oomSealer = JcaBackupSealerCallbacks(
            sealFn = { _, _, _ -> throw OutOfMemoryError("simulated seal OOM") },
            openFn = { _, _, _ -> throw OutOfMemoryError("simulated open OOM") }
        )
        assertNull(oomSealer.seal(ByteArray(4), ByteArray(32), ByteArray(4)))
        assertEquals(BackupSealerCallbacks.ERROR_OUT_OF_MEMORY, oomSealer.lastErrorCode())
        assertNull(oomSealer.open(ByteArray(4), ByteArray(32), ByteArray(4)))
        assertEquals(BackupSealerCallbacks.ERROR_OUT_OF_MEMORY, oomSealer.lastErrorCode())

        val authFailSealer = JcaBackupSealerCallbacks(
            sealFn = { _, _, _ -> ByteArray(16) },
            openFn = { _, _, _ -> throw BackupDecryptionException("bad tag") }
        )
        assertNotNull(authFailSealer.seal(ByteArray(4), ByteArray(32), ByteArray(4)))
        assertNull(authFailSealer.lastErrorCode())
        assertNull(authFailSealer.open(ByteArray(4), ByteArray(32), ByteArray(4)))
        assertEquals(BackupSealerCallbacks.ERROR_AUTH_FAILED, authFailSealer.lastErrorCode())
    }

    @Test
    fun unknownDeviceLockStatusIsTreatedAsUnavailableNeverNoLock() {
        val noKeyguardContext = object : ContextWrapper(null) {
            override fun getSystemService(name: String): Any? = null
        }
        assertEquals(DeviceLockStatus.UNKNOWN, DeviceLockPrompt.deviceLockStatus(noKeyguardContext))
        assertTrue(
            "Unknown lock status must never claim no screen lock is set",
            DeviceLockPrompt.isDeviceSecure(noKeyguardContext)
        )
        val outcome = DeviceLockPrompt.confirmBlocking(
            activityProvider = { null },
            context = noKeyguardContext,
            title = "Confirm",
            subtitle = "Confirm"
        )
        assertEquals(LockConfirmOutcome.UNAVAILABLE, outcome)
    }

    private class TestMemoryWrapBackend : BackupWrapBackend {
        private val keys = HashMap<String, ByteArray>()

        @Synchronized
        override fun containsKey(alias: String): Boolean = keys.containsKey(alias)

        @Synchronized
        override fun ensureKey(alias: String) {
            if (!keys.containsKey(alias)) {
                keys[alias] = ByteArray(32) { i -> (0x41 + i).toByte() }
            }
        }

        @Synchronized
        override fun wrap(alias: String, plainKey: ByteArray, aad: ByteArray): BackupWrapBackend.WrappedBlob {
            val k = keys[alias] ?: throw IllegalStateException("missing key")
            val iv = ByteArray(12) { i -> (0x10 + i).toByte() }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(k, "AES"), GCMParameterSpec(128, iv))
            if (aad.isNotEmpty()) cipher.updateAAD(aad)
            return BackupWrapBackend.WrappedBlob(iv, cipher.doFinal(plainKey))
        }

        @Synchronized
        override fun unwrap(alias: String, iv: ByteArray, cipherText: ByteArray, aad: ByteArray): ByteArray {
            val k = keys[alias] ?: throw IllegalStateException("missing key")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(k, "AES"), GCMParameterSpec(128, iv))
            if (aad.isNotEmpty()) cipher.updateAAD(aad)
            return cipher.doFinal(cipherText)
        }

        @Synchronized
        override fun deleteKey(alias: String) {
            keys.remove(alias)
        }
    }

    private fun selfAppContext(): Context = object : ContextWrapper(null) {
        override fun getApplicationContext(): Context = this
    }

    private fun awaitBackupIdlePrompt(): BackupRestoreUiState {
        val deadline = System.currentTimeMillis() + 5_000L
        while (System.currentTimeMillis() < deadline) {
            val s = BackupAndRestoreHost.currentState()
            if (!s.backupBusy && s.activePasswordPrompt != BackupPasswordPromptKind.NONE) return s
            Thread.sleep(10L)
        }
        return BackupAndRestoreHost.currentState()
    }

    @Test
    fun corruptBackupKeyFileGoesStraightToNewPasswordInBothStatusAndUnwrapBranches() {
        val storage = tempFolder.newFolder("corrupt-key-host")
        val dbPath = File(storage, "ring.db").absolutePath
        val ctx = selfAppContext()
        val prevFactory = BackupAndRestoreHost.keyStoreFactory
        try {
            // 1. status() branch with real damaged raavu-backup-key.json -> CREATE + backupKeyFileCorrupt=true
            BackupAndRestoreHost.resetForTest()
            val backend = TestMemoryWrapBackend()
            BackupAndRestoreHost.keyStoreFactory = { BackupKeyStore(backend) }
            File(storage, BackupKeyStore.KEY_FILE_NAME).writeText("{corrupt-backup-key")
            BackupAndRestoreHost.startBackupFlow(
                context = ctx, storageDir = storage, dbPath = dbPath,
                folderUriString = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true
            )
            val statusCorrupt = awaitBackupIdlePrompt()
            assertEquals(
                "Damaged raavu-backup-key.json in status() must go straight to CREATE (not dead-end REENTER)",
                BackupPasswordPromptKind.CREATE,
                statusCorrupt.activePasswordPrompt
            )
            assertTrue(
                "Damaged key file in status() must set backupKeyFileCorrupt=true so UI explains why",
                statusCorrupt.backupKeyFileCorrupt
            )

            // 1b. Non-corrupt keystore loss in status() still uses REENTER with backupKeyFileCorrupt=false.
            BackupAndRestoreHost.resetForTest()
            BackupAndRestoreHost.keyStoreFactory = {
                object : BackupKeyStoreAccess {
                    override fun status(storageDir: File) =
                        BackupKeyStore.KeyStatus.NeedsPasswordReentry(ByteArray(16), 600_000, "0011223344556677", fileCorrupt = false)
                    override fun unwrapForBackup(storageDir: File) = BackupKeyStore.UnwrapResult.NotSet
                    override fun setNewPassword(storageDir: File, password: CharArray, rounds: Int) = error("unused")
                    override fun reenterExistingPassword(storageDir: File, password: CharArray) = error("unused")
                    override fun deleteForErase(storageDir: File) = true
                }
            }
            BackupAndRestoreHost.startBackupFlow(
                context = ctx, storageDir = storage, dbPath = dbPath,
                folderUriString = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true
            )
            val statusKeystoreLost = awaitBackupIdlePrompt()
            assertEquals(BackupPasswordPromptKind.REENTER, statusKeystoreLost.activePasswordPrompt)
            assertFalse(statusKeystoreLost.backupKeyFileCorrupt)

            // 2. unwrapForBackup() branch returning fileCorrupt=true -> CREATE + backupKeyFileCorrupt=true
            BackupAndRestoreHost.resetForTest()
            BackupAndRestoreHost.keyStoreFactory = {
                object : BackupKeyStoreAccess {
                    override fun status(storageDir: File) =
                        BackupKeyStore.KeyStatus.Ready(ByteArray(16), 600_000, "0011223344556677")
                    override fun unwrapForBackup(storageDir: File) =
                        BackupKeyStore.UnwrapResult.NeedsPasswordReentry(null, null, null, fileCorrupt = true)
                    override fun setNewPassword(storageDir: File, password: CharArray, rounds: Int) = error("unused")
                    override fun reenterExistingPassword(storageDir: File, password: CharArray) = error("unused")
                    override fun deleteForErase(storageDir: File) = true
                }
            }
            BackupAndRestoreHost.startBackupFlow(
                context = ctx, storageDir = storage, dbPath = dbPath,
                folderUriString = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true
            )
            val unwrapCorrupt = awaitBackupIdlePrompt()
            assertEquals(
                "Damaged raavu-backup-key.json in unwrapForBackup() must go straight to CREATE",
                BackupPasswordPromptKind.CREATE,
                unwrapCorrupt.activePasswordPrompt
            )
            assertTrue(
                "Damaged key file in unwrapForBackup() must set backupKeyFileCorrupt=true",
                unwrapCorrupt.backupKeyFileCorrupt
            )

            // 2b. Non-corrupt keystore loss in unwrapForBackup() still uses REENTER with backupKeyFileCorrupt=false.
            BackupAndRestoreHost.resetForTest()
            BackupAndRestoreHost.keyStoreFactory = {
                object : BackupKeyStoreAccess {
                    override fun status(storageDir: File) =
                        BackupKeyStore.KeyStatus.Ready(ByteArray(16), 600_000, "0011223344556677")
                    override fun unwrapForBackup(storageDir: File) =
                        BackupKeyStore.UnwrapResult.NeedsPasswordReentry(ByteArray(16), 600_000, "0011223344556677", fileCorrupt = false)
                    override fun setNewPassword(storageDir: File, password: CharArray, rounds: Int) = error("unused")
                    override fun reenterExistingPassword(storageDir: File, password: CharArray) = error("unused")
                    override fun deleteForErase(storageDir: File) = true
                }
            }
            BackupAndRestoreHost.startBackupFlow(
                context = ctx, storageDir = storage, dbPath = dbPath,
                folderUriString = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true
            )
            val unwrapKeystoreLost = awaitBackupIdlePrompt()
            assertEquals(BackupPasswordPromptKind.REENTER, unwrapKeystoreLost.activePasswordPrompt)
            assertFalse(unwrapKeystoreLost.backupKeyFileCorrupt)
        } finally {
            BackupAndRestoreHost.keyStoreFactory = prevFactory
            BackupAndRestoreHost.resetForTest()
        }
    }

    @Test
    fun deleteAllWaitsForHeldPasswordSaveBeforeDeletingKeyAndReportsIncompleteOnTimeout() {
        val storage = tempFolder.newFolder("erase-waits-password-save")
        val dbPath = File(storage, "ring.db").absolutePath
        val ctx = selfAppContext()
        val prevFactory = BackupAndRestoreHost.keyStoreFactory
        try {
            // Part A: Hold a password save in flight, run erase, let save go -> erase waits, then
            // deletes BOTH raavu-backup-key.json and the Keystore key!
            BackupAndRestoreHost.resetForTest()
            val backendA = TestMemoryWrapBackend()
            val realStoreA = BackupKeyStore(backendA)
            val saveEnteredA = CountDownLatch(1)
            val releaseSaveA = CountDownLatch(1)
            BackupAndRestoreHost.keyStoreFactory = {
                object : BackupKeyStoreAccess by realStoreA {
                    override fun setNewPassword(storageDir: File, password: CharArray, rounds: Int): UnwrappedBackupKey {
                        saveEnteredA.countDown()
                        releaseSaveA.await(5, TimeUnit.SECONDS)
                        return realStoreA.setNewPasswordForTest(storageDir, password, 1000)
                    }
                }
            }
            BackupAndRestoreHost.submitNewBackupPassword(
                context = ctx, storageDir = storage, dbPath = dbPath,
                fallbackFolderUri = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true,
                saveFailedText = "failed", passwordChars = "synthetic-pw-a".toCharArray()
            )
            assertTrue("Password save must enter worker", saveEnteredA.await(5, TimeUnit.SECONDS))

            val eraseResultA = AtomicBoolean(false)
            val eraseDoneA = CountDownLatch(1)
            Thread {
                eraseResultA.set(
                    DeleteAllHost.eraseAndroidPlatformDataInternal(
                        storageDir = storage,
                        deleteRingKey = { true },
                        deleteBackupKey = { dir -> BackupAndRestoreHost.keyStoreFactory().deleteForErase(dir) },
                        releaseSafGrants = { true },
                        backupDrainTimeoutMs = 5_000L
                    )
                )
                eraseDoneA.countDown()
            }.start()

            // Give erase a moment to reach the barrier before releasing the held password save.
            Thread.sleep(150L)
            assertFalse("Erase must wait for held password save before completing", eraseDoneA.count == 0L)
            releaseSaveA.countDown()
            assertTrue("Erase should finish after save is released", eraseDoneA.await(5, TimeUnit.SECONDS))
            assertTrue("Erase should succeed once held save drained", eraseResultA.get())
            assertFalse(
                "raavu-backup-key.json must NOT remain after erase finishes",
                File(storage, BackupKeyStore.KEY_FILE_NAME).exists()
            )
            assertFalse(
                "Keystore wrap key must NOT remain after erase finishes",
                backendA.containsKey(BackupKeyStore.DEFAULT_KEY_ALIAS)
            )

            // Part B: If a password save stays blocked past the erase timeout, erase must return false
            // (so DeleteAllFlow surfaces "Not everything is deleted yet") instead of silent success,
            // and a retry once the save finishes cleans up both key file and Keystore key.
            BackupAndRestoreHost.resetForTest()
            val backendB = TestMemoryWrapBackend()
            val realStoreB = BackupKeyStore(backendB)
            val saveEnteredB = CountDownLatch(1)
            val releaseSaveB = CountDownLatch(1)
            BackupAndRestoreHost.keyStoreFactory = {
                object : BackupKeyStoreAccess by realStoreB {
                    override fun setNewPassword(storageDir: File, password: CharArray, rounds: Int): UnwrappedBackupKey {
                        saveEnteredB.countDown()
                        releaseSaveB.await(5, TimeUnit.SECONDS)
                        return realStoreB.setNewPasswordForTest(storageDir, password, 1000)
                    }
                }
            }
            BackupAndRestoreHost.submitNewBackupPassword(
                context = ctx, storageDir = storage, dbPath = dbPath,
                fallbackFolderUri = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true,
                saveFailedText = "failed", passwordChars = "synthetic-pw-b".toCharArray()
            )
            assertTrue("Second password save must enter worker", saveEnteredB.await(5, TimeUnit.SECONDS))

            val timedOutErase = DeleteAllHost.eraseAndroidPlatformDataInternal(
                storageDir = storage,
                deleteRingKey = { true },
                deleteBackupKey = { dir -> BackupAndRestoreHost.keyStoreFactory().deleteForErase(dir) },
                releaseSafGrants = { true },
                backupDrainTimeoutMs = 150L
            )
            assertFalse(
                "Erase must return false (reporting incomplete deletion) when backup thread is not idle in time",
                timedOutErase
            )

            releaseSaveB.countDown()
            val retryErase = DeleteAllHost.eraseAndroidPlatformDataInternal(
                storageDir = storage,
                deleteRingKey = { true },
                deleteBackupKey = { dir -> BackupAndRestoreHost.keyStoreFactory().deleteForErase(dir) },
                releaseSafGrants = { true },
                backupDrainTimeoutMs = 5_000L
            )
            assertTrue("Retry erase after save completes should succeed", retryErase)
            assertFalse(File(storage, BackupKeyStore.KEY_FILE_NAME).exists())
            assertFalse(backendB.containsKey(BackupKeyStore.DEFAULT_KEY_ALIAS))
        } finally {
            BackupAndRestoreHost.keyStoreFactory = prevFactory
            BackupAndRestoreHost.resetForTest()
        }
    }

    @Test
    fun deleteAllLiftsBackupEraseBlockOnlyWhenFinishedStatusHasBlocksWorkFalse() {
        val storage = tempFolder.newFolder("erase-lifts-block")
        val dbPath = File(storage, "ring.db").absolutePath
        val ctx = selfAppContext()
        val prevFactory = BackupAndRestoreHost.keyStoreFactory
        try {
            BackupAndRestoreHost.resetForTest()
            DeleteAllHost.clearCachedStatusForTest()
            val backend = TestMemoryWrapBackend()
            BackupAndRestoreHost.keyStoreFactory = { BackupKeyStore(backend) }

            fun status(state: String, blocksWork: Boolean) = DeleteAllStatusInfo(
                state = state,
                blocksWork = blocksWork,
                hidesApp = blocksWork,
                title = state,
                body = "",
                message = null,
                tryAgainLabel = "Try again",
                leftParts = emptyList()
            )

            // 1. Run a failed erase -> publish "failed" (blocksWork=true) -> backup MUST NOT start.
            assertFalse(
                DeleteAllHost.eraseAndroidPlatformDataInternal(
                    storageDir = storage,
                    deleteRingKey = { true },
                    deleteBackupKey = { false },
                    releaseSafGrants = { true },
                    backupDrainTimeoutMs = 5_000L
                )
            )
            DeleteAllHost.publish(status("failed", blocksWork = true))
            BackupAndRestoreHost.startBackupFlow(
                context = ctx, storageDir = storage, dbPath = dbPath,
                folderUriString = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true
            )
            Thread.sleep(150L)
            assertEquals(
                "Backup must stay blocked after a failed erase",
                BackupPasswordPromptKind.NONE,
                BackupAndRestoreHost.currentState().activePasswordPrompt
            )

            // 2. Run a clean erase (Process 1 reaching close_raavu, blocksWork=true) -> MUST STILL stay blocked.
            assertTrue(
                DeleteAllHost.eraseAndroidPlatformDataInternal(
                    storageDir = storage,
                    deleteRingKey = { true },
                    deleteBackupKey = { dir -> BackupAndRestoreHost.keyStoreFactory().deleteForErase(dir) },
                    releaseSafGrants = { true },
                    backupDrainTimeoutMs = 5_000L
                )
            )
            DeleteAllHost.publish(status("close_raavu", blocksWork = true))
            BackupAndRestoreHost.startBackupFlow(
                context = ctx, storageDir = storage, dbPath = dbPath,
                folderUriString = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true
            )
            Thread.sleep(150L)
            assertEquals(
                "Backup must stay blocked at close_raavu",
                BackupPasswordPromptKind.NONE,
                BackupAndRestoreHost.currentState().activePasswordPrompt
            )

            // 3. Publish finished state ("none", blocksWork=false) -> block MUST lift so backup starts!
            DeleteAllHost.publish(status("none", blocksWork = false))
            BackupAndRestoreHost.startBackupFlow(
                context = ctx, storageDir = storage, dbPath = dbPath,
                folderUriString = "file:///tmp/backups", tzId = "America/Chicago",
                use24h = true, localeId = "en-US", allowLocal = true
            )
            val afterFinish = awaitBackupIdlePrompt()
            assertEquals(
                "Backup must start once DeleteAllHost publishes finished status (blocksWork=false)",
                BackupPasswordPromptKind.CREATE,
                afterFinish.activePasswordPrompt
            )
        } finally {
            BackupAndRestoreHost.keyStoreFactory = prevFactory
            BackupAndRestoreHost.resetForTest()
            DeleteAllHost.clearCachedStatusForTest()
        }
    }
}
