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
        val setAsideCandidates = arrayOf(
            "ring-phone-2026-11-16.set-aside-1.db.gz",
            "ring-phone-2026-11-16.set-aside-2.db.gz"
        )
        val localSrc2 = File(tempFolder.root, "copy2.locked").apply { writeBytes("second-backup-bytes-updated".toByteArray()) }
        assertNull(bridge.copyLocalFile(localSrc2.absolutePath, ".ring-phone-2026-11-16.db.gz.tmp"))
        val digest2 = bridge.digestOf(".ring-phone-2026-11-16.db.gz.tmp")!!
        val bytes2 = localSrc2.length()
        assertEquals(
            BackupFolderCallbacks.ERROR_FILE_CHANGED,
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.db.gz.tmp",
                "0".repeat(64),
                digest2,
                bytes2,
                setAsideCandidates
            )
        )
        assertEquals(digest1, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // Wrong expected new digest or size MUST fail BEFORE moving or deleting original!
        assertEquals(
            "new_file_mismatch",
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.db.gz.tmp",
                digest1,
                "f".repeat(64),
                bytes2,
                setAsideCandidates
            )
        )
        assertEquals(digest1, bridge.digestOf("ring-phone-2026-11-16.db.gz"))
        assertEquals(
            "new_file_mismatch",
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.db.gz.tmp",
                digest1,
                digest2,
                bytes2 + 1,
                setAsideCandidates
            )
        )
        assertEquals(digest1, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // copyToLocalFile enforces maxBytes cap and copies exact bytes when within limit.
        val copiedOut = File(tempFolder.root, "copied-out.locked")
        assertEquals("too_large", bridge.copyToLocalFile("ring-phone-2026-11-16.db.gz", copiedOut.absolutePath, 4L))
        assertNull(bridge.copyToLocalFile("ring-phone-2026-11-16.db.gz", copiedOut.absolutePath, 1024L))
        assertArrayEquals(localSrc1.readBytes(), copiedOut.readBytes())

        // Exact old + new digest & bytes succeeds and swaps via visible set-aside without leaving extra files behind.
        assertNull(
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.db.gz.tmp",
                digest1,
                digest2,
                bytes2,
                setAsideCandidates
            )
        )
        assertEquals(digest2, bridge.digestOf("ring-phone-2026-11-16.db.gz"))
        assertEquals(localSrc2.length(), bridge.sizeOf("ring-phone-2026-11-16.db.gz"))
        assertFalse(File(dir, ".ring-phone-2026-11-16.db.gz.tmp").exists())
        assertTrue(dir.listFiles()!!.none { it.name.contains(".replacing-") || it.name.contains(".set-aside-") })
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
                if (throwAfterStageMove && displayName.contains(".set-aside-")) {
                    throwAfterStageMove = false
                    docs[id] = displayName to existing.second
                    throw RuntimeException("simulated provider throw after moving target to visible set-aside")
                }
                if (failSwapRenameWithThrow && displayName == "ring-phone-2026-11-16.db.gz" && existing.first.endsWith(".tmp")) {
                    failSwapRenameWithThrow = false
                    throw RuntimeException("simulated provider throw during swap")
                }
                if (falseSuccessOnSwapRename && displayName == "ring-phone-2026-11-16.db.gz" && existing.first.endsWith(".tmp")) {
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
        val setAsideCandidates = arrayOf(
            "ring-phone-2026-11-16.set-aside-1.db.gz",
            "ring-phone-2026-11-16.set-aside-2.db.gz"
        )
        val goodOriginal = "good-original-backup-bytes".toByteArray()
        val goodNew = "good-new-backup-bytes-12345".toByteArray()
        assertNull(bridge.create("ring-phone-2026-11-16.db.gz", goodOriginal))
        val oldDigest = bridge.digestOf("ring-phone-2026-11-16.db.gz")!!

        // copyToLocalFile enforces maxBytes cap and copies exact bytes when within limit.
        val safCopyOut = File(tempFolder.root, "saf-copy-out.locked")
        assertEquals("too_large", bridge.copyToLocalFile("ring-phone-2026-11-16.db.gz", safCopyOut.absolutePath, 4L))
        assertNull(bridge.copyToLocalFile("ring-phone-2026-11-16.db.gz", safCopyOut.absolutePath, 1024L))
        assertArrayEquals(goodOriginal, safCopyOut.readBytes())

        // 1. Source temp file mutated after read-back, BEFORE replace runs -> rejected before staging!
        assertNull(bridge.create(".ring-phone-2026-11-16.db.gz.tmp", goodNew))
        val expectedNewDigest = bridge.digestOf(".ring-phone-2026-11-16.db.gz.tmp")!!
        val expectedNewBytes = goodNew.size.toLong()
        val tmpId = docs.entries.first { it.value.first == ".ring-phone-2026-11-16.db.gz.tmp" }.key
        docs[tmpId] = ".ring-phone-2026-11-16.db.gz.tmp" to "mutated-before-replace".toByteArray()
        assertEquals(
            "new_file_mismatch",
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.db.gz.tmp",
                oldDigest,
                expectedNewDigest,
                expectedNewBytes,
                setAsideCandidates
            )
        )
        assertEquals(oldDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // Restore goodNew bytes for the remaining fault-injection checks.
        docs[tmpId] = ".ring-phone-2026-11-16.db.gz.tmp" to goodNew

        // 2. Provider mutates bytes DURING swap rename -> final verify fails, original rolled back cleanly!
        mutateSourceDuringRenameToTarget = true
        assertEquals(
            "final_verify_failed",
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.db.gz.tmp",
                oldDigest,
                expectedNewDigest,
                expectedNewBytes,
                setAsideCandidates
            )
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
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.1.db.gz.tmp",
                oldDigest,
                expectedNewDigest,
                expectedNewBytes,
                setAsideCandidates
            )
        )
        assertEquals(oldDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // 4. Provider returns false success on swap rename (claims success without renaming) -> original rolled back cleanly!
        falseSuccessOnSwapRename = true
        assertEquals(
            "swap_rename_failed",
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.1.db.gz.tmp",
                oldDigest,
                expectedNewDigest,
                expectedNewBytes,
                setAsideCandidates
            )
        )
        assertEquals(oldDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // 5. Provider throws on staging rename AFTER moving target to visible set-aside -> original rolled back cleanly!
        throwAfterStageMove = true
        assertEquals(
            "stage_rename_failed",
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.1.db.gz.tmp",
                oldDigest,
                expectedNewDigest,
                expectedNewBytes,
                setAsideCandidates
            )
        )
        assertEquals(oldDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))

        // 6. Clean replace with matching final bytes succeeds and deletes only the verified old copy!
        assertNull(
            bridge.replace(
                "ring-phone-2026-11-16.db.gz",
                ".ring-phone-2026-11-16.1.db.gz.tmp",
                oldDigest,
                expectedNewDigest,
                expectedNewBytes,
                setAsideCandidates
            )
        )
        assertEquals(expectedNewDigest, bridge.digestOf("ring-phone-2026-11-16.db.gz"))
        assertTrue(docs.values.none { it.first.contains(".replacing-") || it.first.contains(".set-aside-") })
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

    @Test
    fun safReplaceNeverMovesOrDeletesForeignFileWhenTargetAppearsMidSwap() {
        val oldBytes = "original-good-backup-bytes".toByteArray(StandardCharsets.UTF_8)
        val newBytes = "fresh-replacement-backup-bytes".toByteArray(StandardCharsets.UTF_8)
        val foreignBytes = "unrelated-important-user-document".toByteArray(StandardCharsets.UTF_8)

        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        val oldDigest = sha256(oldBytes)
        val newDigest = sha256(newBytes)
        val docs = LinkedHashMap<String, Pair<String, ByteArray>>()
        docs["doc-old"] = "ring-phone-2026-11-16.db.gz" to oldBytes.copyOf()
        docs["doc-tmp"] = ".ring-phone-2026-11-16.db.gz.tmp" to newBytes.copyOf()
        var foreignInserted = false

        val fakeOps = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> =
                docs.entries.map { (id, pair) ->
                    SafChildEntry(id, id, pair.first, "application/octet-stream", pair.second.size.toLong())
                }
            override fun queryDisplayName(handle: Any): String? = docs[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val existing = docs[id] ?: return null
                // When our new temp tries to move to today's name, a foreign document has appeared
                // under today's name and the rename fails (and any attempt to rename the foreign doc also fails).
                if (id == "doc-tmp" && displayName == "ring-phone-2026-11-16.db.gz") {
                    if (!foreignInserted) {
                        foreignInserted = true
                        docs["doc-foreign"] = "ring-phone-2026-11-16.db.gz" to foreignBytes.copyOf()
                    }
                    return null
                }
                if (id == "doc-foreign") {
                    return null
                }
                docs[id] = displayName to existing.second
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = docs[handle as String]?.second?.size?.toLong()
        }

        val setAsideCandidates = arrayOf(
            "ring-phone-2026-11-16.set-aside-1.db.gz",
            "ring-phone-2026-11-16.set-aside-2.db.gz"
        )
        val bridge = SafBackupFolderBridge(fakeOps)
        val err = bridge.replace(
            targetName = "ring-phone-2026-11-16.db.gz",
            fromName = ".ring-phone-2026-11-16.db.gz.tmp",
            expectedOldDigest = oldDigest,
            expectedNewDigest = newDigest,
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = setAsideCandidates
        )
        assertEquals(
            "replace must fail with kept_as:<setAsideName> when foreign document occupies today's name",
            "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}ring-phone-2026-11-16.set-aside-1.db.gz",
            err
        )
        assertTrue(
            "Foreign document under today's name must NEVER be deleted by rollback",
            docs.containsKey("doc-foreign")
        )
        assertEquals(
            "Foreign document must stay under its own name untouched",
            "ring-phone-2026-11-16.db.gz",
            docs["doc-foreign"]?.first
        )
        assertArrayEquals(
            "Foreign document bytes must remain intact",
            foreignBytes,
            docs["doc-foreign"]?.second
        )
        assertTrue(
            "Original backup must stay visibly under a set-aside name (never hidden .replacing-)",
            docs["doc-old"]?.first == "ring-phone-2026-11-16.set-aside-1.db.gz"
        )
        assertArrayEquals(oldBytes, docs["doc-old"]?.second)

        // Case 2 (SAF): Foreign file replaces set-aside-1 before Step R7 delete -> NEVER deleted!
        val docs2 = LinkedHashMap<String, Pair<String, ByteArray>>()
        docs2["doc-old"] = "ring-phone-2026-11-16.db.gz" to oldBytes.copyOf()
        docs2["doc-tmp"] = ".ring-phone-2026-11-16.db.gz.tmp" to newBytes.copyOf()
        val fakeOps2 = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> =
                docs2.entries.map { (id, pair) ->
                    SafChildEntry(id, id, pair.first, "application/octet-stream", pair.second.size.toLong())
                }
            override fun queryDisplayName(handle: Any): String? = docs2[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val existing = docs2[id] ?: return null
                docs2[id] = displayName to existing.second
                if (id == "doc-tmp" && displayName == "ring-phone-2026-11-16.db.gz") {
                    // Simulate another process replacing set-aside-1 with an unrelated file right before R7 delete!
                    docs2.remove("doc-old")
                    docs2["doc-foreign-at-set-aside"] =
                        "ring-phone-2026-11-16.set-aside-1.db.gz" to foreignBytes.copyOf()
                }
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs2.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs2[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = docs2[handle as String]?.second?.size?.toLong()
        }
        val bridge2 = SafBackupFolderBridge(fakeOps2)
        assertNull(
            bridge2.replace(
                targetName = "ring-phone-2026-11-16.db.gz",
                fromName = ".ring-phone-2026-11-16.db.gz.tmp",
                expectedOldDigest = oldDigest,
                expectedNewDigest = newDigest,
                expectedNewBytes = newBytes.size.toLong(),
                setAsideCandidates = setAsideCandidates
            )
        )
        assertTrue(
            "Foreign document at set-aside-1 must NEVER be deleted in Step R7",
            docs2.containsKey("doc-foreign-at-set-aside")
        )
        assertArrayEquals(foreignBytes, docs2["doc-foreign-at-set-aside"]?.second)

        // Case 3 (LocalDir): Foreign file appears at targetName after staging -> untouched, kept_as:<setAside>!
        val localDir1 = tempFolder.newFolder("local-foreign-target")
        val localBridge1 = LocalDirBackupFolderBridge(localDir1)
        assertNull(localBridge1.create("ring-phone-2026-11-16.db.gz", oldBytes))
        assertNull(localBridge1.create(".ring-phone-2026-11-16.db.gz.tmp", newBytes))
        localBridge1.onAfterStageForTest = {
            File(localDir1, "ring-phone-2026-11-16.db.gz").writeBytes(foreignBytes)
        }
        val localErr1 = localBridge1.replace(
            targetName = "ring-phone-2026-11-16.db.gz",
            fromName = ".ring-phone-2026-11-16.db.gz.tmp",
            expectedOldDigest = oldDigest,
            expectedNewDigest = newDigest,
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = setAsideCandidates
        )
        assertEquals(
            "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}ring-phone-2026-11-16.set-aside-1.db.gz",
            localErr1
        )
        assertArrayEquals(foreignBytes, File(localDir1, "ring-phone-2026-11-16.db.gz").readBytes())
        assertArrayEquals(oldBytes, File(localDir1, "ring-phone-2026-11-16.set-aside-1.db.gz").readBytes())

        // Case 4 (LocalDir): Foreign file replaces set-aside-1 before Step R7 delete -> NEVER deleted!
        val localDir2 = tempFolder.newFolder("local-foreign-set-aside")
        val localBridge2 = LocalDirBackupFolderBridge(localDir2)
        assertNull(localBridge2.create("ring-phone-2026-11-16.db.gz", oldBytes))
        assertNull(localBridge2.create(".ring-phone-2026-11-16.db.gz.tmp", newBytes))
        localBridge2.onBeforeDeleteOldForTest = { setAside ->
            val f = File(localDir2, setAside)
            f.delete()
            f.writeBytes(foreignBytes)
        }
        assertNull(
            localBridge2.replace(
                targetName = "ring-phone-2026-11-16.db.gz",
                fromName = ".ring-phone-2026-11-16.db.gz.tmp",
                expectedOldDigest = oldDigest,
                expectedNewDigest = newDigest,
                expectedNewBytes = newBytes.size.toLong(),
                setAsideCandidates = setAsideCandidates
            )
        )
        assertTrue(File(localDir2, "ring-phone-2026-11-16.set-aside-1.db.gz").isFile)
        assertArrayEquals(foreignBytes, File(localDir2, "ring-phone-2026-11-16.set-aside-1.db.gz").readBytes())
        assertArrayEquals(newBytes, File(localDir2, "ring-phone-2026-11-16.db.gz").readBytes())
    }

    @Test
    fun resetDamagedBackupConfigKeepsFolderAndGrantWhenSettingsBecomeReadable() {
        val ctx = object : ContextWrapper(null) {
            override fun getApplicationContext(): Context = this
        }
        val storage = tempFolder.newFolder("d2-reset-grant")
        fun makeSnapshot(hasFolder: Boolean, folderUri: String?, problemCode: String?): local.example.raavu.engine.SettingsSnapshot {
            val uriJson = if (folderUri == null) "null" else "\"$folderUri\""
            val folderNameJson = if (hasFolder) "\"Backups\"" else "null"
            val problemJson = if (problemCode == null) "null" else "\"$problemCode\""
            val json = """
                {
                  "ok": true,
                  "data": {
                    "settingsTitle": "Settings", "settingsProblemCode": null, "settingsProblemMessage": null,
                    "canSaveSettings": true, "privacyMode": false, "compactDashboard": true, "foldCards": true,
                    "sameOrderAllDay": false, "hideStress": false, "hideCalories": false,
                    "effectiveUnits": "metric", "effectiveLook": "ambient", "wakeMinute": 480,
                    "ownSleepNeedMinutes": null, "tourSeen": true,
                    "mornings": {
                      "title": "Mornings", "wakeTitle": "Wake-up time", "wakeMinute": 480,
                      "wakeValueLabel": "08:00", "wakeNote": "", "wakeChoices": [],
                      "sleepNeedTitle": "Sleep need", "sleepNeedMinutes": null,
                      "sleepNeedValueLabel": "Default", "sleepNeedFooter": "", "sleepNeedChoices": []
                    },
                    "display": {
                      "title": "Display", "unitsTitle": "Units", "effectiveUnits": "metric", "unitsChoices": [],
                      "lookTitle": "Look", "effectiveLook": "ambient", "lookNote": "", "lookChoices": [],
                      "compactTitle": "Compact", "compactDashboard": true, "foldCardsTitle": "Fold", "foldCards": true,
                      "sameOrderTitle": "Same order", "sameOrderNote": "", "sameOrderAllDay": false,
                      "hideStressTitle": "Hide stress", "hideStress": false, "hideCaloriesTitle": "Hide cal", "hideCalories": false,
                      "privacyModeTitle": "Privacy", "privacyModeNote": "", "privacyMode": false, "footer": ""
                    },
                    "backups": {
                      "title": "Your backups", "hasFolder": $hasFolder, "folderUri": $uriJson, "folderName": $folderNameJson,
                      "folderLabel": "Folder", "lastBackupLabel": "Last backup", "lastBackupText": "Not yet",
                      "databaseBytes": 0, "canBackUp": true, "hasRingData": true,
                      "configProblemCode": $problemJson, "configProblemMessage": null, "canResetConfig": false,
                      "chooseFolderLabel": "Choose", "chooseAnotherLabel": "Choose another",
                      "backUpNowLabel": "Back up now", "savingLabel": "Saving…", "stopLabel": "Stop",
                      "stopTitle": "Stop?", "stopMessage": "", "stopConfirmLabel": "Stop", "stopCancelLabel": "Cancel",
                      "alertTitle": "", "alertMessage": "", "alertChooseLabel": "Choose", "alertCancelLabel": "Cancel",
                      "footer": "", "passwordCreateTitle": "", "passwordCreateBody": "", "passwordLabel": "",
                      "passwordConfirmLabel": "", "passwordSaveButton": "", "passwordTooShort": "",
                      "passwordMismatch": "", "passwordSaveFailed": "", "passwordReenterTitle": "",
                      "passwordReenterBody": "", "passwordReenterButton": "", "passwordReenterWrong": "",
                      "passwordUseNewButton": "", "restoreButtonTitle": "", "restoreWorkingLabel": "",
                      "restoreConfirmTitle": "", "restoreConfirmMessage": "", "restoreConfirmChooseLabel": "",
                      "restoreConfirmCancelLabel": "", "restoreUnlockReason": "", "restoreNoScreenLockNote": "",
                      "restoreNotConfirmed": "", "restorePasswordTitle": "", "restorePasswordBody": "",
                      "restorePasswordButton": "", "restoreCopyFailed": ""
                    },
                    "deleteAll": {
                      "title": "Delete", "intro": "", "staysHeader": "", "stays": [], "buttonLabel": "",
                      "confirmTitle": "", "confirmMessage": "", "confirmButtonLabel": "", "cancelLabel": "",
                      "unlockReason": "", "noScreenLockNote": "", "workingLabel": ""
                    },
                    "about": { "title": "About", "versionLabel": "Version", "versionText": "0.7.5", "whatRaavuCanDoLabel": "", "paragraphs": [] },
                    "setup": {
                      "isShown": false, "step": null, "phase": "ready", "title": "", "promise": "",
                      "notMedical": "", "question": "", "supported": "", "yesLabel": "", "noLabel": "",
                      "backLabel": "", "laterLabel": "", "chooseAnotherLabel": "", "chooseAnotherTitle": "",
                      "chooseAnotherNote": "", "keepSavedLabel": "", "pairedFirstNote": "", "steps": [],
                      "beforeTheSearch": "", "changesTitle": "", "changes": [], "exactChangesLabel": "",
                      "exactChangesLines": [], "onlyYours": "", "keepClose": "", "searchButtonLabel": null,
                      "allowBluetoothTitle": "", "allowBluetoothHow": "", "openSettingsLabel": "",
                      "bluetoothRefused": false, "ringSavedLabel": "", "firstSyncRunning": false,
                      "firstSyncDone": false, "firstSyncOffersSync": false, "firstSyncReadInWhole": false,
                      "firstSyncUnfinishedLine": "", "firstSyncDetailsLabel": "", "firstSyncResultLines": [],
                      "firstSyncRunningNote": "", "firstSyncProblemText": null, "firstSyncNeedsSettingsButton": false,
                      "nextLines": [], "goOnLabel": "", "syncAgainLabel": "", "doneLabel": "",
                      "openWithoutRingLabel": "", "haveRingLabel": ""
                    },
                    "exampleMorning": {
                      "title": "", "label": "", "openLabel": "", "readiness": 80, "readinessBand": "",
                      "sleep": 80, "sleepBand": "", "activity": 50, "activityBand": "",
                      "comparedWithYou": "", "note": "", "nightTitle": "", "night": [], "usual": ""
                    },
                    "tour": {
                      "title": "", "staysIn": "", "nextLabel": "", "skipLabel": "", "newsTitle": "",
                      "seeAllLabel": "", "currentPage": 0, "positionLabel": "", "pages": [], "unseenFeatures": []
                    },
                    "privacyCover": { "title": "", "detail": "", "symbol": "eye.slash" }
                  }
                }
            """.trimIndent()
            return (SettingsJsonParser.parseSettingsSnapshot(json) as EngineResult.Success).data
        }

        val prevUpdate = BackupAndRestoreHost.updateSettingsForReset
        val prevRelease = BackupAndRestoreHost.releaseUnusedTreePermissions
        val recordedKeepUris = mutableListOf<String?>()
        try {
            BackupAndRestoreHost.resetForTest()
            BackupAndRestoreHost.releaseUnusedTreePermissions = { _, keepUri ->
                recordedKeepUris.add(keepUri)
                true
            }

            // 1. Config turned out readable after all and kept its folder -> MUST keep that folder's SAF grant!
            val keptUri = "content://com.android.externalstorage.documents/tree/primary%3ABackups"
            BackupAndRestoreHost.updateSettingsForReset = { _, _ ->
                EngineResult.Success(makeSnapshot(hasFolder = true, folderUri = keptUri, problemCode = null))
            }
            val latch1 = CountDownLatch(1)
            val l1: (BackupRestoreUiState) -> Unit = { if (!it.backupBusy && it.settingsReloadSeq >= 1L) latch1.countDown() }
            BackupAndRestoreHost.addListener(l1)
            try {
                BackupAndRestoreHost.resetDamagedBackupConfig(ctx, storage)
                assertTrue("Timed out waiting for readable reset", latch1.await(5, TimeUnit.SECONDS))
            } finally {
                BackupAndRestoreHost.removeListener(l1)
            }
            assertEquals("Readable config must preserve its folder's persisted SAF grant", listOf<String?>(keptUri), recordedKeepUris)

            // 2. Config truly reset (no folder) -> releases all grants (keepUri == null).
            recordedKeepUris.clear()
            BackupAndRestoreHost.updateSettingsForReset = { _, _ ->
                EngineResult.Success(makeSnapshot(hasFolder = false, folderUri = null, problemCode = null))
            }
            val latch2 = CountDownLatch(1)
            val l2: (BackupRestoreUiState) -> Unit = { if (!it.backupBusy && it.settingsReloadSeq >= 2L) latch2.countDown() }
            BackupAndRestoreHost.addListener(l2)
            try {
                BackupAndRestoreHost.resetDamagedBackupConfig(ctx, storage)
                assertTrue("Timed out waiting for fresh reset", latch2.await(5, TimeUnit.SECONDS))
            } finally {
                BackupAndRestoreHost.removeListener(l2)
            }
            assertEquals("Freshly reset config should release all persisted grants", listOf<String?>(null), recordedKeepUris)

            // 3. Snapshot still reports configProblemCode -> must NOT release grants!
            recordedKeepUris.clear()
            BackupAndRestoreHost.updateSettingsForReset = { _, _ ->
                EngineResult.Success(makeSnapshot(hasFolder = false, folderUri = null, problemCode = "config_damaged"))
            }
            val latch3 = CountDownLatch(1)
            val l3: (BackupRestoreUiState) -> Unit = { if (!it.backupBusy && it.settingsReloadSeq >= 3L) latch3.countDown() }
            BackupAndRestoreHost.addListener(l3)
            try {
                BackupAndRestoreHost.resetDamagedBackupConfig(ctx, storage)
                assertTrue("Timed out waiting for damaged-still reset", latch3.await(5, TimeUnit.SECONDS))
            } finally {
                BackupAndRestoreHost.removeListener(l3)
            }
            assertTrue("Must not release grants when snapshot still has a config problem", recordedKeepUris.isEmpty())
        } finally {
            BackupAndRestoreHost.updateSettingsForReset = prevUpdate
            BackupAndRestoreHost.releaseUnusedTreePermissions = prevRelease
            BackupAndRestoreHost.resetForTest()
        }
    }

    @Test
    fun backupSavingIsFalseDuringResetStopAndFolderCheckAndTrueOnlyWhileSaving() {
        val ctx = selfAppContext()
        val storage = tempFolder.newFolder("add4-saving-flag")
        val folderDir = tempFolder.newFolder("add4-folder")
        val dbPath = File(storage, "ring.db").absolutePath
        val prevUpdate = BackupAndRestoreHost.updateSettingsForReset
        val prevStop = BackupAndRestoreHost.stopBackupsCall
        val prevCheck = BackupAndRestoreHost.checkBackupFolderCall
        val prevRun = BackupAndRestoreHost.runBackupCall
        val prevBridge = BackupAndRestoreHost.folderBridgeFactory
        val prevRelease = BackupAndRestoreHost.releaseUnusedTreePermissions
        val prevKeys = BackupAndRestoreHost.keyStoreFactory
        try {
            BackupAndRestoreHost.resetForTest()
            BackupAndRestoreHost.releaseUnusedTreePermissions = { _, _ -> true }
            BackupAndRestoreHost.folderBridgeFactory = { _, _, _ -> LocalDirBackupFolderBridge(folderDir) }

            // 1. Starting backup settings again -> backupBusy=true, backupSaving=false!
            val resetEntered = CountDownLatch(1)
            val resetRelease = CountDownLatch(1)
            BackupAndRestoreHost.updateSettingsForReset = { _, _ ->
                resetEntered.countDown()
                assertTrue(resetRelease.await(5, TimeUnit.SECONDS))
                EngineResult.Failure(local.example.raavu.engine.EngineError("done", "done"))
            }
            BackupAndRestoreHost.resetDamagedBackupConfig(ctx, storage)
            assertTrue(resetEntered.await(5, TimeUnit.SECONDS))
            val duringReset = BackupAndRestoreHost.currentState()
            assertTrue("Buttons must be disabled while backup settings start again", duringReset.backupBusy)
            assertFalse("Must NOT show 'Saving a backup...' while backup settings start again", duringReset.backupSaving)
            resetRelease.countDown()
            BackupAndRestoreHost.resetForTest()

            // 2. Stopping backups -> backupBusy=true, backupSaving=false!
            val stopEntered = CountDownLatch(1)
            val stopRelease = CountDownLatch(1)
            BackupAndRestoreHost.stopBackupsCall = { _ ->
                stopEntered.countDown()
                assertTrue(stopRelease.await(5, TimeUnit.SECONDS))
                EngineResult.Success(local.example.raavu.engine.BackupStopResult(stopped = true, message = null))
            }
            BackupAndRestoreHost.stopBackupsNow(ctx, storage)
            assertTrue(stopEntered.await(5, TimeUnit.SECONDS))
            val duringStop = BackupAndRestoreHost.currentState()
            assertTrue("Buttons must be disabled while stopping backups", duringStop.backupBusy)
            assertFalse("Must NOT show 'Saving a backup...' while stopping backups", duringStop.backupSaving)
            stopRelease.countDown()
            BackupAndRestoreHost.resetForTest()

            // 3. Checking a newly picked folder -> backupBusy=true, backupSaving=false!
            val checkEntered = CountDownLatch(1)
            val checkRelease = CountDownLatch(1)
            BackupAndRestoreHost.checkBackupFolderCall = { _, _, _, _, _, _ ->
                checkEntered.countDown()
                assertTrue(checkRelease.await(5, TimeUnit.SECONDS))
                EngineResult.Success(
                    local.example.raavu.engine.BackupFolderCheckResult(
                        accepted = false,
                        folderName = null,
                        problemCode = "other_owner",
                        problemMessage = "Can't confirm.",
                        readyForBackup = false,
                        hasRingData = true
                    )
                )
            }
            BackupAndRestoreHost.handlePickedBackupFolderUri(
                appCtx = ctx,
                storageDir = storage,
                dbPath = dbPath,
                uriString = "file://${folderDir.absolutePath}",
                folderNameProvider = { "Backups" },
                releaseIfRejected = {},
                tzId = "America/Chicago",
                use24h = true,
                localeId = "en-US",
                allowLocal = true
            )
            assertTrue(checkEntered.await(5, TimeUnit.SECONDS))
            val duringCheck = BackupAndRestoreHost.currentState()
            assertTrue("Buttons must be disabled while checking a folder", duringCheck.backupBusy)
            assertFalse("Must NOT show 'Saving a backup...' while checking a folder", duringCheck.backupSaving)
            checkRelease.countDown()
            BackupAndRestoreHost.resetForTest()

            // 4. Actually saving a backup -> backupBusy=true AND backupSaving=true (then both false when done)!
            val saveEntered = CountDownLatch(1)
            val saveRelease = CountDownLatch(1)
            val fakeKey = ByteArray(32) { 0x11 }
            val fakeSalt = ByteArray(16) { 0x22 }
            BackupAndRestoreHost.keyStoreFactory = {
                object : BackupKeyStoreAccess {
                    override fun status(storageDir: File) =
                        BackupKeyStore.KeyStatus.Ready(fakeSalt, 600_000, "0011223344556677")
                    override fun unwrapForBackup(storageDir: File) =
                        BackupKeyStore.UnwrapResult.Success(
                            UnwrappedBackupKey(fakeKey.copyOf(), fakeSalt.copyOf(), 600_000, "0011223344556677")
                        )
                    override fun setNewPassword(storageDir: File, password: CharArray, rounds: Int) = error("unused")
                    override fun reenterExistingPassword(storageDir: File, password: CharArray) = error("unused")
                    override fun deleteForErase(storageDir: File) = true
                }
            }
            BackupAndRestoreHost.runBackupCall = { _, _, _, _, _, _, _, _, _, _, _ ->
                saveEntered.countDown()
                assertTrue(saveRelease.await(5, TimeUnit.SECONDS))
                EngineResult.Success(
                    local.example.raavu.engine.BackupRunResult(
                        saved = true,
                        skippedUnchanged = false,
                        replacedOwnCopy = false,
                        setAsideName = null,
                        statusMessage = null,
                        lastBackupText = "Today 09:30",
                        problemCode = null,
                        problemMessage = null
                    )
                )
            }
            BackupAndRestoreHost.startBackupFlow(
                context = ctx,
                storageDir = storage,
                dbPath = dbPath,
                folderUriString = "file://${folderDir.absolutePath}",
                tzId = "America/Chicago",
                use24h = true,
                localeId = "en-US",
                allowLocal = true
            )
            assertTrue(saveEntered.await(5, TimeUnit.SECONDS))
            val duringSave = BackupAndRestoreHost.currentState()
            assertTrue("backupBusy must be true while saving a backup", duringSave.backupBusy)
            assertTrue("backupSaving MUST be true while a backup is really being saved", duringSave.backupSaving)
            saveRelease.countDown()
            val doneLatch = CountDownLatch(1)
            val l: (BackupRestoreUiState) -> Unit = { if (!it.backupBusy && !it.backupSaving) doneLatch.countDown() }
            BackupAndRestoreHost.addListener(l)
            try {
                if (BackupAndRestoreHost.currentState().backupBusy) {
                    assertTrue(doneLatch.await(5, TimeUnit.SECONDS))
                }
            } finally {
                BackupAndRestoreHost.removeListener(l)
            }
            val afterSave = BackupAndRestoreHost.currentState()
            assertFalse(afterSave.backupBusy)
            assertFalse(afterSave.backupSaving)
        } finally {
            BackupAndRestoreHost.updateSettingsForReset = prevUpdate
            BackupAndRestoreHost.stopBackupsCall = prevStop
            BackupAndRestoreHost.checkBackupFolderCall = prevCheck
            BackupAndRestoreHost.runBackupCall = prevRun
            BackupAndRestoreHost.folderBridgeFactory = prevBridge
            BackupAndRestoreHost.releaseUnusedTreePermissions = prevRelease
            BackupAndRestoreHost.keyStoreFactory = prevKeys
            BackupAndRestoreHost.resetForTest()
        }
    }

    @Test
    fun moveOwnRenamedAsideMovesOnlyOwnJustRenamedHandleAndNeverTouchesForeignFile() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val ownBytes = "own-renamed-mutated-bytes".toByteArray(StandardCharsets.UTF_8)
        val foreignBytes = "foreign-document-never-touch".toByteArray(StandardCharsets.UTF_8)

        // 1. SafBackupFolderBridge:
        val docs = LinkedHashMap<String, Pair<String, ByteArray>>()
        var nextId = 1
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
                docs[id] = displayName to existing.second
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
        val saf = SafBackupFolderBridge(fakeOps)

        // (a) Before any rename: refuses to touch a pre-existing file under todayName!
        docs["doc-preexisting"] = todayName to foreignBytes.copyOf()
        assertNotNull(saf.moveOwnRenamedAside(todayName))
        assertEquals(todayName, docs["doc-preexisting"]?.first)
        assertArrayEquals(foreignBytes, docs["doc-preexisting"]?.second)

        // (b) Moving an earlier run's file to set-aside (not created by this run) -> moveOwnRenamedAside refuses!
        assertNull(saf.rename(todayName, "ring-phone-2026-11-16.set-aside-1.db.gz"))
        assertNotNull(saf.moveOwnRenamedAside("ring-phone-2026-11-16.set-aside-1.db.gz"))
        assertEquals("ring-phone-2026-11-16.set-aside-1.db.gz", docs["doc-preexisting"]?.first)

        // (c) Create our own temp file, rename to todayName, mutate bytes in place -> moves ONLY our handle to .aborted-1.tmp!
        assertNull(saf.create(tmpName, ownBytes))
        assertNull(saf.rename(tmpName, todayName))
        val ownDocId = docs.entries.first { it.value.first == todayName }.key
        docs[ownDocId] = todayName to "corrupted-own-handle".toByteArray(StandardCharsets.UTF_8)
        assertNull(saf.moveOwnRenamedAside(todayName))
        assertEquals(".$todayName.aborted-1.tmp", docs[ownDocId]?.first)
        assertTrue(docs.values.none { it.first == todayName })

        // (d) Create our own temp file, rename to todayName, then a FOREIGN doc replaces todayName -> MUST NOT touch foreign!
        assertNull(saf.create(tmpName, ownBytes))
        assertNull(saf.rename(tmpName, todayName))
        val ownDocId2 = docs.entries.first { it.value.first == todayName }.key
        docs.remove(ownDocId2)
        docs["doc-foreign-swap"] = todayName to foreignBytes.copyOf()
        assertNotNull(saf.moveOwnRenamedAside(todayName))
        assertEquals(todayName, docs["doc-foreign-swap"]?.first)
        assertArrayEquals(foreignBytes, docs["doc-foreign-swap"]?.second)

        // 2. LocalDirBackupFolderBridge:
        val dir = tempFolder.newFolder("local-move-own-renamed")
        val local = LocalDirBackupFolderBridge(dir)

        // (a) Pre-existing file not renamed by this run -> refuses!
        File(dir, todayName).writeBytes(foreignBytes)
        assertNotNull(local.moveOwnRenamedAside(todayName))
        assertArrayEquals(foreignBytes, File(dir, todayName).readBytes())

        // (b) Earlier run's file moved to set-aside -> refuses!
        assertNull(local.rename(todayName, "ring-phone-2026-11-16.set-aside-1.db.gz"))
        assertNotNull(local.moveOwnRenamedAside("ring-phone-2026-11-16.set-aside-1.db.gz"))
        assertArrayEquals(foreignBytes, File(dir, "ring-phone-2026-11-16.set-aside-1.db.gz").readBytes())

        // (c) Own temp file renamed to todayName, mutated in place (same inode) -> moves to .aborted-1.tmp!
        assertNull(local.create(tmpName, ownBytes))
        assertNull(local.rename(tmpName, todayName))
        java.io.RandomAccessFile(File(dir, todayName), "rw").use { raf ->
            raf.seek(0)
            raf.write("corrupted-local-own".toByteArray(StandardCharsets.UTF_8))
        }
        assertNull(local.moveOwnRenamedAside(todayName))
        assertFalse(File(dir, todayName).exists())
        assertTrue(File(dir, ".$todayName.aborted-1.tmp").isFile)

        // (d) Own temp file renamed to todayName, replaced by a brand-new foreign file (new inode) -> refuses!
        assertNull(local.create(tmpName, ownBytes))
        assertNull(local.rename(tmpName, todayName))
        val foreignTemp = File(dir, "foreign-origin.tmp").apply { writeBytes(foreignBytes) }
        assertTrue(File(dir, todayName).delete())
        assertTrue(foreignTemp.renameTo(File(dir, todayName)))
        assertNotNull(local.moveOwnRenamedAside(todayName))
        assertArrayEquals(foreignBytes, File(dir, todayName).readBytes())
    }

    @Test
    fun round3Point5RollbackNeverDeletesDifferentFileAtSameAddressWhenMoveIsRefused() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val oldBytes = "original-backup-before-replace".toByteArray(StandardCharsets.UTF_8)
        val newBytes = "new-backup-being-swapped-in".toByteArray(StandardCharsets.UTF_8)
        val foreignBytes = "different-file-reusing-same-address".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val oldDigest = sha256(oldBytes)
        val newDigest = sha256(newBytes)
        val setAsideCandidates = arrayOf(setAside1, "ring-phone-2026-11-16.set-aside-2.db.gz")

        // 1. SafBackupFolderBridge: fake provider uses display name as documentId/handle (reuses address!).
        //    Right after tmp renames to todayName, a different file replaces todayName at the EXACT SAME
        //    documentId/handle, and the provider refuses the aborted move -> rollback MUST NOT delete it!
        val pathDocs = LinkedHashMap<String, ByteArray>()
        pathDocs[todayName] = oldBytes.copyOf()
        pathDocs[tmpName] = newBytes.copyOf()
        var deleteCalledOnToday = false
        val pathOps = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> =
                pathDocs.entries.map { (name, bytes) ->
                    SafChildEntry(name, name, name, "application/octet-stream", bytes.size.toLong())
                }
            override fun queryDisplayName(handle: Any): String? =
                if (pathDocs.containsKey(handle as String)) handle else null
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val from = handle as String
                if (from == todayName && displayName.contains(".aborted-")) {
                    // Provider refuses moving occupant aside!
                    return null
                }
                val bytes = pathDocs.remove(from) ?: return null
                if (from == tmpName && displayName == todayName) {
                    // Different file takes the EXACT same address/handle immediately after swap!
                    pathDocs[displayName] = foreignBytes.copyOf()
                } else {
                    pathDocs[displayName] = bytes
                }
                return displayName
            }
            override fun deleteDocument(handle: Any): Boolean {
                val name = handle as String
                if (name == todayName) deleteCalledOnToday = true
                return pathDocs.remove(name) != null
            }
            override fun openInputStream(handle: Any): java.io.InputStream? =
                pathDocs[handle as String]?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = pathDocs[handle as String]?.size?.toLong()
        }
        val saf = SafBackupFolderBridge(pathOps)
        val safErr = saf.replace(
            targetName = todayName,
            fromName = tmpName,
            expectedOldDigest = oldDigest,
            expectedNewDigest = newDigest,
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = setAsideCandidates
        )
        assertEquals("${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAside1", safErr)
        assertFalse("SAF rollback must NEVER delete a file at todayName whose bytes don't match new copy", deleteCalledOnToday)
        assertTrue("Different file at reused address must still exist", pathDocs.containsKey(todayName))
        assertArrayEquals("Different file bytes must stay intact", foreignBytes, pathDocs[todayName])
        assertArrayEquals("Earlier backup must stay visibly at set-aside-1", oldBytes, pathDocs[setAside1])

        // 2. LocalDirBackupFolderBridge: all 99 .aborted-N.tmp names already exist (so move-aside cannot run),
        //    and after swap target keeps the EXACT SAME inode/fileKey while holding different bytes ->
        //    rollback MUST NOT call target.delete(); the file stays intact and old copy stays at set-aside-1!
        val dir = tempFolder.newFolder("r3-p5-local-same-key")
        for (i in 1..99) {
            File(dir, ".$todayName.aborted-$i.tmp").writeBytes("taken".toByteArray())
        }
        val local = LocalDirBackupFolderBridge(dir)
        assertNull(local.create(todayName, oldBytes))
        assertNull(local.create(tmpName, newBytes))
        local.onAfterSwapForTest = {
            // Overwrite in place so inode/fileKey stays identical while bytes change!
            java.io.RandomAccessFile(File(dir, todayName), "rw").use { raf ->
                raf.setLength(0L)
                raf.write(foreignBytes)
            }
        }
        val localErr = local.replace(
            targetName = todayName,
            fromName = tmpName,
            expectedOldDigest = oldDigest,
            expectedNewDigest = newDigest,
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = setAsideCandidates
        )
        assertEquals("${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAside1", localErr)
        assertTrue("LocalDir rollback must NEVER delete a file by inode/fileKey alone", File(dir, todayName).isFile)
        assertArrayEquals(foreignBytes, File(dir, todayName).readBytes())
        assertArrayEquals(oldBytes, File(dir, setAside1).readBytes())
    }

    @Test
    fun round3Point2SafReplaceSucceedsWithStaleColumnSizeAndRecoversFromLateDisplayNameAfterSwap() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val oldBytes = "old-backup-14b".toByteArray(StandardCharsets.UTF_8)
        val newBytes = "new-10byte".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val oldDigest = sha256(oldBytes)
        val newDigest = sha256(newBytes)
        val setAsideCandidates = arrayOf(setAside1)

        // Stale COLUMN_SIZE (returns 14 for a 10-byte file) AND late queryDisplayName on swap -> still succeeds!
        val docs = LinkedHashMap<String, Pair<String, ByteArray>>()
        docs["doc-old"] = todayName to oldBytes.copyOf()
        docs["doc-tmp"] = tmpName to newBytes.copyOf()
        val ops = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> =
                docs.entries.map { (id, pair) ->
                    // Intentionally report stale oldBytes.size (14) for todayName!
                    val reportedSize = if (pair.first == todayName) oldBytes.size.toLong() else pair.second.size.toLong()
                    SafChildEntry(id, id, pair.first, "application/octet-stream", reportedSize)
                }
            override fun queryDisplayName(handle: Any): String? =
                if (handle == "doc-tmp") tmpName else docs[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val existing = docs[id] ?: return null
                docs[id] = displayName to existing.second
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = null
        }
        val saf = SafBackupFolderBridge(ops)
        assertNull(
            "SafBackupFolderBridge.replace must stream real bytes and succeed despite stale COLUMN_SIZE and late queryDisplayName",
            saf.replace(
                targetName = todayName,
                fromName = tmpName,
                expectedOldDigest = oldDigest,
                expectedNewDigest = newDigest,
                expectedNewBytes = newBytes.size.toLong(),
                setAsideCandidates = setAsideCandidates
            )
        )
        assertFalse("Old copy should be deleted after verified swap", docs.containsKey("doc-old"))
        assertEquals(todayName, docs["doc-tmp"]?.first)
        assertArrayEquals(newBytes, docs["doc-tmp"]?.second)
    }

    @Test
    fun round4Codex1RollbackNeverOverwritesForeignDocumentThatArrivesInCurForRestore() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val oldBytes = "original-backup-bytes".toByteArray(StandardCharsets.UTF_8)
        val newBytes = "new-backup-bytes-updated".toByteArray(StandardCharsets.UTF_8)
        val foreignBytes = "foreign-doc-arrived-in-curForRestore".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val oldDigest = sha256(oldBytes)
        val newDigest = sha256(newBytes)
        val setAsideCandidates = arrayOf(setAside1, "ring-phone-2026-11-16.set-aside-2.db.gz")

        // Provider whose rename overwrites an occupied destination (as Codex Blocker 1 reproduced).
        // Old moves to set-aside-1; swap rename fails; first rollback queryChildren shows todayName vacant;
        // on the VERY NEXT queryChildren (curForRestore), a distinct foreign doc appears at todayName!
        val docs = LinkedHashMap<String, Pair<String, ByteArray>>()
        docs["doc-old"] = todayName to oldBytes.copyOf()
        docs["doc-tmp"] = tmpName to newBytes.copyOf()
        var swapFailedOnce = false
        var queriesAfterSwapFail = 0
        val ops = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> {
                if (swapFailedOnce) {
                    queriesAfterSwapFail += 1
                    if (queriesAfterSwapFail == 3 && !docs.containsKey("doc-foreign")) {
                        // Query 1 = R6 afterSwap, Query 2 = rollback `cur` (vacant), Query 3 = `curForRestore`!
                        docs["doc-foreign"] = todayName to foreignBytes.copyOf()
                    }
                }
                return docs.entries.map { (id, pair) ->
                    SafChildEntry(id, id, pair.first, "application/octet-stream", pair.second.size.toLong())
                }
            }
            override fun queryDisplayName(handle: Any): String? = docs[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val existing = docs[id] ?: return null
                if (id == "doc-tmp" && displayName == todayName) {
                    swapFailedOnce = true
                    return null
                }
                // Simulate a provider whose rename replaces any other doc already holding displayName!
                val collided = docs.entries.filter { it.key != id && it.value.first == displayName }.map { it.key }
                for (k in collided) docs.remove(k)
                docs[id] = displayName to existing.second
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = docs[handle as String]?.second?.size?.toLong()
        }
        val bridge = SafBackupFolderBridge(ops)
        val err = bridge.replace(
            targetName = todayName,
            fromName = tmpName,
            expectedOldDigest = oldDigest,
            expectedNewDigest = newDigest,
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = setAsideCandidates
        )
        assertEquals(
            "Rollback must NOT overwrite a foreign document that appeared in curForRestore; must leave old copy visibly at set-aside-1",
            "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAside1",
            err
        )
        assertTrue("Foreign document must still exist", docs.containsKey("doc-foreign"))
        assertEquals(todayName, docs["doc-foreign"]?.first)
        assertArrayEquals(foreignBytes, docs["doc-foreign"]?.second)
        assertEquals(setAside1, docs["doc-old"]?.first)
        assertArrayEquals(oldBytes, docs["doc-old"]?.second)
    }

    @Test
    fun round4Codex2And3HandleUsedWhenListingLagsAndSizeOfAlwaysStreamsBytes() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val payload = "ten-byte!!".toByteArray(StandardCharsets.UTF_8)
        assertEquals(10, payload.size)
        val wantDigest = java.security.MessageDigest.getInstance("SHA-256")
            .digest(payload).joinToString("") { "%02x".format(it) }

        val docs = LinkedHashMap<String, Pair<String, ByteArray>>()
        var nextId = 1
        var freezeListingSnapshot: List<SafChildEntry>? = null
        var reportSizeZero = true

        val ops = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> {
                freezeListingSnapshot?.let { return it }
                return docs.entries.map { (id, pair) ->
                    val sz = if (reportSizeZero) 0L else pair.second.size.toLong()
                    SafChildEntry(id, id, pair.first, "application/octet-stream", sz)
                }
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
                docs[id] = displayName to existing.second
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
            override fun queryAssetLength(handle: Any): Long? = if (reportSizeZero) 0L else docs[handle as String]?.second?.size?.toLong()
        }

        val bridge = SafBackupFolderBridge(ops)
        val localSrc = File(tempFolder.root, "codex3.locked").apply { writeBytes(payload) }

        // Codex Blocker 3: Drive reports COLUMN_SIZE = 0 and queryAssetLength = 0 right after closing temp ->
        // sizeOf(tmpName) MUST stream the bytes and return 10, never 0!
        assertNull(bridge.copyLocalFile(localSrc.absolutePath, tmpName))
        assertEquals("sizeOf must count streamed bytes, never trust listing size 0", 10L, bridge.sizeOf(tmpName))
        assertEquals(wantDigest, bridge.digestOf(tmpName))

        // Codex Blocker 2: Freeze the listing so it STILL shows tmpName (never todayName!) after rename!
        reportSizeZero = false
        freezeListingSnapshot = ops.queryChildren()
        assertNull("rename must succeed via returned handle even when listing lags", bridge.rename(tmpName, todayName))
        assertEquals(
            "digestOf(todayName) must use this run's handle even when folder listing still shows tmpName",
            wantDigest,
            bridge.digestOf(todayName)
        )
        assertEquals(
            "sizeOf(todayName) must use this run's handle even when folder listing lags",
            10L,
            bridge.sizeOf(todayName)
        )
    }

    @Test
    fun round4PointBDeleteOwnTempDeletesOnlyOwnMatchingTempAndNeverTouchesForeignOrMismatched() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val goodBytes = "own-temp-copy-bytes".toByteArray(StandardCharsets.UTF_8)
        val foreignBytes = "foreign-temp-do-not-delete".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val goodDigest = sha256(goodBytes)

        // 1. SafBackupFolderBridge:
        val docs = LinkedHashMap<String, Pair<String, ByteArray>>()
        var nextId = 1
        val ops = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> =
                docs.entries.map { (id, p) -> SafChildEntry(id, id, p.first, "application/octet-stream", p.second.size.toLong()) }
            override fun queryDisplayName(handle: Any): String? = docs[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any {
                val id = "d-${nextId++}"
                docs[id] = displayName to ByteArray(0)
                return id
            }
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val cur = docs[id] ?: return null
                docs[id] = displayName to cur.second
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                val id = handle as String
                val n = docs[id]?.first ?: return null
                return object : java.io.ByteArrayOutputStream() {
                    override fun close() {
                        super.close()
                        docs[id] = n to toByteArray()
                    }
                }
            }
            override fun queryAssetLength(handle: Any): Long? = docs[handle as String]?.second?.size?.toLong()
        }
        val saf = SafBackupFolderBridge(ops)
        // Foreign pre-existing .tmp -> refuses!
        docs["d-foreign"] = ".foreign.tmp" to foreignBytes.copyOf()
        assertNotNull(saf.deleteOwnTemp(".foreign.tmp", sha256(foreignBytes)))
        assertTrue(docs.containsKey("d-foreign"))

        // Own .tmp with mismatched digest (mutated) -> refuses and leaves untouched!
        assertNull(saf.create(tmpName, goodBytes))
        assertNotNull(saf.deleteOwnTemp(tmpName, "0".repeat(64)))
        assertTrue(docs.values.any { it.first == tmpName })

        // Own .tmp with exact matching digest -> deletes cleanly!
        assertNull(saf.deleteOwnTemp(tmpName, goodDigest))
        assertTrue(docs.values.none { it.first == tmpName })
        assertTrue("Foreign .tmp must remain untouched", docs.containsKey("d-foreign"))

        // 2. LocalDirBackupFolderBridge:
        val dir = tempFolder.newFolder("r4-pointb-local-temp")
        val local = LocalDirBackupFolderBridge(dir)
        File(dir, ".foreign.tmp").writeBytes(foreignBytes)
        assertNotNull(local.deleteOwnTemp(".foreign.tmp", sha256(foreignBytes)))
        assertTrue(File(dir, ".foreign.tmp").isFile)
        assertNull(local.create(tmpName, goodBytes))
        assertNotNull(local.deleteOwnTemp(tmpName, "0".repeat(64)))
        assertTrue(File(dir, tmpName).isFile)
        assertNull(local.deleteOwnTemp(tmpName, goodDigest))
        assertFalse(File(dir, tmpName).exists())
        assertTrue(File(dir, ".foreign.tmp").isFile)
    }

    @Test
    fun round4PointC5TodayTakenProblemClearsWhenDayChangesDuringLastBackupRefresh() {
        BackupAndRestoreHost.resetForTest()
        try {
            // 1. Set a today_taken ("again tomorrow") problem on 2026-11-16 alongside a Last backup override.
            BackupAndRestoreHost.setLastTextOverrideForTest("Today 09:30", seq = 2L)
            BackupAndRestoreHost.setBackupProblemForTest(
                message = "Another backup for today is already in that folder. Try again tomorrow.",
                code = "today_taken",
                dayIso = "2026-11-16"
            )

            // Same day refresh clears Last backup override once seq >= 2, but KEEPS today_taken on 2026-11-16!
            BackupAndRestoreHost.clearLastTextOverrideIfSuperseded(loadedAtBackupSeq = 2L, currentDayIso = "2026-11-16")
            assertNull(BackupAndRestoreHost.currentState().backupLastTextOverride)
            assertNotNull(
                "today_taken must stay visible on the same day",
                BackupAndRestoreHost.currentState().backupProblem
            )

            // Next day refresh (2026-11-17) MUST remove today_taken so "again tomorrow" is never stale!
            BackupAndRestoreHost.clearLastTextOverrideIfSuperseded(loadedAtBackupSeq = 2L, currentDayIso = "2026-11-17")
            assertNull(
                "today_taken ('again tomorrow') must be removed when the day changes",
                BackupAndRestoreHost.currentState().backupProblem
            )
            assertNull(BackupAndRestoreHost.currentState().backupProblemCode)

            // 2. Other problems (e.g. not_saved / earlier copy unchecked) stay across day change (now date-neutral).
            BackupAndRestoreHost.setBackupProblemForTest(
                message = "The new backup couldn't be saved, and Raavu couldn't check the earlier copy. Leave the files in your backups folder as they are.",
                code = "not_saved",
                dayIso = "2026-11-17"
            )
            BackupAndRestoreHost.clearLastTextOverrideIfSuperseded(loadedAtBackupSeq = 2L, currentDayIso = "2026-11-18")
            assertNotNull(
                "Date-neutral earlier-copy warning should remain visible across day change",
                BackupAndRestoreHost.currentState().backupProblem
            )
        } finally {
            BackupAndRestoreHost.resetForTest()
        }
    }

    @Test
    fun round5PointA1NonLocalFolderRefusedAtChooseAndBeforeBackupWithoutReadingOrWriting() {
        val storage = tempFolder.newFolder("r5-a1-storage")
        val dbPath = File(storage, "ring.db").absolutePath
        val ctx = selfAppContext()
        val prevCheck = BackupAndRestoreHost.checkBackupFolderCall
        val prevRun = BackupAndRestoreHost.runBackupCall
        val prevBridge = BackupAndRestoreHost.folderBridgeFactory
        val prevKeys = BackupAndRestoreHost.keyStoreFactory
        val prevRelease = BackupAndRestoreHost.releaseUnusedTreePermissions

        val expectedMsg =
            "Raavu can't save backups there. Choose a folder in this phone's own storage, such as a new one inside Documents."
        assertEquals(expectedMsg, BackupAndRestoreHost.BACKUP_FOLDER_PHONE_ONLY_MESSAGE)
        val disallowedUris = listOf(
            "content://com.google.android.apps.docs.storage/tree/acc%3Afolder",
            "content://org.nextcloud.documents/tree/user%40host%2FBackups",
            "content://com.android.providers.downloads.documents/tree/raw%3A%2Fstorage%2Femulated%2F0%2FDownload",
            "content://evil" + "@" + "com.android.externalstorage.documents/tree/primary%3ABackups",
            "file:///tmp/backups-when-disallowed"
        )
        try {
            var startedCalls = 0
            var nameQueries = 0
            var bridgeCalls = 0
            var checkCalls = 0
            var runCalls = 0
            var keystoreCalls = 0
            BackupAndRestoreHost.folderBridgeFactory = { _, _, _ ->
                bridgeCalls += 1
                error("folderBridgeFactory must never be called for non-local folder")
            }
            BackupAndRestoreHost.checkBackupFolderCall = { _, _, _, _, _, _ ->
                checkCalls += 1
                error("checkBackupFolderCall must never be called for non-local folder")
            }
            BackupAndRestoreHost.runBackupCall = { _, _, _, _, _, _, _, _, _, _, _ ->
                runCalls += 1
                error("runBackupCall must never be called for non-local folder")
            }
            BackupAndRestoreHost.keyStoreFactory = {
                keystoreCalls += 1
                error("keyStoreFactory must never be called for non-local folder")
            }
            BackupAndRestoreHost.releaseUnusedTreePermissions = { _, _ -> true }

            // 1. Choose-folder check refuses every non-local URI without reading, writing, or taking grants.
            for (badUri in disallowedUris) {
                BackupAndRestoreHost.resetForTest()
                val done = CountDownLatch(1)
                val listener: (BackupRestoreUiState) -> Unit = { s ->
                    if (!s.backupBusy && s.backupProblem != null) done.countDown()
                }
                BackupAndRestoreHost.addListener(listener)
                try {
                    BackupAndRestoreHost.handlePickedBackupFolderUri(
                        appCtx = ctx,
                        storageDir = storage,
                        dbPath = dbPath,
                        uriString = badUri,
                        onStarted = { startedCalls += 1 },
                        folderNameProvider = {
                            nameQueries += 1
                            "Cloud"
                        },
                        releaseIfRejected = {},
                        tzId = "America/Chicago",
                        use24h = true,
                        localeId = "en-US",
                        allowLocal = false
                    )
                    assertTrue("Expected non-local choose check to finish for $badUri", done.await(5, TimeUnit.SECONDS))
                } finally {
                    BackupAndRestoreHost.removeListener(listener)
                }
                val st = BackupAndRestoreHost.currentState()
                assertEquals("Wrong message on choose for $badUri", expectedMsg, st.backupProblem)
                assertFalse(st.backupBusy)
                assertFalse(st.backupSaving)
            }
            assertEquals("Must not take persistable grant on rejected non-local folder", 0, startedCalls)
            assertEquals("Must not query display name on rejected non-local folder", 0, nameQueries)
            assertEquals("Must not create bridge on rejected non-local folder", 0, bridgeCalls)
            assertEquals("Must not check folder on rejected non-local folder", 0, checkCalls)

            // 2. Pre-backup check ALSO refuses every non-local URI before keystore or folder access.
            for (badUri in disallowedUris) {
                BackupAndRestoreHost.resetForTest()
                val done = CountDownLatch(1)
                val listener: (BackupRestoreUiState) -> Unit = { s ->
                    if (!s.backupBusy && s.backupProblem != null) done.countDown()
                }
                BackupAndRestoreHost.addListener(listener)
                try {
                    BackupAndRestoreHost.startBackupFlow(
                        context = ctx,
                        storageDir = storage,
                        dbPath = dbPath,
                        folderUriString = badUri,
                        tzId = "America/Chicago",
                        use24h = true,
                        localeId = "en-US",
                        allowLocal = false
                    )
                    assertTrue("Expected non-local pre-backup check to finish for $badUri", done.await(5, TimeUnit.SECONDS))
                } finally {
                    BackupAndRestoreHost.removeListener(listener)
                }
                val st = BackupAndRestoreHost.currentState()
                assertEquals("Wrong message before backup for $badUri", expectedMsg, st.backupProblem)
                assertEquals(BackupPasswordPromptKind.NONE, st.activePasswordPrompt)
                assertFalse(st.backupBusy)
                assertFalse(st.backupSaving)
            }
            assertEquals("Must not touch keystore for rejected non-local folder", 0, keystoreCalls)
            assertEquals("Must not create bridge before backup for non-local folder", 0, bridgeCalls)
            assertEquals("Must not call runBackup for rejected non-local folder", 0, runCalls)

            // 3. Phone storage authority (com.android.externalstorage.documents) IS accepted into
            //    checkBackupFolderCall, releases unused grants via the injected callback, finishes
            //    cleanly on the worker, and throws zero uncaught worker exceptions (Extra-round Point 3).
            BackupAndRestoreHost.resetForTest()
            BackupAndRestoreHost.setCaptureWorkerErrorsForTest(true)
            try {
                val acceptedUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
                val releasedKeepUris = mutableListOf<String?>()
                BackupAndRestoreHost.releaseUnusedTreePermissions = { _, keepUri ->
                    releasedKeepUris.add(keepUri)
                    true
                }
                val workerFinished = CountDownLatch(1)
                val acceptedCalled = CountDownLatch(1)
                val localDir = tempFolder.newFolder("r5-a1-extstorage-mock")
                BackupAndRestoreHost.folderBridgeFactory = { _, _, _ -> LocalDirBackupFolderBridge(localDir) }
                BackupAndRestoreHost.checkBackupFolderCall = { _, _, uri, _, _, _ ->
                    assertEquals(acceptedUri, uri)
                    acceptedCalled.countDown()
                    EngineResult.Success(
                        local.example.raavu.engine.BackupFolderCheckResult(
                            accepted = true,
                            folderName = "Raavu",
                            problemCode = null,
                            problemMessage = null,
                            readyForBackup = false,
                            hasRingData = true
                        )
                    )
                }
                val finishListener: (BackupRestoreUiState) -> Unit = { s ->
                    if (!s.backupBusy && s.settingsReloadSeq >= 1L) workerFinished.countDown()
                }
                BackupAndRestoreHost.addListener(finishListener)
                try {
                    BackupAndRestoreHost.handlePickedBackupFolderUri(
                        appCtx = ctx,
                        storageDir = storage,
                        dbPath = dbPath,
                        uriString = acceptedUri,
                        onStarted = {},
                        folderNameProvider = { "Raavu" },
                        releaseIfRejected = {},
                        tzId = "America/Chicago",
                        use24h = true,
                        localeId = "en-US",
                        allowLocal = false
                    )
                    assertTrue("Phone storage authority must be accepted", acceptedCalled.await(5, TimeUnit.SECONDS))
                    assertTrue("Worker must finish cleanly after accepting phone storage folder", workerFinished.await(5, TimeUnit.SECONDS))
                } finally {
                    BackupAndRestoreHost.removeListener(finishListener)
                }
                assertTrue("Worker queue must drain cleanly", BackupAndRestoreHost.awaitIdleForTest(5_000L))
                assertNull("Worker must not throw an uncaught exception", BackupAndRestoreHost.takeWorkerErrorForTest())
                assertEquals("Injected releaseUnusedTreePermissions callback must run with keepUri", listOf<String?>(acceptedUri), releasedKeepUris)
            } finally {
                BackupAndRestoreHost.setCaptureWorkerErrorsForTest(false)
            }
        } finally {
            BackupAndRestoreHost.checkBackupFolderCall = prevCheck
            BackupAndRestoreHost.runBackupCall = prevRun
            BackupAndRestoreHost.folderBridgeFactory = prevBridge
            BackupAndRestoreHost.keyStoreFactory = prevKeys
            BackupAndRestoreHost.releaseUnusedTreePermissions = prevRelease
            BackupAndRestoreHost.resetForTest()
        }
    }

    @Test
    fun round5PointB1Codex1IncompleteListingOmittedSlotNeverOverwritesExistingSetAsideAndMissingRowFails() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val setAside2 = "ring-phone-2026-11-16.set-aside-2.db.gz"
        val keptOldBytes = "earlier-set-aside-1-must-stay-intact".toByteArray(StandardCharsets.UTF_8)
        val todayBytes = "today-old-copy".toByteArray(StandardCharsets.UTF_8)
        val newBytes = "today-new-copy-bytes".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        val docs = LinkedHashMap<String, Pair<String, ByteArray>>()
        docs["doc-sa1"] = setAside1 to keptOldBytes.copyOf()
        docs["doc-old"] = todayName to todayBytes.copyOf()
        docs["doc-new"] = tmpName to newBytes.copyOf()

        var listCount = 0
        var injectBlankRow = false
        val ops = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> {
                listCount += 1
                if (injectBlankRow) {
                    return listOf(
                        SafChildEntry("", "bad", todayName, "application/octet-stream", todayBytes.size.toLong())
                    )
                }
                // On the 2nd listing inside replace (preStageChildren), omit doc-sa1 (Codex 1!).
                return docs.entries
                    .filter { (id, _) -> !(listCount == 2 && id == "doc-sa1") }
                    .map { (id, p) -> SafChildEntry(id, id, p.first, "application/octet-stream", p.second.size.toLong()) }
            }
            override fun queryDisplayName(handle: Any): String? = docs[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val cur = docs[id] ?: return null
                // Provider overwrites an occupied destination on rename!
                val collided = docs.entries.filter { it.key != id && it.value.first == displayName }.map { it.key }
                for (cid in collided) docs.remove(cid)
                docs[id] = displayName to cur.second
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = docs[handle as String]?.second?.size?.toLong()
        }

        val bridge = SafBackupFolderBridge(ops)
        val err = bridge.replace(
            targetName = todayName,
            fromName = tmpName,
            expectedOldDigest = sha256(todayBytes),
            expectedNewDigest = sha256(newBytes),
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = arrayOf(setAside1, setAside2)
        )
        assertNull("Replace must succeed using free slot 2 when slot 1 was already seen in use: err=$err", err)
        assertTrue("Existing set-aside-1 MUST NOT be overwritten or deleted!", docs.containsKey("doc-sa1"))
        assertEquals(setAside1, docs["doc-sa1"]?.first)
        assertEquals(keptOldBytes.toList(), docs["doc-sa1"]?.second?.toList())
        assertEquals(newBytes.toList(), docs["doc-new"]?.second?.toList())
        assertEquals(todayName, docs["doc-new"]?.first)

        // Part 2: A row missing documentId or displayName must fail the listing (return null).
        injectBlankRow = true
        assertNull("Listing with empty documentId must fail cleanly (null)", bridge.listJson())
    }

    @Test
    fun round5PointB2Codex2ReplaceAndSetAsideRenameRefuseWhenSourceMovedAwayFromTodayName() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val archiveName = "MyArchive.db.gz"
        val oldBytes = "user-renamed-archive-bytes".toByteArray(StandardCharsets.UTF_8)
        val newBytes = "new-copy-bytes-today".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        // 1. Codex 2 first case: replace() first listing shows doc-old at todayName; right before staging
        //    preStageChildren shows doc-old was renamed to MyArchive.db.gz and nothing is at todayName!
        val docs1 = LinkedHashMap<String, Pair<String, ByteArray>>()
        docs1["doc-old"] = todayName to oldBytes.copyOf()
        docs1["doc-new"] = tmpName to newBytes.copyOf()
        var listCalls1 = 0
        val ops1 = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> {
                listCalls1 += 1
                if (listCalls1 == 2) {
                    // User renamed today's copy to MyArchive.db.gz before staging!
                    docs1["doc-old"] = archiveName to docs1["doc-old"]!!.second
                }
                return docs1.entries.map { (id, p) ->
                    SafChildEntry(id, id, p.first, "application/octet-stream", p.second.size.toLong())
                }
            }
            override fun queryDisplayName(handle: Any): String? = docs1[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val cur = docs1[id] ?: return null
                docs1[id] = displayName to cur.second
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs1.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs1[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = docs1[handle as String]?.second?.size?.toLong()
        }
        val bridge1 = SafBackupFolderBridge(ops1)
        val err1 = bridge1.replace(
            targetName = todayName,
            fromName = tmpName,
            expectedOldDigest = sha256(oldBytes),
            expectedNewDigest = sha256(newBytes),
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = arrayOf(setAside1)
        )
        assertNotNull("replace() MUST refuse when source moved to MyArchive.db.gz before staging", err1)
        assertTrue("MyArchive.db.gz must NOT be deleted!", docs1.containsKey("doc-old"))
        assertEquals("MyArchive.db.gz must keep its name!", archiveName, docs1["doc-old"]?.first)
        assertEquals(oldBytes.toList(), docs1["doc-old"]?.second?.toList())

        // 2. B2 on set-aside rename(): source doc-old was read at todayName, then moved to MyArchive.db.gz
        //    and replaced at todayName by an unrelated doc-foreign before rename(todayName -> setAside1)!
        val foreignBytes = "small-unrelated-file".toByteArray(StandardCharsets.UTF_8)
        val docs2 = LinkedHashMap<String, Pair<String, ByteArray>>()
        docs2["doc-old"] = todayName to oldBytes.copyOf()
        val ops2 = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> =
                docs2.entries.map { (id, p) ->
                    SafChildEntry(id, id, p.first, "application/octet-stream", p.second.size.toLong())
                }
            override fun queryDisplayName(handle: Any): String? = docs2[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val cur = docs2[id] ?: return null
                docs2[id] = displayName to cur.second
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs2.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs2[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = docs2[handle as String]?.second?.size?.toLong()
        }
        val bridge2 = SafBackupFolderBridge(ops2)
        // Initial read observes doc-old under todayName.
        assertEquals(sha256(oldBytes), bridge2.digestOf(todayName))
        // During temp upload, drive moves doc-old to MyArchive.db.gz and places unrelated doc-foreign at todayName!
        docs2["doc-old"] = archiveName to oldBytes.copyOf()
        docs2["doc-foreign"] = todayName to foreignBytes.copyOf()
        val err2 = bridge2.rename(todayName, setAside1)
        assertNotNull("rename(today -> set-aside) MUST refuse when todayName is no longer the same document", err2)
        assertEquals(archiveName, docs2["doc-old"]?.first)
        assertEquals(todayName, docs2["doc-foreign"]?.first)
        assertEquals(foreignBytes.toList(), docs2["doc-foreign"]?.second?.toList())
    }

    @Test
    fun round5PointB3Codex3ReplaceKeepsOldCopyAndDoesNotReportSavedWhenPostSwapListingShowsNewDocRenamed() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val conflictName = "conflict.db.gz"
        val oldBytes = "old-copy-must-never-be-deleted".toByteArray(StandardCharsets.UTF_8)
        val newBytes = "new-copy-renamed-to-conflict".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        val docs = LinkedHashMap<String, Pair<String, ByteArray>>()
        docs["doc-old"] = todayName to oldBytes.copyOf()
        docs["doc-new"] = tmpName to newBytes.copyOf()

        var swapped = false
        var renamedToConflict = false
        val ops = object : SafDocumentOps {
            override fun queryChildren(): List<SafChildEntry> {
                if (swapped && !renamedToConflict) {
                    // Right at postSwapChildren, drive resolves doc-new to conflict.db.gz with nothing at todayName!
                    renamedToConflict = true
                    docs["doc-new"] = conflictName to docs["doc-new"]!!.second
                }
                return docs.entries.map { (id, p) ->
                    SafChildEntry(id, id, p.first, "application/octet-stream", p.second.size.toLong())
                }
            }
            override fun queryDisplayName(handle: Any): String? = docs[handle as String]?.first
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val id = handle as String
                val cur = docs[id] ?: return null
                docs[id] = displayName to cur.second
                if (id == "doc-new" && displayName == todayName) {
                    swapped = true
                }
                return id
            }
            override fun deleteDocument(handle: Any): Boolean = docs.remove(handle as String) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                docs[handle as String]?.second?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = docs[handle as String]?.second?.size?.toLong()
        }

        val bridge = SafBackupFolderBridge(ops)
        val err = bridge.replace(
            targetName = todayName,
            fromName = tmpName,
            expectedOldDigest = sha256(oldBytes),
            expectedNewDigest = sha256(newBytes),
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = arrayOf(setAside1)
        )
        assertNotNull("replace() MUST NOT report saved when postSwapChildren shows new doc under conflict.db.gz", err)
        assertTrue("Old copy MUST NOT be deleted!", docs.containsKey("doc-old"))
        assertEquals(oldBytes.toList(), docs["doc-old"]?.second?.toList())
        assertTrue("Old copy must stay at todayName or setAside1", docs["doc-old"]?.first in setOf(todayName, setAside1))
        assertEquals(conflictName, docs["doc-new"]?.first)
        assertEquals(newBytes.toList(), docs["doc-new"]?.second?.toList())
    }

    @Test
    fun extraRoundPoint1PathBasedIdsReplaceAndSetAsideRenameRefuseWhenOtherFileReplacesTodayInPlace() {
        // Mirrors Android ExternalStorageProvider where documentId == "primary:Documents/Raavu/<name>"
        // so moving todayName -> MyArchive.db.gz and placing an unrelated 18-byte file at todayName
        // assigns the EXACT SAME path-based documentId!
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val archiveName = "MyArchive.db.gz"
        val oldBytes = ByteArray(1500) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val newBytes = ByteArray(1700) { i -> ((i * 17 + 13) and 0xFF).toByte() }
        val otherBytes = "other-18-byte-file".toByteArray(StandardCharsets.UTF_8)
        assertEquals(18, otherBytes.size)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val prefix = "primary:Documents/Raavu/"

        fun makePathIdOps(files: LinkedHashMap<String, ByteArray>): SafDocumentOps = object : SafDocumentOps {
            private fun nameOf(handle: Any): String = (handle as String).removePrefix(prefix)
            override fun queryChildren(): List<SafChildEntry> =
                files.entries.map { (name, bytes) ->
                    val id = prefix + name
                    SafChildEntry(id, id, name, "application/octet-stream", bytes.size.toLong())
                }
            override fun queryDisplayName(handle: Any): String? {
                val n = nameOf(handle)
                return if (files.containsKey(n)) n else null
            }
            override fun createDocument(mimeType: String, displayName: String): Any? {
                if (files.containsKey(displayName)) return null
                files[displayName] = ByteArray(0)
                return prefix + displayName
            }
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val oldName = nameOf(handle)
                val bytes = files[oldName] ?: return null
                if (files.containsKey(displayName)) return null
                files.remove(oldName)
                files[displayName] = bytes
                return prefix + displayName
            }
            override fun deleteDocument(handle: Any): Boolean = files.remove(nameOf(handle)) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                files[nameOf(handle)]?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                val n = nameOf(handle)
                if (!files.containsKey(n)) return null
                return object : java.io.ByteArrayOutputStream() {
                    override fun close() {
                        super.close()
                        files[n] = toByteArray()
                    }
                }
            }
            override fun queryAssetLength(handle: Any): Long? = files[nameOf(handle)]?.size?.toLong()
        }

        // Case 1 (New-password / set-aside path with path-based IDs):
        val files1 = linkedMapOf(todayName to oldBytes.copyOf())
        val bridge1 = SafBackupFolderBridge(makePathIdOps(files1))
        assertEquals(oldBytes.size.toLong(), bridge1.sizeOf(todayName))
        assertEquals(sha256(oldBytes), bridge1.digestOf(todayName))
        assertNull(bridge1.create(tmpName, newBytes))
        // During temp copy, move today's file to MyArchive.db.gz and write 18-byte file at todayName (SAME path ID!).
        files1[archiveName] = files1.remove(todayName)!!
        files1[todayName] = otherBytes.copyOf()
        val renameErr1 = bridge1.rename(todayName, setAside1)
        assertNotNull("Set-aside rename with path-based IDs MUST refuse when todayName bytes changed!", renameErr1)
        assertNull("Cleanup must delete ONLY this run's temp file", bridge1.deleteOwnTemp(tmpName, sha256(newBytes)))
        assertArrayEquals("Other 18-byte file must keep its name and bytes", otherBytes, files1[todayName])
        assertArrayEquals("MyArchive.db.gz must keep its bytes", oldBytes, files1[archiveName])
        assertFalse("No set-aside file may be created", files1.containsKey(setAside1))
        assertFalse("Own temp file must be removed", files1.containsKey(tmpName))

        // Case 2 (Normal growth -> replace hits file_changed -> fallback set-aside rename with path-based IDs):
        val files2 = linkedMapOf(todayName to oldBytes.copyOf())
        val bridge2 = SafBackupFolderBridge(makePathIdOps(files2))
        assertEquals(oldBytes.size.toLong(), bridge2.sizeOf(todayName))
        assertEquals(sha256(oldBytes), bridge2.digestOf(todayName))
        assertNull(bridge2.create(tmpName, newBytes))
        files2[archiveName] = files2.remove(todayName)!!
        files2[todayName] = otherBytes.copyOf()
        assertEquals(
            BackupFolderCallbacks.ERROR_FILE_CHANGED,
            bridge2.replace(
                targetName = todayName,
                fromName = tmpName,
                expectedOldDigest = sha256(oldBytes),
                expectedNewDigest = sha256(newBytes),
                expectedNewBytes = newBytes.size.toLong(),
                setAsideCandidates = arrayOf(setAside1)
            )
        )
        val fallbackErr2 = bridge2.rename(todayName, setAside1)
        assertNotNull("Fallback set-aside rename after file_changed MUST refuse when todayName bytes changed!", fallbackErr2)
        assertNull("Cleanup must delete ONLY this run's temp file", bridge2.deleteOwnTemp(tmpName, sha256(newBytes)))
        assertArrayEquals("Other 18-byte file must keep its name and bytes", otherBytes, files2[todayName])
        assertArrayEquals("MyArchive.db.gz must keep its bytes", oldBytes, files2[archiveName])
        assertFalse("No set-aside file may be created", files2.containsKey(setAside1))
        assertFalse("Own temp file must be removed", files2.containsKey(tmpName))
    }

    @Test
    fun finalCheckPoint1PathIdsReplaceLeavesOtherFileUntouchedWhenSwappedDuringTempRereadDifferentAndSameSize() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val archiveName = "MyArchive.db.gz"
        val oldBytes = ByteArray(4096) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val newBytes = ByteArray(6144) { i -> ((i * 17 + 13) and 0xFF).toByte() }
        val otherDifferentSize = "other-18-byte-file".toByteArray(StandardCharsets.UTF_8)
        val otherSameSize = ByteArray(oldBytes.size) { i -> ((i * 29 + 3) and 0xFF).toByte() }
        assertEquals(18, otherDifferentSize.size)
        assertEquals(oldBytes.size, otherSameSize.size)
        assertFalse(oldBytes.contentEquals(otherSameSize))
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val prefix = "primary:Documents/Raavu/"

        fun runSwapDuringTempRereadCase(label: String, replacementBytes: ByteArray) {
            val files = linkedMapOf(todayName to oldBytes.copyOf())
            var inReplace = false
            var swappedDuringTempReread = false
            val ops = object : SafDocumentOps {
                private fun nameOf(handle: Any): String = (handle as String).removePrefix(prefix)
                override fun queryChildren(): List<SafChildEntry> =
                    files.entries.map { (name, bytes) ->
                        val id = prefix + name
                        SafChildEntry(id, id, name, "application/octet-stream", bytes.size.toLong())
                    }
                override fun queryDisplayName(handle: Any): String? {
                    val n = nameOf(handle)
                    return if (files.containsKey(n)) n else null
                }
                override fun createDocument(mimeType: String, displayName: String): Any? {
                    if (files.containsKey(displayName)) return null
                    files[displayName] = ByteArray(0)
                    return prefix + displayName
                }
                override fun renameDocument(handle: Any, displayName: String): Any? {
                    val oldName = nameOf(handle)
                    val bytes = files[oldName] ?: return null
                    if (files.containsKey(displayName)) return null
                    files.remove(oldName)
                    files[displayName] = bytes
                    return prefix + displayName
                }
                override fun deleteDocument(handle: Any): Boolean = files.remove(nameOf(handle)) != null
                override fun openInputStream(handle: Any): java.io.InputStream? {
                    val n = nameOf(handle)
                    val bytes = files[n]?.copyOf() ?: return null
                    // Simulate another app moving todayName -> MyArchive.db.gz and placing
                    // replacementBytes at todayName (EXACT SAME path-based ID!) while replace()
                    // is rereading the temporary copy!
                    if (inReplace && n == tmpName && !swappedDuringTempReread) {
                        swappedDuringTempReread = true
                        files[archiveName] = files.remove(todayName)!!
                        files[todayName] = replacementBytes.copyOf()
                    }
                    return java.io.ByteArrayInputStream(bytes)
                }
                override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                    val n = nameOf(handle)
                    if (!files.containsKey(n)) return null
                    return object : java.io.ByteArrayOutputStream() {
                        override fun close() {
                            super.close()
                            files[n] = toByteArray()
                        }
                    }
                }
                override fun queryAssetLength(handle: Any): Long? = files[nameOf(handle)]?.size?.toLong()
            }

            val bridge = SafBackupFolderBridge(ops)
            // Initial read at start of backup observes oldBytes under todayName.
            assertEquals(oldBytes.size.toLong(), bridge.sizeOf(todayName))
            assertEquals(sha256(oldBytes), bridge.digestOf(todayName))
            assertNull(bridge.create(tmpName, newBytes))

            inReplace = true
            val replaceErr = bridge.replace(
                targetName = todayName,
                fromName = tmpName,
                expectedOldDigest = sha256(oldBytes),
                expectedNewDigest = sha256(newBytes),
                expectedNewBytes = newBytes.size.toLong(),
                setAsideCandidates = arrayOf(setAside1)
            )
            inReplace = false

            assertTrue("$label: swap must have fired while rereading temp copy", swappedDuringTempReread)
            assertEquals(
                "$label: replace() must detect the changed bytes LAST and return file_changed without renaming",
                BackupFolderCallbacks.ERROR_FILE_CHANGED,
                replaceErr
            )
            assertArrayEquals("$label: other file must keep its name and bytes", replacementBytes, files[todayName])
            assertArrayEquals("$label: moved backup must keep its bytes at $archiveName", oldBytes, files[archiveName])
            assertFalse("$label: no set-aside file may be created", files.containsKey(setAside1))

            // Fallback set-aside rename after file_changed must also refuse and move nothing.
            assertEquals("source_bytes_changed", bridge.rename(todayName, setAside1))
            assertArrayEquals("$label: other file stays untouched after fallback rename", replacementBytes, files[todayName])
            assertFalse("$label: no set-aside file created by fallback", files.containsKey(setAside1))
            assertNull(bridge.deleteOwnTemp(tmpName, sha256(newBytes)))
            assertFalse(files.containsKey(tmpName))
        }

        // Case 1: Different size (18 bytes replacing 4096 bytes) during temp reread.
        runSwapDuringTempRereadCase("different-size", otherDifferentSize)
        // Case 2: Same size, different bytes (4096 bytes replacing 4096 bytes) during temp reread.
        runSwapDuringTempRereadCase("same-size-other-bytes", otherSameSize)

        // Case 3: In rename() to a set-aside name, swap happens during the pre-rename listing
        // (the 2nd queryChildren inside rename, after source lookup) -> listing must run BEFORE
        // reading today's bytes so rename catches it and moves nothing!
        val files3 = linkedMapOf(todayName to oldBytes.copyOf())
        var inSetAsideRename = false
        var renameListCalls = 0
        var swappedDuringRenameListing = false
        val ops3 = object : SafDocumentOps {
            private fun nameOf(handle: Any): String = (handle as String).removePrefix(prefix)
            override fun queryChildren(): List<SafChildEntry> {
                if (inSetAsideRename) {
                    renameListCalls += 1
                    if (renameListCalls == 2 && !swappedDuringRenameListing && files3.containsKey(todayName)) {
                        swappedDuringRenameListing = true
                        files3[archiveName] = files3.remove(todayName)!!
                        files3[todayName] = otherSameSize.copyOf()
                    }
                }
                return files3.entries.map { (name, bytes) ->
                    val id = prefix + name
                    SafChildEntry(id, id, name, "application/octet-stream", bytes.size.toLong())
                }
            }
            override fun queryDisplayName(handle: Any): String? {
                val n = nameOf(handle)
                return if (files3.containsKey(n)) n else null
            }
            override fun createDocument(mimeType: String, displayName: String): Any? = null
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val oldName = nameOf(handle)
                val bytes = files3[oldName] ?: return null
                if (files3.containsKey(displayName)) return null
                files3.remove(oldName)
                files3[displayName] = bytes
                return prefix + displayName
            }
            override fun deleteDocument(handle: Any): Boolean = files3.remove(nameOf(handle)) != null
            override fun openInputStream(handle: Any): java.io.InputStream? =
                files3[nameOf(handle)]?.let { java.io.ByteArrayInputStream(it) }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? = null
            override fun queryAssetLength(handle: Any): Long? = files3[nameOf(handle)]?.size?.toLong()
        }
        val bridge3 = SafBackupFolderBridge(ops3)
        assertEquals(sha256(oldBytes), bridge3.digestOf(todayName))
        inSetAsideRename = true
        val renameErr3 = bridge3.rename(todayName, setAside1)
        inSetAsideRename = false
        assertTrue("Swap must have fired during pre-rename listing", swappedDuringRenameListing)
        assertEquals("source_bytes_changed", renameErr3)
        assertArrayEquals(otherSameSize, files3[todayName])
        assertArrayEquals(oldBytes, files3[archiveName])
        assertFalse(files3.containsKey(setAside1))
    }

    @Test
    fun finalCheckPoint2WorkerExceptionsAreNotSwallowedByDefaultAndCapturedOnlyWhenTestOptedIn() {
        val storage = tempFolder.newFolder("fc-p2-worker-eh")
        val dbPath = File(storage, "ring.db").absolutePath
        val ctx = selfAppContext()
        val prevBridge = BackupAndRestoreHost.folderBridgeFactory
        val prevCheck = BackupAndRestoreHost.checkBackupFolderCall
        val prevDefaultHandler = Thread.getDefaultUncaughtExceptionHandler()
        val validUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
        try {
            // 1. Default production behavior (capture OFF): uncaught exception MUST NOT be
            //    swallowed by BackupAndRestoreHost — it reaches the JVM/Android default handler!
            BackupAndRestoreHost.resetForTest()
            BackupAndRestoreHost.setCaptureWorkerErrorsForTest(false)
            val defaultHit = CountDownLatch(1)
            val defaultCaught = java.util.concurrent.atomic.AtomicReference<Throwable?>(null)
            Thread.setDefaultUncaughtExceptionHandler { _, t ->
                defaultCaught.compareAndSet(null, t)
                defaultHit.countDown()
            }
            BackupAndRestoreHost.folderBridgeFactory = { _, _, _ ->
                throw IllegalStateException("simulated-uncaught-worker-crash-default")
            }
            BackupAndRestoreHost.handlePickedBackupFolderUri(
                appCtx = ctx,
                storageDir = storage,
                dbPath = dbPath,
                uriString = validUri,
                onStarted = {},
                folderNameProvider = { "Raavu" },
                releaseIfRejected = {},
                tzId = "America/Chicago",
                use24h = true,
                localeId = "en-US",
                allowLocal = false
            )
            assertTrue(
                "With test capture OFF, uncaught worker exception must reach default UncaughtExceptionHandler",
                defaultHit.await(5, TimeUnit.SECONDS)
            )
            assertEquals("simulated-uncaught-worker-crash-default", defaultCaught.get()?.message)
            assertTrue("Replacement worker thread should drain cleanly", BackupAndRestoreHost.awaitIdleForTest(5_000L))
            assertNull(
                "With test capture OFF, BackupAndRestoreHost must not swallow or store the exception",
                BackupAndRestoreHost.takeWorkerErrorForTest()
            )

            // 2. Test-opt-in mode (capture ON): exception is captured in takeWorkerErrorForTest()
            //    and does NOT hit the default UncaughtExceptionHandler.
            BackupAndRestoreHost.resetForTest()
            BackupAndRestoreHost.setCaptureWorkerErrorsForTest(true)
            val defaultHitWhileCaptured = AtomicBoolean(false)
            Thread.setDefaultUncaughtExceptionHandler { _, _ ->
                defaultHitWhileCaptured.set(true)
            }
            BackupAndRestoreHost.folderBridgeFactory = { _, _, _ ->
                throw IllegalStateException("simulated-uncaught-worker-crash-captured")
            }
            BackupAndRestoreHost.handlePickedBackupFolderUri(
                appCtx = ctx,
                storageDir = storage,
                dbPath = dbPath,
                uriString = validUri,
                onStarted = {},
                folderNameProvider = { "Raavu" },
                releaseIfRejected = {},
                tzId = "America/Chicago",
                use24h = true,
                localeId = "en-US",
                allowLocal = false
            )
            assertTrue("Worker queue should drain after captured crash", BackupAndRestoreHost.awaitIdleForTest(5_000L))
            val captured = BackupAndRestoreHost.takeWorkerErrorForTest()
            assertNotNull("With test capture ON, takeWorkerErrorForTest() must return the exception", captured)
            assertEquals("simulated-uncaught-worker-crash-captured", captured?.message)
            assertFalse(
                "With test capture ON, default UncaughtExceptionHandler should not fire",
                defaultHitWhileCaptured.get()
            )
        } finally {
            Thread.setDefaultUncaughtExceptionHandler(prevDefaultHandler)
            BackupAndRestoreHost.setCaptureWorkerErrorsForTest(false)
            BackupAndRestoreHost.folderBridgeFactory = prevBridge
            BackupAndRestoreHost.checkBackupFolderCall = prevCheck
            BackupAndRestoreHost.resetForTest()
        }
    }

    @Test
    fun codexCheckPoint1PathIdsConflictRenameSameAndOtherBytesRestoresOldAndPreservesIncoming() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val conflictName = "ring-phone-2026-11-16.set-aside-1.db (1).gz"
        val oldBytes = ByteArray(4096) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val newBytes = ByteArray(6144) { i -> ((i * 17 + 13) and 0xFF).toByte() }
        val otherIncomingBytes = "incoming-other-backup-bytes".toByteArray(StandardCharsets.UTF_8)
        val blockerAtTodayBytes = "unrelated-blocker-at-today".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val prefix = "primary:Documents/Raavu/"

        fun buildUniqueConflictName(files: Map<String, ByteArray>, requested: String): String {
            if (!files.containsKey(requested)) return requested
            val dot = requested.lastIndexOf('.')
            val base = if (dot > 0) requested.substring(0, dot) else requested
            val ext = if (dot > 0) requested.substring(dot) else ""
            var n = 1
            while (true) {
                val cand = "$base ($n)$ext"
                if (!files.containsKey(cand)) return cand
                n += 1
            }
        }

        fun runCase(
            label: String,
            incomingBytes: ByteArray,
            refuseMoveBack: Boolean = false,
            occupyTodayBeforeMoveBack: Boolean = false
        ) {
            val files = linkedMapOf(todayName to oldBytes.copyOf())
            var inReplace = false
            var incomingLanded = false
            var blockerLanded = false
            val deletedNames = mutableListOf<String>()
            val ops = object : SafDocumentOps {
                private fun nameOf(handle: Any): String = (handle as String).removePrefix(prefix)
                override fun queryChildren(): List<SafChildEntry> =
                    files.entries.map { (name, bytes) ->
                        val id = prefix + name
                        SafChildEntry(id, id, name, "application/octet-stream", bytes.size.toLong())
                    }
                override fun queryDisplayName(handle: Any): String? {
                    val n = nameOf(handle)
                    return if (files.containsKey(n)) n else null
                }
                override fun createDocument(mimeType: String, displayName: String): Any? {
                    val actual = buildUniqueConflictName(files, displayName)
                    files[actual] = ByteArray(0)
                    return prefix + actual
                }
                override fun renameDocument(handle: Any, displayName: String): Any? {
                    val oldName = nameOf(handle)
                    val bytes = files[oldName] ?: return null
                    if (refuseMoveBack && oldName == conflictName && displayName == todayName) {
                        return null
                    }
                    val actual = buildUniqueConflictName(files, displayName)
                    files.remove(oldName)
                    files[actual] = bytes
                    if (occupyTodayBeforeMoveBack && oldName == todayName && actual == conflictName && !blockerLanded) {
                        blockerLanded = true
                        files[todayName] = blockerAtTodayBytes.copyOf()
                    }
                    return prefix + actual
                }
                override fun deleteDocument(handle: Any): Boolean {
                    val n = nameOf(handle)
                    deletedNames.add(n)
                    return files.remove(n) != null
                }
                override fun openInputStream(handle: Any): java.io.InputStream? {
                    val n = nameOf(handle)
                    val bytes = files[n]?.copyOf() ?: return null
                    // Simulate an incoming file landing in slot 1 while replace() reads today's file.
                    if (inReplace && n == todayName && !incomingLanded) {
                        incomingLanded = true
                        files[setAside1] = incomingBytes.copyOf()
                    }
                    return java.io.ByteArrayInputStream(bytes)
                }
                override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                    val n = nameOf(handle)
                    if (!files.containsKey(n)) return null
                    return object : java.io.ByteArrayOutputStream() {
                        override fun close() {
                            super.close()
                            files[n] = toByteArray()
                        }
                    }
                }
                override fun queryAssetLength(handle: Any): Long? = files[nameOf(handle)]?.size?.toLong()
            }

            val bridge = SafBackupFolderBridge(ops)
            assertEquals(oldBytes.size.toLong(), bridge.sizeOf(todayName))
            assertEquals(sha256(oldBytes), bridge.digestOf(todayName))
            assertNull(bridge.create(tmpName, newBytes))

            inReplace = true
            val err = bridge.replace(
                targetName = todayName,
                fromName = tmpName,
                expectedOldDigest = sha256(oldBytes),
                expectedNewDigest = sha256(newBytes),
                expectedNewBytes = newBytes.size.toLong(),
                setAsideCandidates = arrayOf(setAside1)
            )
            inReplace = false

            assertTrue("$label: incoming file must have landed in slot 1 while reading today", incomingLanded)
            assertTrue("$label: nothing may be deleted during replace(), deleted=$deletedNames", deletedNames.isEmpty())
            assertArrayEquals(
                "$label: incoming file at $setAside1 must keep its exact name and bytes",
                incomingBytes,
                files[setAside1]
            )
            if (!refuseMoveBack && !occupyTodayBeforeMoveBack) {
                assertEquals("$label: save must fail after restoring conflict-renamed old copy", "stage_rename_failed", err)
                assertArrayEquals(
                    "$label: today's backup must be moved back under $todayName",
                    oldBytes,
                    files[todayName]
                )
                assertFalse("$label: conflict name $conflictName must not remain after move-back", files.containsKey(conflictName))
            } else {
                assertEquals(
                    "$label: when moving back also fails, error must report the real conflict file name",
                    "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$conflictName",
                    err
                )
                assertArrayEquals(
                    "$label: old backup must stay intact at real conflict name $conflictName",
                    oldBytes,
                    files[conflictName]
                )
                assertEquals(
                    "$label: bridge.digestOf must verify real conflict file $conflictName",
                    sha256(oldBytes),
                    bridge.digestOf(conflictName)
                )
                if (occupyTodayBeforeMoveBack) {
                    assertArrayEquals(
                        "$label: blocker file at $todayName must stay untouched",
                        blockerAtTodayBytes,
                        files[todayName]
                    )
                }
            }
            // Cleanup must delete ONLY our own temp file and never touch the incoming or kept files.
            assertNull(bridge.deleteOwnTemp(tmpName, sha256(newBytes)))
            assertFalse(files.containsKey(tmpName))
            assertArrayEquals(incomingBytes, files[setAside1])
        }

        runCase("same-bytes-incoming-restores-old", incomingBytes = oldBytes.copyOf())
        runCase("other-bytes-incoming-restores-old", incomingBytes = otherIncomingBytes)
        runCase("same-bytes-incoming-move-back-refused", incomingBytes = oldBytes.copyOf(), refuseMoveBack = true)
        runCase("other-bytes-incoming-move-back-refused", incomingBytes = otherIncomingBytes, refuseMoveBack = true)
        runCase("same-bytes-incoming-today-occupied", incomingBytes = oldBytes.copyOf(), occupyTodayBeforeMoveBack = true)
        runCase("other-bytes-incoming-today-occupied", incomingBytes = otherIncomingBytes, occupyTodayBeforeMoveBack = true)
    }

    @Test
    fun codexCheckPoint2TempReplacedWhileReadingTodayIsLeftCompletelyUntouched() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val oldBytes = ByteArray(4096) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val newBytes = ByteArray(6144) { i -> ((i * 17 + 13) and 0xFF).toByte() }
        val substituteDifferentSize = "other-18-byte-file".toByteArray(StandardCharsets.UTF_8)
        val substituteSameSize = ByteArray(newBytes.size) { i -> ((i * 23 + 5) and 0xFF).toByte() }
        assertEquals(18, substituteDifferentSize.size)
        assertEquals(newBytes.size, substituteSameSize.size)
        assertFalse(newBytes.contentEquals(substituteSameSize))
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val prefix = "primary:Documents/Raavu/"

        fun runSubCase(label: String, substituteBytes: ByteArray) {
            val files = linkedMapOf(todayName to oldBytes.copyOf())
            var inReplace = false
            var substituted = false
            val renames = mutableListOf<Pair<String, String>>()
            val deletes = mutableListOf<String>()
            val ops = object : SafDocumentOps {
                private fun nameOf(handle: Any): String = (handle as String).removePrefix(prefix)
                override fun queryChildren(): List<SafChildEntry> =
                    files.entries.map { (name, bytes) ->
                        val id = prefix + name
                        SafChildEntry(id, id, name, "application/octet-stream", bytes.size.toLong())
                    }
                override fun queryDisplayName(handle: Any): String? {
                    val n = nameOf(handle)
                    return if (files.containsKey(n)) n else null
                }
                override fun createDocument(mimeType: String, displayName: String): Any? {
                    if (files.containsKey(displayName)) return null
                    files[displayName] = ByteArray(0)
                    return prefix + displayName
                }
                override fun renameDocument(handle: Any, displayName: String): Any? {
                    val oldName = nameOf(handle)
                    renames.add(oldName to displayName)
                    val bytes = files[oldName] ?: return null
                    if (files.containsKey(displayName)) return null
                    files.remove(oldName)
                    files[displayName] = bytes
                    return prefix + displayName
                }
                override fun deleteDocument(handle: Any): Boolean {
                    val n = nameOf(handle)
                    deletes.add(n)
                    return files.remove(n) != null
                }
                override fun openInputStream(handle: Any): java.io.InputStream? {
                    val n = nameOf(handle)
                    val bytes = files[n]?.copyOf() ?: return null
                    // Replace the temp copy in place (same path-based ID) while today's file is read!
                    if (inReplace && n == todayName && !substituted) {
                        substituted = true
                        files[tmpName] = substituteBytes.copyOf()
                    }
                    return java.io.ByteArrayInputStream(bytes)
                }
                override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                    val n = nameOf(handle)
                    if (!files.containsKey(n)) return null
                    return object : java.io.ByteArrayOutputStream() {
                        override fun close() {
                            super.close()
                            files[n] = toByteArray()
                        }
                    }
                }
                override fun queryAssetLength(handle: Any): Long? = files[nameOf(handle)]?.size?.toLong()
            }

            val bridge = SafBackupFolderBridge(ops)
            assertEquals(oldBytes.size.toLong(), bridge.sizeOf(todayName))
            assertEquals(sha256(oldBytes), bridge.digestOf(todayName))
            assertNull(bridge.create(tmpName, newBytes))

            inReplace = true
            val err = bridge.replace(
                targetName = todayName,
                fromName = tmpName,
                expectedOldDigest = sha256(oldBytes),
                expectedNewDigest = sha256(newBytes),
                expectedNewBytes = newBytes.size.toLong(),
                setAsideCandidates = arrayOf(setAside1)
            )
            inReplace = false

            assertTrue("$label: substitution must have fired while reading today's file", substituted)
            assertEquals("$label: must detect temp mismatch before swap", "new_file_mismatch", err)
            assertTrue(
                "$label: substituted temp file must NEVER be renamed (renames=$renames)",
                renames.none { it.first == tmpName || it.second.contains(".aborted-") }
            )
            assertTrue("$label: nothing may be deleted during replace(), deletes=$deletes", deletes.isEmpty())
            assertArrayEquals("$label: substituted file must keep exact name and bytes", substituteBytes, files[tmpName])
            assertArrayEquals("$label: today's backup must be restored under $todayName", oldBytes, files[todayName])
            assertFalse("$label: no set-aside file may remain", files.containsKey(setAside1))
            assertTrue(
                "$label: no .aborted- file may be created, files=${files.keys}",
                files.keys.none { it.contains(".aborted-") }
            )
            // Post-failure cleanup must also refuse to delete the substituted file!
            assertEquals("digest_mismatch", bridge.deleteOwnTemp(tmpName, sha256(newBytes)))
            assertArrayEquals("$label: cleanup must leave substituted file untouched", substituteBytes, files[tmpName])
        }

        runSubCase("different-size-18-bytes", substituteDifferentSize)
        runSubCase("same-size-other-bytes", substituteSameSize)
    }

    @Test
    fun codexCheckPoint2LocalDirTempReplacedBeforeSwapLeavesSubstitutedFileUntouched() {
        val dir = tempFolder.newFolder("codex-p2-local-dir")
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val oldBytes = ByteArray(2048) { i -> ((i * 19 + 3) and 0xFF).toByte() }
        val newBytes = ByteArray(3072) { i -> ((i * 11 + 5) and 0xFF).toByte() }
        val substitute18 = "other-18-byte-file".toByteArray(StandardCharsets.UTF_8)
        val substituteSameSize = ByteArray(newBytes.size) { i -> ((i * 29 + 9) and 0xFF).toByte() }
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        for ((label, subBytes) in listOf("18-bytes" to substitute18, "same-size" to substituteSameSize)) {
            dir.listFiles()?.forEach { it.delete() }
            File(dir, todayName).writeBytes(oldBytes)
            val bridge = LocalDirBackupFolderBridge(dir)
            assertEquals(sha256(oldBytes), bridge.digestOf(todayName))
            assertNull(bridge.create(tmpName, newBytes))
            bridge.onAfterStageForTest = {
                // Overwrite temp in place before swap (preserving or replacing file).
                File(dir, tmpName).writeBytes(subBytes)
            }
            val err = bridge.replace(
                targetName = todayName,
                fromName = tmpName,
                expectedOldDigest = sha256(oldBytes),
                expectedNewDigest = sha256(newBytes),
                expectedNewBytes = newBytes.size.toLong(),
                setAsideCandidates = arrayOf(setAside1)
            )
            bridge.onAfterStageForTest = null
            assertEquals("$label: LocalDir replace must detect temp mismatch before swap", "new_file_mismatch", err)
            assertArrayEquals("$label: substituted temp keeps exact name and bytes", subBytes, File(dir, tmpName).readBytes())
            assertArrayEquals("$label: today's backup is restored under $todayName", oldBytes, File(dir, todayName).readBytes())
            assertFalse("$label: no set-aside left", File(dir, setAside1).exists())
            assertTrue(
                "$label: no .aborted- file created",
                dir.listFiles()?.none { it.name.contains(".aborted-") } == true
            )
        }
    }

    @Test
    fun codexCheckPoint3LocalDirRefusesOccupiedDestinationWithoutOverwriting() {
        val dir = tempFolder.newFolder("codex-p3-local-dir-no-overwrite")
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val oldBytes = ByteArray(2048) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val newBytes = ByteArray(3072) { i -> ((i * 17 + 13) and 0xFF).toByte() }
        val incomingSlotBytes = "incoming-file-at-slot-1".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        // 1. replace(): incoming file arrives in slot 1 right after today's last read, right before
        //    staging move -> moveWithoutOverwrite MUST refuse (EEXIST) without overwriting slot 1!
        File(dir, todayName).writeBytes(oldBytes)
        val bridge = LocalDirBackupFolderBridge(dir)
        assertEquals(sha256(oldBytes), bridge.digestOf(todayName))
        assertNull(bridge.create(tmpName, newBytes))
        var arrivedInSlot1 = false
        bridge.onBeforeStageMoveForTest = { slot ->
            arrivedInSlot1 = true
            File(dir, slot).writeBytes(incomingSlotBytes)
        }
        val repErr = bridge.replace(
            targetName = todayName,
            fromName = tmpName,
            expectedOldDigest = sha256(oldBytes),
            expectedNewDigest = sha256(newBytes),
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = arrayOf(setAside1)
        )
        bridge.onBeforeStageMoveForTest = null
        assertTrue("Test hook must have placed incoming file in slot 1", arrivedInSlot1)
        assertEquals("stage_rename_failed", repErr)
        assertArrayEquals(
            "Incoming file at $setAside1 must NOT be overwritten by LocalDirBackupFolderBridge",
            incomingSlotBytes,
            File(dir, setAside1).readBytes()
        )
        assertArrayEquals(
            "Today's backup must stay untouched at $todayName",
            oldBytes,
            File(dir, todayName).readBytes()
        )

        // 2. rename(): refuses an already-occupied destination without overwriting it.
        val renErr = bridge.rename(todayName, setAside1)
        assertEquals("destination_exists", renErr)
        assertArrayEquals(incomingSlotBytes, File(dir, setAside1).readBytes())
        assertArrayEquals(oldBytes, File(dir, todayName).readBytes())
    }

    @Test
    fun codexCheckPoint1SwapConflictRenameNeverAdoptsSameBytesOccupantInR6OrRollback() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val oldBytes = ByteArray(2048) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val newBytes = ByteArray(3072) { i -> ((i * 17 + 13) and 0xFF).toByte() }
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val prefix = "primary:Documents/Raavu/"

        val files = linkedMapOf(todayName to oldBytes.copyOf())
        var stagedDone = false
        var incomingAtTodayLanded = false
        val deletes = mutableListOf<String>()
        val renames = mutableListOf<Pair<String, String>>()
        val ops = object : SafDocumentOps {
            private fun nameOf(handle: Any): String = (handle as String).removePrefix(prefix)
            override fun queryChildren(): List<SafChildEntry> =
                files.entries.map { (name, bytes) ->
                    val id = prefix + name
                    SafChildEntry(id, id, name, "application/octet-stream", bytes.size.toLong())
                }
            override fun queryDisplayName(handle: Any): String? {
                val n = nameOf(handle)
                return if (files.containsKey(n)) n else null
            }
            override fun createDocument(mimeType: String, displayName: String): Any? {
                if (files.containsKey(displayName)) return null
                files[displayName] = ByteArray(0)
                return prefix + displayName
            }
            override fun renameDocument(handle: Any, displayName: String): Any? {
                val oldName = nameOf(handle)
                renames.add(oldName to displayName)
                val bytes = files[oldName] ?: return null
                val actual = if (!files.containsKey(displayName)) {
                    displayName
                } else {
                    val dot = displayName.lastIndexOf('.')
                    val base = if (dot > 0) displayName.substring(0, dot) else displayName
                    val ext = if (dot > 0) displayName.substring(dot) else ""
                    "$base (1)$ext"
                }
                files.remove(oldName)
                files[actual] = bytes
                if (oldName == todayName && actual == setAside1) {
                    stagedDone = true
                }
                return prefix + actual
            }
            override fun deleteDocument(handle: Any): Boolean {
                val n = nameOf(handle)
                deletes.add(n)
                return files.remove(n) != null
            }
            override fun openInputStream(handle: Any): java.io.InputStream? {
                val n = nameOf(handle)
                val bytes = files[n]?.copyOf() ?: return null
                // After staging succeeded, while R5 re-reads tmpName right before swap rename,
                // another byte-identical file lands at todayName -> provider conflict-renames
                // our tmpName to "ring-phone-2026-11-16.db (1).gz". R6 and rollback MUST NOT
                // adopt the incoming file at todayName by equal bytes alone!
                if (stagedDone && n == tmpName && !incomingAtTodayLanded) {
                    incomingAtTodayLanded = true
                    files[todayName] = newBytes.copyOf()
                }
                return java.io.ByteArrayInputStream(bytes)
            }
            override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                val n = nameOf(handle)
                if (!files.containsKey(n)) return null
                return object : java.io.ByteArrayOutputStream() {
                    override fun close() {
                        super.close()
                        files[n] = toByteArray()
                    }
                }
            }
            override fun queryAssetLength(handle: Any): Long? = files[nameOf(handle)]?.size?.toLong()
        }

        val bridge = SafBackupFolderBridge(ops)
        assertEquals(oldBytes.size.toLong(), bridge.sizeOf(todayName))
        assertEquals(sha256(oldBytes), bridge.digestOf(todayName))
        assertNull(bridge.create(tmpName, newBytes))

        val err = bridge.replace(
            targetName = todayName,
            fromName = tmpName,
            expectedOldDigest = sha256(oldBytes),
            expectedNewDigest = sha256(newBytes),
            expectedNewBytes = newBytes.size.toLong(),
            setAsideCandidates = arrayOf(setAside1)
        )
        assertTrue("Incoming file must have landed at todayName before swap", incomingAtTodayLanded)
        assertEquals(
            "Must NOT adopt incoming same-bytes occupant or report saved; old copy stays at $setAside1",
            "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAside1",
            err
        )
        assertTrue("Old backup at $setAside1 must NEVER be deleted! deletes=$deletes", deletes.isEmpty())
        assertArrayEquals("Old backup must remain intact at $setAside1", oldBytes, files[setAside1])
        assertArrayEquals("Incoming file at $todayName must stay untouched", newBytes, files[todayName])
        assertTrue(
            "Incoming file at $todayName must NEVER be moved to .aborted- (renames=$renames)",
            renames.none { it.first == todayName && it.second.contains(".aborted-") }
        )
    }

    @Test
    fun renamePathPoint1ConflictRenameRestoresOldAndReportsRealName() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val conflictName = "ring-phone-2026-11-16.set-aside-1.db (1).gz"
        val oldBytes = ByteArray(4096) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val newBytes = ByteArray(6144) { i -> ((i * 17 + 13) and 0xFF).toByte() }
        val otherIncomingBytes = "incoming-other-backup-bytes".toByteArray(StandardCharsets.UTF_8)
        val blockerAtTodayBytes = "unrelated-blocker-at-today".toByteArray(StandardCharsets.UTF_8)
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val prefix = "primary:Documents/Raavu/"

        fun buildUniqueConflictName(files: Map<String, ByteArray>, requested: String): String {
            if (!files.containsKey(requested)) return requested
            val dot = requested.lastIndexOf('.')
            val base = if (dot > 0) requested.substring(0, dot) else requested
            val ext = if (dot > 0) requested.substring(dot) else ""
            var n = 1
            while (true) {
                val cand = "$base ($n)$ext"
                if (!files.containsKey(cand)) return cand
                n += 1
            }
        }

        fun runCase(
            label: String,
            incomingBytes: ByteArray,
            refuseMoveBack: Boolean = false,
            occupyTodayBeforeMoveBack: Boolean = false
        ) {
            val files = linkedMapOf(todayName to oldBytes.copyOf())
            var inSetAsideRename = false
            var incomingLanded = false
            var blockerLanded = false
            val deletedNames = mutableListOf<String>()
            val ops = object : SafDocumentOps {
                private fun nameOf(handle: Any): String = (handle as String).removePrefix(prefix)
                override fun queryChildren(): List<SafChildEntry> =
                    files.entries.map { (name, bytes) ->
                        val id = prefix + name
                        SafChildEntry(id, id, name, "application/octet-stream", bytes.size.toLong())
                    }
                override fun queryDisplayName(handle: Any): String? {
                    val n = nameOf(handle)
                    return if (files.containsKey(n)) n else null
                }
                override fun createDocument(mimeType: String, displayName: String): Any? {
                    val actual = buildUniqueConflictName(files, displayName)
                    files[actual] = ByteArray(0)
                    return prefix + actual
                }
                override fun renameDocument(handle: Any, displayName: String): Any? {
                    val oldName = nameOf(handle)
                    val bytes = files[oldName] ?: return null
                    if (refuseMoveBack && oldName == conflictName && displayName == todayName) {
                        return null
                    }
                    val actual = buildUniqueConflictName(files, displayName)
                    files.remove(oldName)
                    files[actual] = bytes
                    if (occupyTodayBeforeMoveBack && oldName == todayName && actual == conflictName && !blockerLanded) {
                        blockerLanded = true
                        files[todayName] = blockerAtTodayBytes.copyOf()
                    }
                    return prefix + actual
                }
                override fun deleteDocument(handle: Any): Boolean {
                    val n = nameOf(handle)
                    deletedNames.add(n)
                    return files.remove(n) != null
                }
                override fun openInputStream(handle: Any): java.io.InputStream? {
                    val n = nameOf(handle)
                    val bytes = files[n]?.copyOf() ?: return null
                    // Simulate another file landing in slot 1 while rename(today -> setAside1) reads today's file.
                    if (inSetAsideRename && n == todayName && !incomingLanded) {
                        incomingLanded = true
                        files[setAside1] = incomingBytes.copyOf()
                    }
                    return java.io.ByteArrayInputStream(bytes)
                }
                override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                    val n = nameOf(handle)
                    if (!files.containsKey(n)) return null
                    return object : java.io.ByteArrayOutputStream() {
                        override fun close() {
                            super.close()
                            files[n] = toByteArray()
                        }
                    }
                }
                override fun queryAssetLength(handle: Any): Long? = files[nameOf(handle)]?.size?.toLong()
            }

            val bridge = SafBackupFolderBridge(ops)
            assertEquals(oldBytes.size.toLong(), bridge.sizeOf(todayName))
            assertEquals(sha256(oldBytes), bridge.digestOf(todayName))
            assertNull(bridge.create(tmpName, newBytes))

            inSetAsideRename = true
            val err = bridge.rename(todayName, setAside1)
            inSetAsideRename = false

            assertTrue("$label: incoming file must have landed in slot 1 while reading today", incomingLanded)
            assertTrue("$label: nothing may be deleted, deleted=$deletedNames", deletedNames.isEmpty())
            assertArrayEquals(
                "$label: incoming file at $setAside1 must keep its exact name and bytes",
                incomingBytes,
                files[setAside1]
            )
            if (!refuseMoveBack && !occupyTodayBeforeMoveBack) {
                assertEquals("$label: rename must fail after restoring conflict-renamed old copy", "rename_name_mismatch", err)
                assertArrayEquals(
                    "$label: today's backup must be moved back under $todayName",
                    oldBytes,
                    files[todayName]
                )
                assertFalse("$label: conflict name $conflictName must not remain after move-back", files.containsKey(conflictName))
            } else {
                assertEquals(
                    "$label: when moving back fails, rename must return kept_as:<real conflict name>",
                    "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$conflictName",
                    err
                )
                assertArrayEquals(
                    "$label: old backup must remain intact at real conflict name $conflictName",
                    oldBytes,
                    files[conflictName]
                )
                assertEquals(
                    "$label: bridge.digestOf must verify real conflict file $conflictName",
                    sha256(oldBytes),
                    bridge.digestOf(conflictName)
                )
                if (occupyTodayBeforeMoveBack) {
                    assertArrayEquals(
                        "$label: blocker file at $todayName must stay untouched",
                        blockerAtTodayBytes,
                        files[todayName]
                    )
                }
            }
            assertNull(bridge.deleteOwnTemp(tmpName, sha256(newBytes)))
            assertFalse(files.containsKey(tmpName))
            assertArrayEquals(incomingBytes, files[setAside1])
        }

        runCase("same-bytes-incoming-restores-old", incomingBytes = oldBytes.copyOf())
        runCase("other-bytes-incoming-restores-old", incomingBytes = otherIncomingBytes)
        runCase("same-bytes-incoming-move-back-refused", incomingBytes = oldBytes.copyOf(), refuseMoveBack = true)
        runCase("other-bytes-incoming-move-back-refused", incomingBytes = otherIncomingBytes, refuseMoveBack = true)
        runCase("same-bytes-incoming-today-occupied", incomingBytes = oldBytes.copyOf(), occupyTodayBeforeMoveBack = true)
        runCase("other-bytes-incoming-today-occupied", incomingBytes = otherIncomingBytes, occupyTodayBeforeMoveBack = true)
    }

    @Test
    fun renamePathPoint2TempReplacedBeforeRenameIsLeftUntouchedForSetAsideAndFirstCopy() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val tmpName = ".$todayName.tmp"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val oldBytes = ByteArray(4096) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val newBytes = ByteArray(6144) { i -> ((i * 17 + 13) and 0xFF).toByte() }
        val substituteDifferentSize = "other-18-byte-file".toByteArray(StandardCharsets.UTF_8)
        val substituteSameSize = ByteArray(newBytes.size) { i -> ((i * 23 + 5) and 0xFF).toByte() }
        assertEquals(18, substituteDifferentSize.size)
        assertEquals(newBytes.size, substituteSameSize.size)
        assertFalse(newBytes.contentEquals(substituteSameSize))
        fun sha256(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val prefix = "primary:Documents/Raavu/"
        val localFile = tempFolder.newFile("rename-p2-new.locked")
        localFile.writeBytes(newBytes)

        fun runCase(label: String, isFirstCopyOfDay: Boolean, substituteBytes: ByteArray) {
            val files = LinkedHashMap<String, ByteArray>()
            if (!isFirstCopyOfDay) {
                files[todayName] = oldBytes.copyOf()
            }
            var inFinalRename = false
            var inSetAsideRename = false
            var substituted = false
            val renames = mutableListOf<Pair<String, String>>()
            val deletes = mutableListOf<String>()
            val ops = object : SafDocumentOps {
                private fun nameOf(handle: Any): String = (handle as String).removePrefix(prefix)
                override fun queryChildren(): List<SafChildEntry> {
                    // For first-copy-of-day, replace .tmp during the pre-rename listing of rename(tmp -> today)!
                    if (isFirstCopyOfDay && inFinalRename && !substituted && files.containsKey(tmpName)) {
                        substituted = true
                        files[tmpName] = substituteBytes.copyOf()
                    }
                    return files.entries.map { (name, bytes) ->
                        val id = prefix + name
                        SafChildEntry(id, id, name, "application/octet-stream", bytes.size.toLong())
                    }
                }
                override fun queryDisplayName(handle: Any): String? {
                    val n = nameOf(handle)
                    return if (files.containsKey(n)) n else null
                }
                override fun createDocument(mimeType: String, displayName: String): Any? {
                    if (files.containsKey(displayName)) return null
                    files[displayName] = ByteArray(0)
                    return prefix + displayName
                }
                override fun renameDocument(handle: Any, displayName: String): Any? {
                    val oldName = nameOf(handle)
                    renames.add(oldName to displayName)
                    val bytes = files[oldName] ?: return null
                    if (files.containsKey(displayName)) return null
                    files.remove(oldName)
                    files[displayName] = bytes
                    return prefix + displayName
                }
                override fun deleteDocument(handle: Any): Boolean {
                    val n = nameOf(handle)
                    deletes.add(n)
                    return files.remove(n) != null
                }
                override fun openInputStream(handle: Any): java.io.InputStream? {
                    val n = nameOf(handle)
                    val bytes = files[n]?.copyOf() ?: return null
                    // For set-aside path, replace .tmp while rename(today -> setAside1) reads today's file!
                    if (!isFirstCopyOfDay && inSetAsideRename && n == todayName && !substituted) {
                        substituted = true
                        files[tmpName] = substituteBytes.copyOf()
                    }
                    return java.io.ByteArrayInputStream(bytes)
                }
                override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? {
                    val n = nameOf(handle)
                    if (!files.containsKey(n)) return null
                    return object : java.io.ByteArrayOutputStream() {
                        override fun close() {
                            super.close()
                            files[n] = toByteArray()
                        }
                    }
                }
                override fun queryAssetLength(handle: Any): Long? = files[nameOf(handle)]?.size?.toLong()
            }

            val bridge = SafBackupFolderBridge(ops)
            if (!isFirstCopyOfDay) {
                assertEquals(oldBytes.size.toLong(), bridge.sizeOf(todayName))
                assertEquals(sha256(oldBytes), bridge.digestOf(todayName))
            }
            assertNull(bridge.copyLocalFile(localFile.absolutePath, tmpName))
            assertEquals(newBytes.size.toLong(), bridge.sizeOf(tmpName))
            assertEquals(sha256(newBytes), bridge.digestOf(tmpName))

            if (!isFirstCopyOfDay) {
                inSetAsideRename = true
                assertNull(bridge.rename(todayName, setAside1))
                inSetAsideRename = false
            }

            inFinalRename = true
            val finalErr = bridge.rename(tmpName, todayName)
            inFinalRename = false

            assertTrue("$label: substitution must have fired", substituted)
            assertEquals("$label: rename(tmp -> today) must detect mismatch BEFORE renaming", "new_file_mismatch", finalErr)
            assertTrue(
                "$label: substituted temp file must NEVER be renamed (renames=$renames)",
                renames.none { it.first == tmpName || it.second.contains(".aborted-") }
            )
            assertTrue("$label: nothing may be deleted, deletes=$deletes", deletes.isEmpty())
            assertArrayEquals("$label: substituted file must keep exact name and bytes", substituteBytes, files[tmpName])
            if (isFirstCopyOfDay) {
                assertFalse("$label: todayName must not exist on failed first copy", files.containsKey(todayName))
            } else {
                // Swift side then puts the old backup back from setAside1 -> todayName cleanly!
                assertNull(bridge.rename(setAside1, todayName))
                assertArrayEquals("$label: old backup must be restored under $todayName", oldBytes, files[todayName])
                assertFalse("$label: no set-aside left after restore", files.containsKey(setAside1))
            }
            assertEquals("digest_mismatch", bridge.deleteOwnTemp(tmpName, sha256(newBytes)))
            assertArrayEquals("$label: cleanup must leave substituted file untouched", substituteBytes, files[tmpName])
        }

        runCase("set-aside-18-bytes", isFirstCopyOfDay = false, substituteBytes = substituteDifferentSize)
        runCase("set-aside-same-size", isFirstCopyOfDay = false, substituteBytes = substituteSameSize)
        runCase("first-copy-18-bytes", isFirstCopyOfDay = true, substituteBytes = substituteDifferentSize)
        runCase("first-copy-same-size", isFirstCopyOfDay = true, substituteBytes = substituteSameSize)
    }
}
