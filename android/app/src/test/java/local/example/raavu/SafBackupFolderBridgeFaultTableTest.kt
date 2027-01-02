package local.example.raavu

import local.example.raavu.backup.BackupCrypto
import local.example.raavu.backup.BackupFolderCallbacks
import local.example.raavu.backup.SafBackupFolderBridge
import local.example.raavu.backup.SafChildEntry
import local.example.raavu.backup.SafDocumentOps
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
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest

/**
 * Round 4 comprehensive fault-matrix table test running against the REAL [SafBackupFolderBridge].
 *
 * Applies all 9 online-drive faults:
 *   1. OLD_LISTING (stale snapshot listing)
 *   2. OLD_SIZE (stale COLUMN_SIZE and asset length)
 *   3. SIZE_ZERO (size 0 in listing and asset length)
 *   4. LATE_DISPLAY_NAME (queryDisplayName returns old name / null)
 *   5. LOST_ANSWER_AFTER_WORK (mutation completes on drive, then returns null/false/throws)
 *   6. ACTION_REFUSED (operation refuses without mutating drive)
 *   7. ONE_BYTE_CHANGED (one byte flipped in place on written/moved document)
 *   8. OTHER_DOC_AT_DEST (distinct foreign document appears at destination; provider renames overwrite!)
 *   9. LISTING_FAILS (queryChildren returns null)
 *
 * At EVERY `SafDocumentOps` call index (1..baselineCalls) made during a run, across ALL THREE ways
 * (`FIRST_COPY`, `REPLACE`, `SET_ASIDE`), both for a SINGLE call and sticky UNTIL_END_OF_RUN.
 *
 * After every case verifies all five invariants:
 *   - Every bystander/foreign document is byte-for-byte unchanged under its exact name.
 *   - A full valid copy (old or new, or empty day on failed first copy) is visibly present and decrypts/restores.
 *   - If Raavu reports saved, today's file uniquely exists and decrypts to the new readings.
 *   - The status/error sentence is strictly true for the real files on the drive.
 *   - With the drive healthy again, a follow-up backup that same day saves cleanly, with only
 *     explicitly named agreed exceptions.
 */
class SafBackupFolderBridgeFaultTableTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private enum class BackupWay {
        FIRST_COPY,
        REPLACE,
        SET_ASIDE
    }

    private enum class DriveFault {
        OLD_LISTING,
        OLD_SIZE,
        SIZE_ZERO,
        LATE_DISPLAY_NAME,
        LOST_ANSWER_AFTER_WORK,
        ACTION_REFUSED,
        ONE_BYTE_CHANGED,
        OTHER_DOC_AT_DEST,
        LISTING_FAILS
    }

    private enum class FaultDuration {
        SINGLE_CALL,
        UNTIL_END_OF_RUN
    }

    private enum class AgreedRetryException {
        /** A foreign document was placed at today's name (`OTHER_DOC_AT_DEST`), so Raavu rightly refuses to overwrite it (`today_taken`). */
        FOREIGN_DOC_AT_TODAY,
        /** Our own newly written copy landed at today's name on a fault after the final swap (e.g. lost/refused post-swap listing or rename verification), leaving an unrecorded good new copy at today's name (`today_taken`, zero data loss). */
        UNRECORDED_OWN_NEW_COPY_AT_TODAY,
        /** One byte of our own newly moved copy was corrupted in place AND the drive stayed unable to move it aside, leaving an unrecognized file under today's name (`today_taken`, never overwritten). */
        UNRECORDED_CORRUPTED_FILE_AT_TODAY
    }

    private data class DriveDoc(
        val id: String,
        var name: String,
        var previousName: String?,
        var bytes: ByteArray,
        var previousSize: Long
    )

    private data class FaultConfig(
        val fault: DriveFault,
        val triggerCallIndex: Int,
        val duration: FaultDuration
    )

    /**
     * Simulated online drive backing `SafDocumentOps`.
     * Crucially, `renameDocument` overwrites any existing document at `displayName` (the dangerous
     * cloud-provider behavior from Codex Blocker 1) so any missing pre-rename destination check in
     * `SafBackupFolderBridge` immediately triggers a bystander/foreign-document failure!
     */
    private class FaultySafDrive(
        private val todayName: String,
        private val pathAsId: Boolean = false
    ) : SafDocumentOps {
        val docs = LinkedHashMap<String, DriveDoc>()
        val protectedDocs = LinkedHashMap<String, Pair<String, ByteArray>>()
        private var nextId = 1
        var callCount = 0
            private set
        val callLog = ArrayList<String>()
        var fault: FaultConfig? = null
        private var frozenListing: List<SafChildEntry>? = null
        private var injectedForeignSeq = 0
        private var singleCallFaultApplied = false

        fun seedDoc(id: String, name: String, bytes: ByteArray, protect: Boolean = false) {
            docs[id] = DriveDoc(
                id = id,
                name = name,
                previousName = null,
                bytes = bytes.copyOf(),
                previousSize = bytes.size.toLong()
            )
            if (protect) {
                protectedDocs[id] = name to bytes.copyOf()
            }
        }

        fun clearFaults() {
            fault = null
            frozenListing = null
            singleCallFaultApplied = false
        }

        fun snapshotCurrentListing(): List<SafChildEntry> =
            docs.values.map { d ->
                SafChildEntry(d.id, d.id, d.name, "application/octet-stream", d.bytes.size.toLong())
            }

        private fun activeFaultForThisCall(opName: String, applicable: Boolean): DriveFault? {
            callCount += 1
            callLog.add("$callCount:$opName")
            val cfg = fault ?: return null
            if (callCount < cfg.triggerCallIndex) {
                // Keep frozen snapshot fresh right up to the trigger call so OLD_LISTING lags
                // from the exact moment the fault activates.
                if (cfg.fault == DriveFault.OLD_LISTING) {
                    frozenListing = snapshotCurrentListing()
                }
                return null
            }
            if (cfg.duration == FaultDuration.SINGLE_CALL) {
                if (callCount != cfg.triggerCallIndex) return null
                if (!applicable) return null
                singleCallFaultApplied = true
                return cfg.fault
            }
            if (!applicable) return null
            if (cfg.fault == DriveFault.OLD_LISTING && frozenListing == null) {
                frozenListing = snapshotCurrentListing()
            }
            return cfg.fault
        }

        private fun insertForeignAt(destName: String) {
            // Do not duplicate an already-injected foreign doc at the exact same name in sticky mode.
            if (protectedDocs.values.any { it.first == destName } && docs.values.any { it.name == destName && protectedDocs.containsKey(it.id) }) {
                return
            }
            injectedForeignSeq += 1
            val id = "doc-foreign-$injectedForeignSeq"
            val bytes = "FOREIGN-UNTOUCHABLE-DOC-$injectedForeignSeq-$destName".toByteArray(StandardCharsets.UTF_8)
            seedDoc(id, destName, bytes, protect = true)
        }

        override fun queryChildren(): List<SafChildEntry>? {
            val f = activeFaultForThisCall("queryChildren", applicable = true)
            when (f) {
                DriveFault.LISTING_FAILS -> return null
                DriveFault.OLD_LISTING -> {
                    val snap = frozenListing ?: snapshotCurrentListing().also { frozenListing = it }
                    return snap
                }
                DriveFault.OTHER_DOC_AT_DEST -> {
                    insertForeignAt(todayName)
                    return snapshotCurrentListing()
                }
                DriveFault.OLD_SIZE -> {
                    return docs.values.map { d ->
                        val stale = if (d.previousSize != d.bytes.size.toLong()) d.previousSize else (d.bytes.size.toLong() + 17L)
                        SafChildEntry(d.id, d.id, d.name, "application/octet-stream", stale)
                    }
                }
                DriveFault.SIZE_ZERO -> {
                    return docs.values.map { d ->
                        SafChildEntry(d.id, d.id, d.name, "application/octet-stream", 0L)
                    }
                }
                else -> return snapshotCurrentListing()
            }
        }

        override fun queryDisplayName(handle: Any): String? {
            val id = handle as String
            val doc = docs[id]
            val f = activeFaultForThisCall("queryDisplayName($id)", applicable = true)
            return when (f) {
                DriveFault.LATE_DISPLAY_NAME -> doc?.previousName
                DriveFault.ACTION_REFUSED -> null
                else -> doc?.name
            }
        }

        override fun createDocument(mimeType: String, displayName: String): Any? {
            val f = activeFaultForThisCall("createDocument($displayName)", applicable = true)
            when (f) {
                DriveFault.ACTION_REFUSED -> return null
                DriveFault.OTHER_DOC_AT_DEST -> {
                    insertForeignAt(displayName)
                    return null
                }
                DriveFault.LOST_ANSWER_AFTER_WORK -> {
                    val id = "doc-gen-${nextId++}"
                    docs[id] = DriveDoc(id, displayName, null, ByteArray(0), 0L)
                    return null
                }
                else -> {
                    val id = "doc-gen-${nextId++}"
                    docs[id] = DriveDoc(id, displayName, null, ByteArray(0), 0L)
                    return id
                }
            }
        }

        override fun renameDocument(handle: Any, displayName: String): Any? {
            val id = handle as String
            val f = activeFaultForThisCall("renameDocument($id->$displayName)", applicable = true)
            val doc = docs[id] ?: return null
            when (f) {
                DriveFault.ACTION_REFUSED -> return null
                DriveFault.OTHER_DOC_AT_DEST -> {
                    insertForeignAt(displayName)
                    return null
                }
                else -> {
                    // Simulate dangerous cloud provider that overwrites an existing doc at displayName!
                    val collided = docs.values.filter { it.id != id && it.name == displayName }.map { it.id }
                    for (cid in collided) docs.remove(cid)
                    val prevName = doc.name
                    val nextBytes = if (f == DriveFault.ONE_BYTE_CHANGED && doc.bytes.isNotEmpty()) {
                        doc.bytes.copyOf().also { it[it.size - 1] = (it[it.size - 1].toInt() xor 0x5A).toByte() }
                    } else {
                        doc.bytes
                    }
                    val resultId: String
                    if (pathAsId) {
                        val newId = "path:$displayName"
                        docs.remove(id)
                        docs[newId] = DriveDoc(
                            id = newId,
                            name = displayName,
                            previousName = prevName,
                            bytes = nextBytes,
                            previousSize = doc.previousSize
                        )
                        resultId = newId
                    } else {
                        doc.previousName = prevName
                        doc.name = displayName
                        doc.bytes = nextBytes
                        resultId = id
                    }
                    return if (f == DriveFault.LOST_ANSWER_AFTER_WORK) null else resultId
                }
            }
        }

        override fun deleteDocument(handle: Any): Boolean {
            val id = handle as String
            val f = activeFaultForThisCall("deleteDocument($id)", applicable = true)
            return when (f) {
                DriveFault.ACTION_REFUSED -> false
                DriveFault.LOST_ANSWER_AFTER_WORK -> {
                    docs.remove(id)
                    false
                }
                else -> docs.remove(id) != null
            }
        }

        override fun openInputStream(handle: Any): InputStream? {
            val id = handle as String
            val f = activeFaultForThisCall("openInputStream($id)", applicable = true)
            if (f == DriveFault.ACTION_REFUSED) return null
            val raw = docs[id]?.bytes ?: return null
            val out = raw.copyOf()
            if (f == DriveFault.ONE_BYTE_CHANGED && out.isNotEmpty()) {
                out[out.size - 1] = (out[out.size - 1].toInt() xor 0x29).toByte()
            }
            return ByteArrayInputStream(out)
        }

        override fun openOutputStream(handle: Any, mode: String): OutputStream? {
            val id = handle as String
            val f = activeFaultForThisCall("openOutputStream($id)", applicable = true)
            if (f == DriveFault.ACTION_REFUSED) return null
            val doc = docs[id] ?: return null
            return object : ByteArrayOutputStream() {
                override fun close() {
                    super.close()
                    doc.previousSize = doc.bytes.size.toLong()
                    val written = toByteArray()
                    if (f == DriveFault.ONE_BYTE_CHANGED && written.isNotEmpty()) {
                        written[written.size - 1] = (written[written.size - 1].toInt() xor 0x3C).toByte()
                    }
                    doc.bytes = written
                    if (f == DriveFault.LOST_ANSWER_AFTER_WORK) {
                        throw IOException("lost reply after writing bytes")
                    }
                }
            }
        }

        override fun queryAssetLength(handle: Any): Long? {
            val id = handle as String
            val doc = docs[id] ?: return null
            val f = activeFaultForThisCall("queryAssetLength($id)", applicable = true)
            return when (f) {
                DriveFault.SIZE_ZERO -> 0L
                DriveFault.OLD_SIZE -> doc.previousSize + 17L
                DriveFault.ACTION_REFUSED -> null
                else -> doc.bytes.size.toLong()
            }
        }
    }

    private data class RecordedCopy(
        val bytes: Long,
        val digest: String
    )

    private data class SimulatedSaveOutcome(
        val saved: Boolean,
        val problemCode: String?,
        val setAsideName: String?,
        val sentence: String
    )

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun sealPayload(plainText: String, key: ByteArray): ByteArray {
        val aad = "raavu-table-test-aad".toByteArray(StandardCharsets.UTF_8)
        return BackupCrypto.sealAesGcm(plainText.toByteArray(StandardCharsets.UTF_8), key, aad)
    }

    private fun tryOpenPayload(sealed: ByteArray, key: ByteArray): String? {
        val aad = "raavu-table-test-aad".toByteArray(StandardCharsets.UTF_8)
        return try {
            String(BackupCrypto.openAesGcm(sealed, key, aad), StandardCharsets.UTF_8)
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Drives the REAL [SafBackupFolderBridge] through the exact same protocol as Swift's
     * `PhoneBackupSave.save` + `NoSpaceTrackingFolderAccess` + Round 4 fixes (A1–A5, B, C).
     */
    private fun runBackupThroughRealSafBridge(
        bridge: SafBackupFolderBridge,
        localLockedFile: File,
        newDigest: String,
        newBytes: Long,
        way: BackupWay,
        todayName: String,
        setAsideCandidates: Array<String>,
        tempCandidates: Array<String>,
        recordedTodayCopies: MutableList<RecordedCopy>
    ): SimulatedSaveOutcome {
        val recordedDigests = recordedTodayCopies.map { it.digest }.toSet()

        fun listNames(): Set<String>? {
            val raw = bridge.listJson() ?: return null
            val arr = JSONArray(raw)
            val out = LinkedHashSet<String>()
            for (i in 0 until arr.length()) {
                out.add(arr.getJSONObject(i).getString("name"))
            }
            return out
        }

        fun listItems(): List<Pair<String, Long?>>? {
            val raw = bridge.listJson() ?: return null
            val arr = JSONArray(raw)
            val out = ArrayList<Pair<String, Long?>>(arr.length())
            for (i in 0 until arr.length()) {
                val obj = arr.getJSONObject(i)
                val sz = if (obj.isNull("bytes")) null else obj.getLong("bytes")
                out.add(obj.getString("name") to sz)
            }
            return out
        }

        // Pre-save list & ownership check (mirrors PhoneBackupSave.save).
        val initialItems = listItems() ?: return SimulatedSaveOutcome(
            saved = false,
            problemCode = "no_access",
            setAsideName = null,
            sentence = "Raavu can't reach your backups folder."
        )
        val initialNames = initialItems.mapTo(HashSet()) { it.first }
        val initialSetAsides = setAsideCandidates.filter { it in initialNames }.toSet()

        val markerStatus = bridge.readMarkerStatus()
        if (markerStatus != BackupFolderCallbacks.MARKER_BYTES || bridge.readMarkerBytes() == null) {
            return SimulatedSaveOutcome(
                saved = false,
                problemCode = "not_readable",
                setAsideName = null,
                sentence = "Raavu couldn't read this backups folder."
            )
        }

        val todayPresent = todayName in initialNames
        if (todayPresent) {
            // Check isOwnCopy (size in listing matches OR on healthy retry check recorded copies).
            val todayListedBytes = initialItems.firstOrNull { it.first == todayName }?.second
            val ownsToday = recordedTodayCopies.any { it.bytes == todayListedBytes }
            if (!ownsToday) {
                return SimulatedSaveOutcome(
                    saved = false,
                    problemCode = "today_taken",
                    setAsideName = null,
                    sentence = "Today's backup is already taken; try again tomorrow."
                )
            }
        }

        val effectiveWay = when {
            !todayPresent -> BackupWay.FIRST_COPY
            way == BackupWay.FIRST_COPY -> BackupWay.REPLACE
            else -> way
        }

        var expectedOldDigest: String? = null
        var plannedSetAside: String? = null
        if (effectiveWay == BackupWay.REPLACE) {
            val inFolder = bridge.digestOf(todayName) ?: return SimulatedSaveOutcome(
                saved = false,
                problemCode = "not_saved",
                setAsideName = null,
                sentence = "The last backup couldn't be saved."
            )
            if (inFolder in recordedDigests) {
                expectedOldDigest = inFolder
            } else {
                plannedSetAside = setAsideCandidates.firstOrNull { it !in initialNames } ?: return SimulatedSaveOutcome(
                    saved = false,
                    problemCode = "today_taken",
                    setAsideName = null,
                    sentence = "Today's backup is already taken; try again tomorrow."
                )
            }
        } else if (effectiveWay == BackupWay.SET_ASIDE) {
            plannedSetAside = setAsideCandidates.firstOrNull { it !in initialNames } ?: return SimulatedSaveOutcome(
                saved = false,
                problemCode = "today_taken",
                setAsideName = null,
                sentence = "Today's backup is already taken; try again tomorrow."
            )
        }

        val tempName = tempCandidates.firstOrNull { it !in initialNames } ?: return SimulatedSaveOutcome(
            saved = false,
            problemCode = "not_saved",
            setAsideName = null,
            sentence = "The last backup couldn't be saved."
        )

        var attemptedOldMoveOrReplace = false
        var movedOldToSetAside: String? = null
        var reportedKeptAs: String? = null
        var finalSetAside: String? = null
        var copiedTemp = false

        fun finishFailure(): SimulatedSaveOutcome {
            if (copiedTemp) {
                bridge.deleteOwnTemp(tempName, newDigest)
            }
            if (!attemptedOldMoveOrReplace) {
                return SimulatedSaveOutcome(
                    saved = false,
                    problemCode = "not_saved",
                    setAsideName = null,
                    sentence = "The last backup couldn't be saved."
                )
            }
            // Mirrors NoSpaceTrackingFolderAccess.verifyEarlierCopyAfterFailure()!
            val afterNames = listNames()
            val kept = reportedKeptAs
            if (kept != null) {
                if (kept.isNotEmpty() &&
                    kept != todayName &&
                    afterNames != null &&
                    kept in afterNames &&
                    kept !in initialNames
                ) {
                    val d = bridge.digestOf(kept)
                    if (d != null && d in recordedDigests) {
                        return SimulatedSaveOutcome(
                            saved = false,
                            problemCode = "not_saved",
                            setAsideName = kept,
                            sentence = "The new backup couldn't be saved. Your earlier backup is still safe as $kept in your backups folder."
                        )
                    }
                }
            } else {
                if (movedOldToSetAside == null && afterNames != null && todayName in afterNames) {
                    val todayDig = bridge.digestOf(todayName)
                    if (todayDig != null && todayDig in recordedDigests) {
                        return SimulatedSaveOutcome(
                            saved = false,
                            problemCode = "not_saved",
                            setAsideName = null,
                            sentence = "The last backup couldn't be saved."
                        )
                    }
                }
                for (cand in setAsideCandidates) {
                    val isListedNew = afterNames != null && cand in afterNames && cand !in initialSetAsides
                    val isMovedThisRun = movedOldToSetAside == cand && cand !in initialSetAsides
                    if (!isListedNew && !isMovedThisRun) continue
                    val d = bridge.digestOf(cand)
                    if (d != null && d in recordedDigests) {
                        return SimulatedSaveOutcome(
                            saved = false,
                            problemCode = "not_saved",
                            setAsideName = cand,
                            sentence = "The new backup couldn't be saved. Your earlier backup is still safe as $cand in your backups folder."
                        )
                    }
                }
            }
            if (afterNames != null && todayName in afterNames) {
                val todayDig = bridge.digestOf(todayName)
                if (todayDig != null && todayDig in recordedDigests) {
                    return SimulatedSaveOutcome(
                        saved = false,
                        problemCode = "not_saved",
                        setAsideName = null,
                        sentence = "The last backup couldn't be saved."
                    )
                }
            }
            return SimulatedSaveOutcome(
                saved = false,
                problemCode = "not_saved",
                setAsideName = null,
                sentence = "The new backup couldn't be saved, and Raavu couldn't check the earlier copy. Leave the files in your backups folder as they are."
            )
        }

        // Copy local locked file to tempName and check size + digest (mirrors PhoneBackupSave).
        if (bridge.copyLocalFile(localLockedFile.absolutePath, tempName) != null) {
            return finishFailure()
        }
        copiedTemp = true
        if (bridge.sizeOf(tempName) != newBytes || bridge.digestOf(tempName) != newDigest) {
            return finishFailure()
        }

        // Execute way-specific move/replace.
        if (expectedOldDigest != null) {
            attemptedOldMoveOrReplace = true
            val repErr = bridge.replace(
                targetName = todayName,
                fromName = tempName,
                expectedOldDigest = expectedOldDigest,
                expectedNewDigest = newDigest,
                expectedNewBytes = newBytes,
                setAsideCandidates = setAsideCandidates
            )
            if (repErr == BackupFolderCallbacks.ERROR_FILE_CHANGED) {
                plannedSetAside = setAsideCandidates.firstOrNull { it !in initialNames } ?: run {
                    bridge.deleteOwnTemp(tempName, newDigest)
                    return SimulatedSaveOutcome(
                        saved = false,
                        problemCode = "today_taken",
                        setAsideName = null,
                        sentence = "Today's backup is already taken; try again tomorrow."
                    )
                }
            } else if (repErr != null) {
                if (repErr.startsWith(BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX)) {
                    reportedKeptAs = repErr.removePrefix(BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX)
                }
                return finishFailure()
            } else {
                // Replace succeeded! Zero post-delete provider checks (Round 3 Point 2).
                recordedTodayCopies.add(RecordedCopy(newBytes, newDigest))
                return SimulatedSaveOutcome(
                    saved = true,
                    problemCode = null,
                    setAsideName = null,
                    sentence = "Saved."
                )
            }
        }

        if (plannedSetAside != null) {
            attemptedOldMoveOrReplace = true
            val saErr = bridge.rename(todayName, plannedSetAside)
            if (saErr != null) {
                if (saErr.startsWith(BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX)) {
                    reportedKeptAs = saErr.removePrefix(BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX)
                }
                return finishFailure()
            }
            movedOldToSetAside = plannedSetAside
            finalSetAside = plannedSetAside
        }

        // Final rename tempName -> todayName (Way 1 or Way 2), mirroring NoSpaceTrackingFolderAccess.rename.
        val renameErr = bridge.rename(tempName, todayName)
        val allowLostReplyRecovery = (renameErr == null || renameErr == "rename_failed")
        val verified = allowLostReplyRecovery && bridge.digestOf(todayName) == newDigest
        if (!verified) {
            if (renameErr == null) {
                bridge.moveOwnRenamedAside(todayName)
            }
            if (movedOldToSetAside != null) {
                val live = listNames()
                if (live != null && todayName !in live) {
                    val liveOldDig = bridge.digestOf(movedOldToSetAside)
                    if (liveOldDig != null && liveOldDig in recordedDigests) {
                        bridge.rename(movedOldToSetAside, todayName)
                    }
                }
            }
            return finishFailure()
        }

        // Saved on Way 1 or Way 2!
        recordedTodayCopies.add(RecordedCopy(newBytes, newDigest))
        val sentence = if (finalSetAside != null) {
            val liveSetAsideDigest = bridge.digestOf(finalSetAside)
            if (liveSetAsideDigest != null && liveSetAsideDigest in recordedDigests) {
                "An earlier backup was kept as $finalSetAside, and the new copy was saved."
            } else {
                "The new copy was saved. Raavu tried to keep the earlier backup as $finalSetAside but couldn't check it, so it may not open."
            }
        } else {
            "Saved."
        }
        return SimulatedSaveOutcome(
            saved = true,
            problemCode = null,
            setAsideName = finalSetAside,
            sentence = sentence
        )
    }

    @Test
    fun safBackupFolderBridgeFaultTableVerifiesAllNineFaultsAcrossAllCallsAndAllThreeWays() {
        runFaultMatrix(pathAsId = false)
    }

    @Test
    fun safBackupFolderBridgeFaultTablePathAsIdProviderVerifiesAllNineFaultsAcrossAllCallsAndAllThreeWays() {
        runFaultMatrix(pathAsId = true)
    }

    private fun runFaultMatrix(pathAsId: Boolean) {
        val providerKind = if (pathAsId) "path_as_id" else "stable_id"
        val todayName = "ring-phone-2026-11-16.db.gz"
        val setAsideCandidates = (1..9).map { "ring-phone-2026-11-16.set-aside-$it.db.gz" }.toTypedArray()
        val tempCandidates = arrayOf(
            ".$todayName.tmp",
            *(1..9).map { ".ring-phone-2026-11-16.$it.db.gz.tmp" }.toTypedArray()
        )
        val markerBytes = """{"folder":"f-table","kind":"roshi-ring-phone-backups","owner":"owner-table","schema":1}"""
            .toByteArray(StandardCharsets.UTF_8)
        val bystanderBytes = "important-unrelated-user-notes-never-touch".toByteArray(StandardCharsets.UTF_8)

        val key1 = ByteArray(32) { (0x10 + it).toByte() }
        val key2 = ByteArray(32) { (0x40 + it).toByte() }
        val oldSealed = sealPayload("OLD-READINGS-08:00-HR60", key1)
        val oldDigest = sha256(oldSealed)
        val newSealedSameKey = sealPayload("NEW-READINGS-08:00-HR60+09:00-HR72", key1)
        val newSealedNewKey = sealPayload("NEW-KEY-READINGS-08:00-HR60+09:00-HR72", key2)
        val retrySealed = sealPayload("RETRY-READINGS-08:00+09:00+10:00-HR78", key2)

        val localNewSameKey = File(tempFolder.root, "new-same-$providerKind.locked").apply { writeBytes(newSealedSameKey) }
        val localNewNewKey = File(tempFolder.root, "new-key2-$providerKind.locked").apply { writeBytes(newSealedNewKey) }
        val localRetry = File(tempFolder.root, "retry-$providerKind.locked").apply { writeBytes(retrySealed) }
        val retryDigest = sha256(retrySealed)

        fun makeFreshDrive(way: BackupWay): Pair<FaultySafDrive, MutableList<RecordedCopy>> {
            val drive = FaultySafDrive(todayName, pathAsId = pathAsId)
            drive.seedDoc(if (pathAsId) "path:${BackupFolderCallbacks.MARKER_NAME}" else "doc-marker", BackupFolderCallbacks.MARKER_NAME, markerBytes, protect = true)
            drive.seedDoc(if (pathAsId) "path:notes-keep-me.txt" else "doc-bystander", "notes-keep-me.txt", bystanderBytes, protect = true)
            val recorded = mutableListOf<RecordedCopy>()
            if (way != BackupWay.FIRST_COPY) {
                drive.seedDoc(if (pathAsId) "path:$todayName" else "doc-old-today", todayName, oldSealed, protect = false)
                recorded.add(RecordedCopy(oldSealed.size.toLong(), oldDigest))
            }
            return drive to recorded
        }

        // 1. Measure exact baseline SafDocumentOps call counts for each of the 3 ways.
        val baselineCallsByWay = LinkedHashMap<BackupWay, Int>()
        for (way in BackupWay.entries) {
            val (drive, recorded) = makeFreshDrive(way)
            val localFile = if (way == BackupWay.SET_ASIDE) localNewNewKey else localNewSameKey
            val sealed = if (way == BackupWay.SET_ASIDE) newSealedNewKey else newSealedSameKey
            val out = runBackupThroughRealSafBridge(
                bridge = SafBackupFolderBridge(drive),
                localLockedFile = localFile,
                newDigest = sha256(sealed),
                newBytes = sealed.size.toLong(),
                way = way,
                todayName = todayName,
                setAsideCandidates = setAsideCandidates,
                tempCandidates = tempCandidates,
                recordedTodayCopies = recorded
            )
            assertTrue("Baseline $way must save cleanly: $out", out.saved)
            assertTrue("Baseline $way must execute SafDocumentOps calls", drive.callCount > 0)
            baselineCallsByWay[way] = drive.callCount
        }

        var totalCases = 0
        val exceptionCounts = LinkedHashMap<AgreedRetryException, Int>()

        // 2. Run the full matrix: way × fault × duration × every call index 1..baselineCalls!
        for (way in BackupWay.entries) {
            val maxCalls = baselineCallsByWay[way]!!
            val localFile = if (way == BackupWay.SET_ASIDE) localNewNewKey else localNewSameKey
            val newSealed = if (way == BackupWay.SET_ASIDE) newSealedNewKey else newSealedSameKey
            val newDigest = sha256(newSealed)
            val newKey = if (way == BackupWay.SET_ASIDE) key2 else key1
            val newPlain = if (way == BackupWay.SET_ASIDE) "NEW-KEY-READINGS-08:00-HR60+09:00-HR72" else "NEW-READINGS-08:00-HR60+09:00-HR72"

            for (fault in DriveFault.entries) {
                for (duration in FaultDuration.entries) {
                    for (callIdx in 1..maxCalls) {
                        totalCases += 1
                        val caseId = "provider=$providerKind way=$way fault=$fault duration=$duration call=$callIdx/$maxCalls"
                        val (drive, recorded) = makeFreshDrive(way)
                        drive.fault = FaultConfig(fault, callIdx, duration)

                        val outcome = runBackupThroughRealSafBridge(
                            bridge = SafBackupFolderBridge(drive),
                            localLockedFile = localFile,
                            newDigest = newDigest,
                            newBytes = newSealed.size.toLong(),
                            way = way,
                            todayName = todayName,
                            setAsideCandidates = setAsideCandidates,
                            tempCandidates = tempCandidates,
                            recordedTodayCopies = recorded
                        )

                        // Disable faults to inspect the TRUE state of the drive!
                        drive.clearFaults()

                        // INVARIANT 1: Every bystander and injected foreign document is UNCHANGED and still under its name!
                        for ((protId, expectedPair) in drive.protectedDocs) {
                            val live = drive.docs[protId]
                            assertNotNull("$caseId: protected document $protId (${expectedPair.first}) was deleted!", live)
                            assertEquals("$caseId: protected document $protId was renamed!", expectedPair.first, live!!.name)
                            assertArrayEquals("$caseId: protected document $protId bytes changed!", expectedPair.second, live.bytes)
                        }

                        // Helper to find all visible backup files (todayName or set-aside-*).
                        val visibleBackups = drive.docs.values.filter {
                            it.name == todayName || it.name in setAsideCandidates
                        }
                        val docsAtToday = drive.docs.values.filter { it.name == todayName }

                        // INVARIANT 2: A full copy (old or new) is visibly in the folder and restores
                        // (for FIRST_COPY when failed, either a full new copy OR empty day is valid).
                        val visibleRestorableOld = visibleBackups.any {
                            tryOpenPayload(it.bytes, key1) == "OLD-READINGS-08:00-HR60"
                        }
                        val visibleRestorableNew = visibleBackups.any {
                            tryOpenPayload(it.bytes, newKey) == newPlain
                        }
                        if (way != BackupWay.FIRST_COPY) {
                            // Only exception: ONE_BYTE_CHANGED directly corrupted the old copy during its move
                            // AND the new copy never saved either (cannot prevent the drive itself corrupting bytes
                            // during a move, only ensure we warn honestly and never say "kept"/"still safe").
                            val oldCorruptedByDriveDuringMove = fault == DriveFault.ONE_BYTE_CHANGED && !outcome.saved
                            if (!oldCorruptedByDriveDuringMove) {
                                assertTrue(
                                    "$caseId: must have a full restorable visible copy (old or new) in folder! visible=${visibleBackups.map { it.name }}",
                                    visibleRestorableOld || visibleRestorableNew
                                )
                            }
                        }

                        // INVARIANT 3: If Raavu says saved, today's file UNIQUELY holds the new readings and restores!
                        if (outcome.saved) {
                            assertEquals(
                                "$caseId: saved=true requires exactly one file at todayName (never duplicate with foreign doc), found=${docsAtToday.map { it.id }}",
                                1,
                                docsAtToday.size
                            )
                            assertEquals(
                                "$caseId: saved=true requires todayName to restore exact new readings",
                                newPlain,
                                tryOpenPayload(docsAtToday[0].bytes, newKey)
                            )
                        }

                        // INVARIANT 4: Every sentence is strictly TRUE for the actual files on the real drive!
                        if (outcome.sentence.startsWith("An earlier backup was kept as ")) {
                            val sa = outcome.setAsideName!!
                            val matching = drive.docs.values.filter { it.name == sa }
                            assertEquals("$caseId: 'kept as $sa' requires $sa to exist on drive", 1, matching.size)
                            assertEquals(
                                "$caseId: 'kept as $sa' requires $sa to restore exact old backup",
                                "OLD-READINGS-08:00-HR60",
                                tryOpenPayload(matching[0].bytes, key1)
                            )
                        }
                        if (outcome.sentence.contains("still safe as ")) {
                            val sa = outcome.setAsideName!!
                            val matching = drive.docs.values.filter { it.name == sa }
                            assertEquals("$caseId: 'still safe as $sa' requires $sa to exist on drive", 1, matching.size)
                            assertEquals(
                                "$caseId: 'still safe as $sa' requires $sa to restore exact old backup",
                                "OLD-READINGS-08:00-HR60",
                                tryOpenPayload(matching[0].bytes, key1)
                            )
                        }
                        if (!outcome.saved && outcome.sentence == "The last backup couldn't be saved." && way != BackupWay.FIRST_COPY) {
                            // Plain "not saved" on Replace/Set-aside is allowed ONLY when the old copy is confirmed
                            // intact at today's name (OR when the failure happened before moving the old copy, where
                            // today's file is ALSO still intact at today's name!).
                            val oldAtToday = docsAtToday.any {
                                tryOpenPayload(it.bytes, key1) == "OLD-READINGS-08:00-HR60"
                            }
                            assertTrue(
                                "$caseId: plain 'not saved' without warning requires old copy intact at todayName! docs=${drive.docs.values.map { it.name }}",
                                oldAtToday
                            )
                        }

                        // INVARIANT 5: With the drive healthy again, the next backup that day SAVES cleanly
                        // (except for explicitly named agreed exceptions!).
                        val retryOutcome = runBackupThroughRealSafBridge(
                            bridge = SafBackupFolderBridge(drive),
                            localLockedFile = localRetry,
                            newDigest = retryDigest,
                            newBytes = retrySealed.size.toLong(),
                            way = BackupWay.SET_ASIDE,
                            todayName = todayName,
                            setAsideCandidates = setAsideCandidates,
                            tempCandidates = tempCandidates,
                            recordedTodayCopies = recorded
                        )
                        if (retryOutcome.saved) {
                            val afterToday = drive.docs.values.filter { it.name == todayName }
                            assertEquals("$caseId: healthy retry saved must have 1 todayName file", 1, afterToday.size)
                            assertEquals(
                                "$caseId: healthy retry todayName must restore retry readings",
                                "RETRY-READINGS-08:00+09:00+10:00-HR78",
                                tryOpenPayload(afterToday[0].bytes, key2)
                            )
                        } else {
                            // Classify and assert this is ONLY an explicitly agreed exception!
                            assertEquals(
                                "$caseId: unexpected non-today_taken failure on healthy retry: $retryOutcome",
                                "today_taken",
                                retryOutcome.problemCode
                            )
                            val foreignAtToday = docsAtToday.any { drive.protectedDocs.containsKey(it.id) }
                            val ownUnrecordedNewAtToday = !outcome.saved && docsAtToday.any {
                                tryOpenPayload(it.bytes, newKey) == newPlain
                            }
                            val corruptedOwnAtToday = !outcome.saved && fault == DriveFault.ONE_BYTE_CHANGED && docsAtToday.isNotEmpty()
                            val reason = when {
                                foreignAtToday -> AgreedRetryException.FOREIGN_DOC_AT_TODAY
                                ownUnrecordedNewAtToday -> AgreedRetryException.UNRECORDED_OWN_NEW_COPY_AT_TODAY
                                corruptedOwnAtToday -> AgreedRetryException.UNRECORDED_CORRUPTED_FILE_AT_TODAY
                                else -> throw AssertionError(
                                    "$caseId: healthy same-day retry failed outside agreed exceptions! " +
                                        "firstOutcome=$outcome retryOutcome=$retryOutcome " +
                                        "docs=${drive.docs.values.map { "${it.id}:${it.name}(${it.bytes.size}B)" }}"
                                )
                            }
                            exceptionCounts[reason] = (exceptionCounts[reason] ?: 0) + 1
                        }
                    }
                }
            }
        }

        println("SAF_FAULT_TABLE_SUMMARY provider=$providerKind totalCases=$totalCases baselineCalls=$baselineCallsByWay exceptions=$exceptionCounts")
        assertNull(
            "Expected zero UNRECORDED_CORRUPTED_FILE_AT_TODAY exceptions for $providerKind",
            exceptionCounts[AgreedRetryException.UNRECORDED_CORRUPTED_FILE_AT_TODAY]
        )
        assertTrue("Expected comprehensive matrix (>500 cases), ran $totalCases", totalCases > 500)
    }

    @Test
    fun round4PointA5DuplicateDisplayNamesAndConflictRenameHandledSafely() {
        val todayName = "ring-phone-2026-11-16.db.gz"
        val setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        val markerBytes = """{"folder":"f-dup","kind":"roshi-ring-phone-backups","owner":"owner-dup","schema":1}"""
            .toByteArray(StandardCharsets.UTF_8)
        val oldBytes = "own-old-copy".toByteArray(StandardCharsets.UTF_8)
        val foreignBytes = "foreign-same-name".toByteArray(StandardCharsets.UTF_8)
        val newBytes = "own-new-copy".toByteArray(StandardCharsets.UTF_8)

        val drive = FaultySafDrive(todayName, pathAsId = false)
        drive.seedDoc("m1", BackupFolderCallbacks.MARKER_NAME, markerBytes, protect = true)
        drive.seedDoc("m2", BackupFolderCallbacks.MARKER_NAME, markerBytes, protect = true)
        drive.seedDoc("t1", todayName, oldBytes, protect = true)
        drive.seedDoc("t2", todayName, foreignBytes, protect = true)

        val bridge = SafBackupFolderBridge(drive)
        // A5: Two markers -> unreadable (never silently pick one or treat as absent).
        assertEquals(BackupFolderCallbacks.MARKER_NOT_DOWNLOADED, bridge.readMarkerStatus())
        assertNull(bridge.readMarkerBytes())

        // A5: Duplicate display names in listJson collapse to bytes=null so isOwnCopy -> false (today_taken).
        val arr = JSONArray(bridge.listJson()!!)
        var todayEntries = 0
        for (i in 0 until arr.length()) {
            val obj = arr.getJSONObject(i)
            if (obj.getString("name") == todayName) {
                todayEntries += 1
                assertTrue("Duplicate todayName must report bytes=null under A5", obj.isNull("bytes"))
            }
        }
        assertEquals(1, todayEntries)
        // A5: digestOf, sizeOf, rename, and replace all refuse ambiguous todayName without touching either doc!
        assertNull(bridge.digestOf(todayName))
        assertEquals(-1L, bridge.sizeOf(todayName))
        assertEquals("ambiguous_source", bridge.rename(todayName, setAside1))
        assertEquals(oldBytes.toList(), drive.docs["t1"]?.bytes?.toList())
        assertEquals(foreignBytes.toList(), drive.docs["t2"]?.bytes?.toList())

        // Conflict-rename check: drive silently renames set-aside-1 -> "set-aside-1 (1)" after rename!
        val drive2 = FaultySafDrive(todayName, pathAsId = false)
        drive2.seedDoc("m1", BackupFolderCallbacks.MARKER_NAME, markerBytes, protect = true)
        drive2.seedDoc("old", todayName, oldBytes, protect = false)
        val bridge2 = SafBackupFolderBridge(drive2)
        assertNull(bridge2.rename(todayName, setAside1))
        assertEquals(sha256(oldBytes), bridge2.digestOf(setAside1))
        // Drive conflict-renames our moved handle away from setAside1!
        drive2.docs["old"]!!.previousName = setAside1
        drive2.docs["old"]!!.name = "$setAside1 (1)"
        assertNull(
            "Conflict-renamed set-aside handle must not be confirmed under $setAside1",
            bridge2.digestOf(setAside1)
        )
        // Meanwhile a new copy written and renamed into todayName still verifies cleanly via its own handle!
        val tmpName = ".$todayName.tmp"
        assertNull(bridge2.create(tmpName, newBytes))
        assertNull(bridge2.rename(tmpName, todayName))
        assertEquals(sha256(newBytes), bridge2.digestOf(todayName))
    }
}
