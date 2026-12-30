package local.example.raavu.backup

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.attribute.BasicFileAttributes
import java.security.MessageDigest
import java.util.UUID

/**
 * JNI callback contract bound by `EngineJNI.swift` (`JNIBackupFolderAccess`).
 * Every method name and signature must match `EngineJNI.swift` exactly.
 */
interface BackupFolderCallbacks {
    fun listJson(): String?
    fun readMarkerStatus(): Int
    fun readMarkerBytes(): ByteArray?
    fun create(name: String, contents: ByteArray): String?
    fun copyLocalFile(localPath: String, destName: String): String?
    fun copyToLocalFile(name: String, destLocalPath: String, maxBytes: Long): String?
    fun rename(fromName: String, toName: String): String?
    fun moveOwnRenamedAside(name: String): String?
    fun replace(
        targetName: String,
        fromName: String,
        expectedOldDigest: String,
        expectedNewDigest: String,
        expectedNewBytes: Long,
        setAsideCandidates: Array<String>
    ): String?
    fun sizeOf(name: String): Long
    fun digestOf(name: String): String?

    companion object {
        const val MARKER_ABSENT = 0
        const val MARKER_NOT_DOWNLOADED = 1
        const val MARKER_BYTES = 2
        const val MARKER_NAME = "roshi-ring-backups.json"
        const val MAX_MARKER_BYTES = 64 * 1024
        const val ERROR_FILE_CHANGED = "file_changed"
        const val ERROR_NO_SPACE = "no_space"
        const val ERROR_KEPT_AS_PREFIX = "kept_as:"
    }
}

/**
 * JNI callback contract bound by `EngineJNI.swift` (`JNIBackupSealer`).
 */
interface BackupSealerCallbacks {
    fun seal(plain: ByteArray, key: ByteArray, aad: ByteArray): ByteArray?
    fun open(sealed: ByteArray, key: ByteArray, aad: ByteArray): ByteArray?
    fun lastErrorCode(): String?

    companion object {
        const val ERROR_OUT_OF_MEMORY = "out_of_memory"
        const val ERROR_AUTH_FAILED = "auth_failed"
        const val ERROR_FAILED = "failed"
    }
}

/**
 * JNI callback contract bound by `EngineJNI.swift` (`JNIDeleteAllHost`).
 */
interface DeleteAllCallbacks {
    /** Returns [LockConfirmOutcome.wireCode]: 0 = cancelled, 1 = confirmed, 2 = unavailable. */
    fun confirmDeviceLock(): Int
    fun erasePlatformData(): Boolean
    fun onStateChanged(statusJson: String)
}

/**
 * Platform JCA AES-256-GCM sealer backing Swift `BackupLock.lock` / `BackupLock.unlock`.
 * Distinguishes `OutOfMemoryError` from authentication/key errors via [lastErrorCode] (Point 8).
 */
class JcaBackupSealerCallbacks internal constructor(
    private val sealFn: (ByteArray, ByteArray, ByteArray) -> ByteArray = { p, k, a ->
        BackupCrypto.sealAesGcm(p, k, a)
    },
    private val openFn: (ByteArray, ByteArray, ByteArray) -> ByteArray = { s, k, a ->
        BackupCrypto.openAesGcm(s, k, a)
    }
) : BackupSealerCallbacks {
    constructor() : this(
        sealFn = { p, k, a -> BackupCrypto.sealAesGcm(p, k, a) },
        openFn = { s, k, a -> BackupCrypto.openAesGcm(s, k, a) }
    )

    @Volatile
    private var lastError: String? = null

    override fun lastErrorCode(): String? = lastError

    override fun seal(plain: ByteArray, key: ByteArray, aad: ByteArray): ByteArray? {
        lastError = null
        return try {
            sealFn(plain, key, aad)
        } catch (_: OutOfMemoryError) {
            lastError = BackupSealerCallbacks.ERROR_OUT_OF_MEMORY
            null
        } catch (_: Throwable) {
            lastError = BackupSealerCallbacks.ERROR_FAILED
            null
        }
    }

    override fun open(sealed: ByteArray, key: ByteArray, aad: ByteArray): ByteArray? {
        lastError = null
        return try {
            openFn(sealed, key, aad)
        } catch (_: OutOfMemoryError) {
            lastError = BackupSealerCallbacks.ERROR_OUT_OF_MEMORY
            null
        } catch (_: BackupDecryptionException) {
            lastError = BackupSealerCallbacks.ERROR_AUTH_FAILED
            null
        } catch (_: Throwable) {
            lastError = BackupSealerCallbacks.ERROR_FAILED
            null
        }
    }
}

internal data class SafChildEntry(
    val documentId: String,
    val handle: Any,
    val name: String,
    val mimeType: String,
    val size: Long?
) {
    val isDirectory: Boolean get() = mimeType == DocumentsContract.Document.MIME_TYPE_DIR
}

internal interface SafDocumentOps {
    fun queryChildren(): List<SafChildEntry>?
    fun queryDisplayName(handle: Any): String?
    fun createDocument(mimeType: String, displayName: String): Any?
    fun renameDocument(handle: Any, displayName: String): Any?
    fun deleteDocument(handle: Any): Boolean
    fun openInputStream(handle: Any): java.io.InputStream?
    fun openOutputStream(handle: Any, mode: String): java.io.OutputStream?
    fun queryAssetLength(handle: Any): Long?
}

internal class ContentResolverSafDocumentOps(
    private val resolver: ContentResolver,
    private val treeUri: Uri
) : SafDocumentOps {
    private fun rootDocId(): String = DocumentsContract.getTreeDocumentId(treeUri)
    private fun rootDocUri(): Uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootDocId())

    override fun queryChildren(): List<SafChildEntry>? {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, rootDocId())
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE
        )
        return try {
            val out = ArrayList<SafChildEntry>()
            resolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                val idIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                while (cursor.moveToNext()) {
                    val docId = if (idIdx >= 0) cursor.getString(idIdx) else null
                    val name = if (nameIdx >= 0) cursor.getString(nameIdx) else null
                    if (docId.isNullOrEmpty() || name.isNullOrEmpty()) continue
                    val mime = if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: "" else ""
                    val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        val raw = cursor.getLong(sizeIdx)
                        if (raw >= 0L) raw else null
                    } else {
                        null
                    }
                    val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                    out.add(SafChildEntry(docId, docUri, name, mime, size))
                }
            } ?: return null
            out
        } catch (_: Throwable) {
            null
        }
    }

    override fun queryDisplayName(handle: Any): String? = try {
        resolver.query(handle as Uri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    } catch (_: Throwable) {
        null
    }

    override fun createDocument(mimeType: String, displayName: String): Any? = try {
        DocumentsContract.createDocument(resolver, rootDocUri(), mimeType, displayName)
    } catch (_: Throwable) {
        null
    }

    override fun renameDocument(handle: Any, displayName: String): Any? = try {
        DocumentsContract.renameDocument(resolver, handle as Uri, displayName)
    } catch (_: Throwable) {
        null
    }

    override fun deleteDocument(handle: Any): Boolean = try {
        DocumentsContract.deleteDocument(resolver, handle as Uri)
    } catch (_: Throwable) {
        false
    }

    override fun openInputStream(handle: Any): java.io.InputStream? = resolver.openInputStream(handle as Uri)

    override fun openOutputStream(handle: Any, mode: String): java.io.OutputStream? =
        resolver.openOutputStream(handle as Uri, mode)

    override fun queryAssetLength(handle: Any): Long? = try {
        resolver.openAssetFileDescriptor(handle as Uri, "r")?.use { afd ->
            if (afd.length >= 0L) afd.length else null
        }
    } catch (_: Throwable) {
        null
    }
}

internal fun isNoSpaceThrowable(t: Throwable): Boolean {
    var cur: Throwable? = t
    while (cur != null) {
        try {
            if (cur is android.system.ErrnoException && cur.errno == android.system.OsConstants.ENOSPC) {
                return true
            }
        } catch (_: LinkageError) {
        }
        val msg = cur.message?.lowercase().orEmpty()
        if (msg.contains("enospc") || msg.contains("no space left") || msg.contains("not enough space")) {
            return true
        }
        cur = cur.cause
    }
    return false
}

/**
 * Android Storage Access Framework (`DocumentsContract`) implementation of `PhoneBackupFolderAccess`.
 *
 * Safety rules:
 * - Zero storage permissions required; operates strictly within the persisted SAF tree URI.
 * - Uses MIME `"application/octet-stream"` on `createDocument` and verifies the resulting
 *   `COLUMN_DISPLAY_NAME` matches `requestedName` verbatim (removing a misnamed entry we just
 *   created and returning an error if a provider silently appended an extension).
 * - Never overwrites an existing file in `create`, `copyLocalFile`, or `rename`.
 * - Removes any newly created document if `openOutputStream` returns `null` or writing throws.
 * - Treats a failed folder listing as `MARKER_NOT_DOWNLOADED` (never `MARKER_ABSENT`), so an
 *   unreadable folder is never mistaken for an empty new folder.
 * - `replace(targetName, fromName, expectedOldDigest, expectedNewDigest, expectedNewBytes, setAsideCandidates)`
 *   re-verifies `targetName`'s SHA-256 and `fromName`'s size & SHA-256 under a process lock, moves
 *   `targetName` to a free visible set-aside name from shared `PhoneBackupName.setAsideNames`,
 *   renames `fromName` into `targetName`, verifies size & SHA-256 under `targetName` on a fresh
 *   listing (rolling back on failure or leaving the old copy visibly at the set-aside name), and
 *   only then deletes the old copy after re-verifying its handle, size, and SHA-256.
 */
class SafBackupFolderBridge internal constructor(
    private val ops: SafDocumentOps
) : BackupFolderCallbacks {
    constructor(context: Context, treeUri: Uri) : this(
        ContentResolverSafDocumentOps(context.contentResolver, treeUri)
    )

    private val opLock = Any()
    private val ownedHandles = HashMap<String, Any>()
    private var lastRenamedTargetName: String? = null
    private var lastRenamedHandle: Any? = null
    private var lastRenamedDocId: String? = null

    private fun queryChildren(): List<SafChildEntry>? = try {
        ops.queryChildren()
    } catch (_: Throwable) {
        null
    }

    private fun findChild(name: String): SafChildEntry? = queryChildren()?.firstOrNull { it.name == name }

    private fun queryDisplayName(handle: Any): String? = try {
        ops.queryDisplayName(handle)
    } catch (_: Throwable) {
        null
    }

    private fun deleteQuietly(handle: Any) {
        try {
            ops.deleteDocument(handle)
        } catch (_: Throwable) {
        }
    }

    override fun listJson(): String? = synchronized(opLock) {
        val children = queryChildren() ?: return null
        val arr = JSONArray()
        for (entry in children) {
            val obj = JSONObject().put("name", entry.name)
            if (!entry.isDirectory && entry.size != null) {
                obj.put("bytes", entry.size)
            } else {
                obj.put("bytes", JSONObject.NULL)
            }
            arr.put(obj)
        }
        arr.toString()
    }

    override fun readMarkerStatus(): Int = synchronized(opLock) {
        val children = queryChildren() ?: return BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        val entry = children.firstOrNull { it.name == BackupFolderCallbacks.MARKER_NAME }
            ?: return BackupFolderCallbacks.MARKER_ABSENT
        if (entry.isDirectory) return BackupFolderCallbacks.MARKER_BYTES
        val bytes = readCappedBytes(entry.handle) ?: return BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        if (bytes.isEmpty() && entry.size == null) BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        else BackupFolderCallbacks.MARKER_BYTES
    }

    override fun readMarkerBytes(): ByteArray? = synchronized(opLock) {
        val entry = findChild(BackupFolderCallbacks.MARKER_NAME) ?: return null
        if (entry.isDirectory) return ByteArray(0)
        readCappedBytes(entry.handle)
    }

    private fun readCappedBytes(handle: Any): ByteArray? {
        return try {
            ops.openInputStream(handle)?.use { input ->
                val out = java.io.ByteArrayOutputStream()
                val buf = ByteArray(8192)
                var total = 0
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > BackupFolderCallbacks.MAX_MARKER_BYTES) {
                        // Far larger than any Raavu marker: treat as another install's marker.
                        return ByteArray(0)
                    }
                    out.write(buf, 0, n)
                }
                out.toByteArray()
            }
        } catch (_: Throwable) {
            null
        }
    }

    override fun create(name: String, contents: ByteArray): String? = synchronized(opLock) {
        val children = queryChildren() ?: return "list_failed"
        if (children.any { it.name == name }) return "already_exists"
        val createdUri = try {
            ops.createDocument("application/octet-stream", name)
        } catch (_: Throwable) {
            null
        } ?: return "create_failed"

        val actualName = queryDisplayName(createdUri)
        if (actualName != name) {
            deleteQuietly(createdUri)
            return "provider_renamed"
        }

        return try {
            val out = ops.openOutputStream(createdUri, "wt")
            if (out == null) {
                deleteQuietly(createdUri)
                return "open_output_failed"
            }
            out.use { stream ->
                stream.write(contents)
                stream.flush()
            }
            ownedHandles[name] = createdUri
            null
        } catch (t: Throwable) {
            deleteQuietly(createdUri)
            if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "write_failed"
        }
    }

    override fun copyLocalFile(localPath: String, destName: String): String? = synchronized(opLock) {
        val sourceFile = File(localPath)
        if (!sourceFile.isFile) return "missing_local_source"
        val children = queryChildren() ?: return "list_failed"
        if (children.any { it.name == destName }) return "already_exists"

        val createdUri = try {
            ops.createDocument("application/octet-stream", destName)
        } catch (_: Throwable) {
            null
        } ?: return "create_failed"

        val actualName = queryDisplayName(createdUri)
        if (actualName != destName) {
            deleteQuietly(createdUri)
            return "provider_renamed"
        }

        return try {
            val out = ops.openOutputStream(createdUri, "wt")
            if (out == null) {
                deleteQuietly(createdUri)
                return "open_output_failed"
            }
            FileInputStream(sourceFile).use { input ->
                out.use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        output.write(buf, 0, n)
                    }
                    output.flush()
                }
            }
            ownedHandles[destName] = createdUri
            null
        } catch (t: Throwable) {
            deleteQuietly(createdUri)
            if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "copy_failed"
        }
    }

    override fun copyToLocalFile(name: String, destLocalPath: String, maxBytes: Long): String? =
        synchronized(opLock) {
            if (maxBytes <= 0L) return "invalid_limit"
            val entry = findChild(name) ?: return "source_missing"
            if (entry.isDirectory) return "source_is_dir"
            if (entry.size != null && entry.size > maxBytes) return "too_large"
            val dst = File(destLocalPath)
            dst.parentFile?.mkdirs()
            return try {
                val input = ops.openInputStream(entry.handle) ?: return "open_input_failed"
                var total = 0L
                input.use { stream ->
                    FileOutputStream(dst).use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = stream.read(buf)
                            if (n < 0) break
                            total += n
                            if (total > maxBytes) {
                                out.close()
                                dst.delete()
                                return "too_large"
                            }
                            out.write(buf, 0, n)
                        }
                        out.flush()
                    }
                }
                null
            } catch (t: Throwable) {
                dst.delete()
                if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "copy_to_local_failed"
            }
        }

    override fun rename(fromName: String, toName: String): String? = synchronized(opLock) {
        lastRenamedTargetName = null
        lastRenamedHandle = null
        lastRenamedDocId = null
        val children = queryChildren() ?: return "list_failed"
        if (children.any { it.name == toName }) return "destination_exists"
        val ownedHandle = ownedHandles[fromName]
        val src = if (ownedHandle != null) {
            children.firstOrNull { it.name == fromName && it.handle == ownedHandle }
                ?: return "source_handle_mismatch"
        } else {
            children.firstOrNull { it.name == fromName } ?: return "source_missing"
        }
        return try {
            val renamed = ops.renameDocument(src.handle, toName)
                ?: return "rename_failed"
            val actualName = queryDisplayName(renamed)
            if (actualName != toName) {
                "rename_name_mismatch"
            } else {
                ownedHandles.remove(fromName)
                if (ownedHandle != null) {
                    val afterDocId = queryChildren()?.firstOrNull {
                        it.name == toName && (it.handle == renamed || it.documentId == src.documentId)
                    }?.documentId ?: src.documentId
                    lastRenamedTargetName = toName
                    lastRenamedHandle = renamed
                    lastRenamedDocId = afterDocId
                }
                null
            }
        } catch (_: Throwable) {
            "rename_failed"
        }
    }

    override fun moveOwnRenamedAside(name: String): String? = synchronized(opLock) {
        val handle = lastRenamedHandle
        val docId = lastRenamedDocId
        if (lastRenamedTargetName != name || handle == null) {
            return "not_own_renamed"
        }
        lastRenamedTargetName = null
        lastRenamedHandle = null
        lastRenamedDocId = null
        val cur = queryChildren() ?: return "list_failed"
        val occupant = cur.firstOrNull {
            it.name == name && (it.handle == handle || (docId != null && it.documentId == docId))
        } ?: return "foreign_or_missing"
        val curNames = cur.mapTo(HashSet()) { it.name }
        val abortedName = (1..99)
            .map { ".$name.aborted-$it.tmp" }
            .firstOrNull { it !in curNames }
            ?: return "no_aborted_name"
        return try {
            val moved = ops.renameDocument(occupant.handle, abortedName)
                ?: return "aborted_move_failed"
            if (queryDisplayName(moved) != abortedName) {
                return "aborted_move_failed"
            }
            val after = queryChildren() ?: return "aborted_move_failed"
            if (after.none { it.name == name } && after.any { it.name == abortedName }) {
                ownedHandles.remove(name)
                null
            } else {
                "aborted_move_failed"
            }
        } catch (_: Throwable) {
            "aborted_move_failed"
        }
    }

    override fun replace(
        targetName: String,
        fromName: String,
        expectedOldDigest: String,
        expectedNewDigest: String,
        expectedNewBytes: Long,
        setAsideCandidates: Array<String>
    ): String? =
        synchronized(opLock) {
            if (expectedOldDigest.isEmpty() ||
                expectedNewDigest.isEmpty() ||
                expectedNewBytes <= 0L ||
                setAsideCandidates.isEmpty()
            ) {
                return "invalid_expected_copy"
            }
            val children = queryChildren() ?: return "list_failed"
            val target = children.firstOrNull { it.name == targetName } ?: return "target_missing"
            val ownedSource = ownedHandles[fromName]
            val source = if (ownedSource != null) {
                children.firstOrNull { it.name == fromName && it.handle == ownedSource }
                    ?: return "source_missing"
            } else {
                children.firstOrNull { it.name == fromName } ?: return "source_missing"
            }

            // R1: Re-verify the existing file under targetName still matches the recorded old digest.
            val oldCheck = streamSizeAndDigest(target.handle) ?: return "digest_failed"
            if (oldCheck.second != expectedOldDigest) {
                return BackupFolderCallbacks.ERROR_FILE_CHANGED
            }
            val expectedOldBytes = oldCheck.first
            val oldDocId = target.documentId

            // R2: Re-verify the new temp file matches expectedNewBytes & expectedNewDigest BEFORE moving target.
            val sourceCheck = streamSizeAndDigest(source.handle) ?: return "source_verify_failed"
            if (sourceCheck.first != expectedNewBytes || sourceCheck.second != expectedNewDigest) {
                return "new_file_mismatch"
            }
            val newDocId = source.documentId

            // R3 (A2): Pick a free VISIBLE set-aside name from shared PhoneBackupName.setAsideNames
            // so the old copy is visible and restorable at every moment (never hidden .replacing-*).
            val names = children.mapTo(HashSet()) { it.name }
            val setAsideName = setAsideCandidates.firstOrNull { it !in names }
                ?: return "no_set_aside_name"

            // R4: Rename the old copy to the visible set-aside name and verify via a fresh listing.
            val stagedHandle = try {
                ops.renameDocument(target.handle, setAsideName)
            } catch (_: Throwable) {
                null
            }
            val afterStage = queryChildren()
            val stagedEntry = afterStage?.firstOrNull { entry ->
                entry.name == setAsideName && (
                    (stagedHandle != null && entry.handle == stagedHandle) ||
                        entry.documentId == oldDocId ||
                        streamSizeAndDigest(entry.handle) == (expectedOldBytes to expectedOldDigest)
                    )
            }
            val targetStillPresentAfterStage = afterStage?.any { it.name == targetName } ?: true
            if (stagedHandle == null || stagedEntry == null || targetStillPresentAfterStage) {
                // If the provider threw after actually moving our old copy to setAsideName, try to
                // move ONLY our verified old copy back to targetName; if that fails, leave it
                // visibly at setAsideName and report kept_as:<setAsideName>.
                if (stagedEntry != null && !targetStillPresentAfterStage) {
                    val verifyOld = streamSizeAndDigest(stagedEntry.handle)
                    var movedBack = false
                    if (verifyOld == (expectedOldBytes to expectedOldDigest)) {
                        try {
                            val back = ops.renameDocument(stagedEntry.handle, targetName)
                            val recheck = queryChildren()
                            movedBack = back != null &&
                                recheck?.any { it.name == targetName } == true &&
                                recheck.none { it.name == setAsideName }
                        } catch (_: Throwable) {
                        }
                    }
                    if (!movedBack) {
                        return "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
                    }
                }
                return "stage_rename_failed"
            }
            val confirmedOldHandle = stagedEntry.handle
            val confirmedOldDocId = stagedEntry.documentId

            // Helper (Points A4 & B): Never rename or delete any file chosen by name alone!
            // Only remove an occupant at targetName if it is POSITIVELY this run's own new copy
            // (matching swappedNewHandle, newDocId, or expectedNewBytes + expectedNewDigest).
            // Any foreign/unrelated file under targetName stays completely untouched; our old copy
            // remains visibly at setAsideName and we return false so the caller names setAsideName.
            fun rollbackOldFromSetAside(swappedNewHandle: Any?): Boolean {
                val cur = queryChildren() ?: return false
                val occupant = cur.firstOrNull { it.name == targetName }
                if (occupant != null) {
                    val occupantMatchesNewBytes =
                        streamSizeAndDigest(occupant.handle) == (expectedNewBytes to expectedNewDigest)
                    val occupantMatchesNewHandle =
                        (swappedNewHandle != null && occupant.handle == swappedNewHandle) ||
                            occupant.documentId == newDocId
                    if (!occupantMatchesNewHandle && !occupantMatchesNewBytes) {
                        return false
                    }
                    val curNames = cur.mapTo(HashSet()) { it.name }
                    val abortedName = (1..99)
                        .map { ".$targetName.aborted-$it.tmp" }
                        .firstOrNull { it !in curNames }
                    val movedAside = if (abortedName != null) {
                        try {
                            val moved = ops.renameDocument(occupant.handle, abortedName)
                            moved != null && queryDisplayName(moved) == abortedName
                        } catch (_: Throwable) {
                            false
                        }
                    } else {
                        false
                    }
                    if (!movedAside) {
                        // Round 3 Point 5: Never delete by address/handle alone! Delete ONLY when
                        // streamed size and digest match this run's new copy right before deletion.
                        if (streamSizeAndDigest(occupant.handle) != (expectedNewBytes to expectedNewDigest)) {
                            return false
                        }
                        deleteQuietly(occupant.handle)
                    }
                    val afterClear = queryChildren() ?: return false
                    if (afterClear.any { it.name == targetName }) {
                        return false
                    }
                }
                val curForRestore = queryChildren() ?: return false
                val liveOld = curForRestore.firstOrNull {
                    it.name == setAsideName &&
                        (it.handle == confirmedOldHandle || it.documentId == confirmedOldDocId)
                } ?: return false
                if (streamSizeAndDigest(liveOld.handle) != (expectedOldBytes to expectedOldDigest)) {
                    return false
                }
                return try {
                    val restored = ops.renameDocument(liveOld.handle, targetName) ?: return false
                    val afterRestore = queryChildren() ?: return false
                    val restoredEntry = afterRestore.firstOrNull {
                        it.name == targetName && (it.handle == restored || it.documentId == confirmedOldDocId)
                    } ?: return false
                    afterRestore.none { it.name == setAsideName } &&
                        streamSizeAndDigest(restoredEntry.handle) == (expectedOldBytes to expectedOldDigest)
                } catch (_: Throwable) {
                    false
                }
            }

            // R5: Rename our verified temp copy into targetName.
            val swappedUri = try {
                ops.renameDocument(source.handle, targetName)
            } catch (_: Throwable) {
                null
            }

            // R6 (A2 + A3 + Round 3 Point 2): Freshly list and stream-verify final targetName
            // bytes BEFORE deleting the old copy (never relying on cached COLUMN_SIZE or a late
            // queryDisplayName answer if the provider already placed our exact new bytes there).
            val afterSwap = queryChildren()
            val finalTarget = afterSwap?.firstOrNull {
                it.name == targetName && it.documentId != confirmedOldDocId
            }
            val finalCheck = finalTarget?.let { streamSizeAndDigest(it.handle) }
            if (finalTarget == null ||
                finalCheck == null ||
                finalCheck.first != expectedNewBytes ||
                finalCheck.second != expectedNewDigest
            ) {
                val rolledBack = rollbackOldFromSetAside(swappedNewHandle = swappedUri)
                val code = if (swappedUri == null || finalTarget == null) "swap_rename_failed" else "final_verify_failed"
                return if (rolledBack) code else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
            }

            // R7 (A2 + B + Round 3 Point 2): Re-verify the old copy at setAsideName by handle +
            // size + digest BEFORE deleting! After the delete attempt, ONLY `null` may be returned.
            val stagedForDelete = afterSwap.firstOrNull {
                it.name == setAsideName &&
                    (it.handle == confirmedOldHandle || it.documentId == confirmedOldDocId)
            }
            if (stagedForDelete != null &&
                streamSizeAndDigest(stagedForDelete.handle) == (expectedOldBytes to expectedOldDigest)
            ) {
                deleteQuietly(stagedForDelete.handle)
            }
            ownedHandles.remove(fromName)
            null
        }

    override fun sizeOf(name: String): Long = synchronized(opLock) {
        val entry = findChild(name) ?: return -1L
        if (entry.isDirectory) return -1L
        if (entry.size != null) return entry.size
        try {
            ops.queryAssetLength(entry.handle)?.let { return it }
            ops.openInputStream(entry.handle)?.use { input ->
                val buf = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                }
                total
            } ?: -1L
        } catch (_: Throwable) {
            -1L
        }
    }

    override fun digestOf(name: String): String? = synchronized(opLock) {
        val entry = findChild(name) ?: return null
        if (entry.isDirectory) return null
        streamDigest(entry.handle)
    }

    private fun streamDigest(handle: Any): String? = streamSizeAndDigest(handle)?.second

    private fun streamSizeAndDigest(handle: Any): Pair<Long, String>? {
        return try {
            val md = MessageDigest.getInstance("SHA-256")
            var total = 0L
            ops.openInputStream(handle)?.use { input ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    md.update(buf, 0, n)
                }
            } ?: return null
            total to md.digest().joinToString("") { "%02x".format(it) }
        } catch (_: Throwable) {
            null
        }
    }
}

/**
 * Local-directory implementation of [BackupFolderCallbacks] mirroring [SafBackupFolderBridge]'s
 * exact no-overwrite, digest-verified staging+rollback `replace`, and streaming SHA-256 contract.
 * Used in JVM unit tests and in Debug-only emulator tests (`file://` test folders).
 */
class LocalDirBackupFolderBridge(private val directory: File) : BackupFolderCallbacks {
    private val opLock = Any()
    private val ownedFileKeys = HashMap<String, Any>()
    private var lastRenamedTargetName: String? = null
    private var lastRenamedFileKey: Any? = null

    private fun child(name: String): File {
        require(!name.contains('/') && !name.contains('\\') && name != "." && name != "..") {
            "Invalid backup child name."
        }
        return File(directory, name)
    }

    override fun listJson(): String? = synchronized(opLock) {
        if (!directory.isDirectory) return null
        val files = directory.listFiles() ?: return null
        val arr = JSONArray()
        for (f in files) {
            val obj = JSONObject().put("name", f.name)
            if (f.isFile) {
                obj.put("bytes", f.length())
            } else {
                obj.put("bytes", JSONObject.NULL)
            }
            arr.put(obj)
        }
        arr.toString()
    }

    override fun readMarkerStatus(): Int = synchronized(opLock) {
        if (!directory.isDirectory || !directory.canRead()) {
            return BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        }
        val files = directory.listFiles() ?: return BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        val f = files.firstOrNull { it.name == BackupFolderCallbacks.MARKER_NAME }
            ?: return BackupFolderCallbacks.MARKER_ABSENT
        if (f.isDirectory) return BackupFolderCallbacks.MARKER_BYTES
        if (!f.canRead()) BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        else BackupFolderCallbacks.MARKER_BYTES
    }

    override fun readMarkerBytes(): ByteArray? = synchronized(opLock) {
        val f = child(BackupFolderCallbacks.MARKER_NAME)
        if (!f.exists()) return null
        if (f.isDirectory) return ByteArray(0)
        try {
            if (f.length() > BackupFolderCallbacks.MAX_MARKER_BYTES) return ByteArray(0)
            f.readBytes()
        } catch (_: Throwable) {
            null
        }
    }

    override fun create(name: String, contents: ByteArray): String? = synchronized(opLock) {
        val f = child(name)
        if (f.exists()) return "already_exists"
        return try {
            if (!f.createNewFile()) return "already_exists"
            FileOutputStream(f).use {
                it.write(contents)
                it.fd.sync()
            }
            fileKeyOf(f)?.let { ownedFileKeys[name] = it }
            null
        } catch (t: Throwable) {
            f.delete()
            if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "write_failed"
        }
    }

    override fun copyLocalFile(localPath: String, destName: String): String? = synchronized(opLock) {
        val src = File(localPath)
        if (!src.isFile) return "missing_local_source"
        val dst = child(destName)
        if (dst.exists()) return "already_exists"
        return try {
            if (!dst.createNewFile()) return "already_exists"
            FileInputStream(src).use { input ->
                FileOutputStream(dst).use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        output.write(buf, 0, n)
                    }
                    output.fd.sync()
                }
            }
            fileKeyOf(dst)?.let { ownedFileKeys[destName] = it }
            null
        } catch (t: Throwable) {
            dst.delete()
            if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "copy_failed"
        }
    }

    override fun copyToLocalFile(name: String, destLocalPath: String, maxBytes: Long): String? =
        synchronized(opLock) {
            if (maxBytes <= 0L) return "invalid_limit"
            val src = child(name)
            if (!src.isFile) return "source_missing"
            if (src.length() > maxBytes) return "too_large"
            val dst = File(destLocalPath)
            dst.parentFile?.mkdirs()
            return try {
                var total = 0L
                FileInputStream(src).use { input ->
                    FileOutputStream(dst).use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            total += n
                            if (total > maxBytes) {
                                out.close()
                                dst.delete()
                                return "too_large"
                            }
                            out.write(buf, 0, n)
                        }
                        out.flush()
                    }
                }
                null
            } catch (t: Throwable) {
                dst.delete()
                if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "copy_to_local_failed"
            }
        }

    override fun rename(fromName: String, toName: String): String? = synchronized(opLock) {
        lastRenamedTargetName = null
        lastRenamedFileKey = null
        val src = child(fromName)
        val dst = child(toName)
        if (!src.exists()) return "source_missing"
        if (dst.exists()) return "destination_exists"
        val ownedKey = ownedFileKeys[fromName]
        if (ownedKey != null && fileKeyOf(src) != ownedKey) {
            return "source_handle_mismatch"
        }
        return if (src.renameTo(dst)) {
            ownedFileKeys.remove(fromName)
            val newKey = fileKeyOf(dst)
            if (ownedKey != null) {
                lastRenamedTargetName = toName
                lastRenamedFileKey = newKey ?: ownedKey
            }
            null
        } else {
            "rename_failed"
        }
    }

    override fun moveOwnRenamedAside(name: String): String? = synchronized(opLock) {
        val wantKey = lastRenamedFileKey
        if (lastRenamedTargetName != name || wantKey == null) {
            return "not_own_renamed"
        }
        lastRenamedTargetName = null
        lastRenamedFileKey = null
        val target = child(name)
        if (!target.isFile) return "missing"
        if (fileKeyOf(target) != wantKey) {
            return "foreign_file"
        }
        val aborted = (1..99)
            .map { child(".$name.aborted-$it.tmp") }
            .firstOrNull { !it.exists() }
            ?: return "no_aborted_name"
        return if (target.renameTo(aborted) && aborted.isFile && !target.exists()) {
            ownedFileKeys.remove(name)
            null
        } else {
            "aborted_move_failed"
        }
    }

    private fun fileKeyOf(file: File): Any? = try {
        Files.readAttributes(file.toPath(), BasicFileAttributes::class.java).fileKey()
    } catch (_: Throwable) {
        null
    }

    internal var onAfterStageForTest: ((String) -> Unit)? = null
    internal var onAfterSwapForTest: (() -> Unit)? = null
    internal var onBeforeDeleteOldForTest: ((String) -> Unit)? = null

    override fun replace(
        targetName: String,
        fromName: String,
        expectedOldDigest: String,
        expectedNewDigest: String,
        expectedNewBytes: Long,
        setAsideCandidates: Array<String>
    ): String? =
        synchronized(opLock) {
            if (expectedOldDigest.isEmpty() ||
                expectedNewDigest.isEmpty() ||
                expectedNewBytes <= 0L ||
                setAsideCandidates.isEmpty()
            ) {
                return "invalid_expected_copy"
            }
            val target = child(targetName)
            val src = child(fromName)
            if (!target.isFile) return "target_missing"
            if (!src.isFile) return "source_missing"
            val ownedSrcKey = ownedFileKeys[fromName]
            if (ownedSrcKey != null && fileKeyOf(src) != ownedSrcKey) {
                return "source_missing"
            }
            val oldCheck = streamSizeAndDigest(target) ?: return "digest_failed"
            if (oldCheck.second != expectedOldDigest) {
                return BackupFolderCallbacks.ERROR_FILE_CHANGED
            }
            val expectedOldBytes = oldCheck.first
            val oldFileKey = fileKeyOf(target)
            val srcCheck = streamSizeAndDigest(src) ?: return "source_verify_failed"
            if (srcCheck.first != expectedNewBytes || srcCheck.second != expectedNewDigest) {
                return "new_file_mismatch"
            }
            val newFileKey = fileKeyOf(src)

            // A2: Stage old copy under a free visible name from shared PhoneBackupName.setAsideNames.
            val setAsideName = setAsideCandidates.firstOrNull { cand ->
                !child(cand).exists()
            } ?: return "no_set_aside_name"
            val staging = child(setAsideName)
            if (!target.renameTo(staging) || !staging.isFile || target.exists()) {
                if (staging.isFile && !target.exists()) {
                    val keyMatch = oldFileKey == null || fileKeyOf(staging) == oldFileKey
                    if (keyMatch && streamSizeAndDigest(staging) == (expectedOldBytes to expectedOldDigest)) {
                        if (!staging.renameTo(target)) {
                            return "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
                        }
                    }
                }
                return "stage_rename_failed"
            }

            onAfterStageForTest?.invoke(setAsideName)

            // Points A4, B & Round 3 Point 5: Never delete by fileKey/address alone! Moving our own
            // file aside by fileKey can stay, but `target.delete()` may run ONLY when streamed size
            // and digest match this run's new copy right before deletion.
            fun rollback(): Boolean {
                if (target.exists()) {
                    val occupantMatchesNewBytes =
                        streamSizeAndDigest(target) == (expectedNewBytes to expectedNewDigest)
                    val occupantMatchesNewKey =
                        newFileKey != null && fileKeyOf(target) == newFileKey
                    if (!occupantMatchesNewKey && !occupantMatchesNewBytes) {
                        return false
                    }
                    val aborted = (1..99)
                        .map { child(".$targetName.aborted-$it.tmp") }
                        .firstOrNull { !it.exists() }
                    val movedAside = aborted != null && target.renameTo(aborted)
                    val cleared = if (movedAside) {
                        true
                    } else {
                        if (streamSizeAndDigest(target) != (expectedNewBytes to expectedNewDigest)) {
                            return false
                        }
                        target.delete()
                    }
                    if (!cleared || target.exists()) {
                        return false
                    }
                }
                if (!staging.isFile) return false
                val stagingIsOurs = (oldFileKey == null || fileKeyOf(staging) == oldFileKey) &&
                    streamSizeAndDigest(staging) == (expectedOldBytes to expectedOldDigest)
                if (!stagingIsOurs) return false
                return staging.renameTo(target) &&
                    target.isFile &&
                    !staging.exists() &&
                    streamSizeAndDigest(target) == (expectedOldBytes to expectedOldDigest)
            }

            // Never overwrite an unrelated file that appeared under targetName between stage & swap!
            if (target.exists()) {
                val rolledBack = rollback()
                return if (rolledBack) "swap_rename_failed" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
            }
            if (!src.renameTo(target) || !target.isFile) {
                val rolledBack = rollback()
                return if (rolledBack) "swap_rename_failed" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
            }
            onAfterSwapForTest?.invoke()
            val finalCheck = streamSizeAndDigest(target)
            if (finalCheck == null ||
                finalCheck.first != expectedNewBytes ||
                finalCheck.second != expectedNewDigest
            ) {
                val rolledBack = rollback()
                return if (rolledBack) "final_verify_failed" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
            }

            onBeforeDeleteOldForTest?.invoke(setAsideName)
            // A2 + B + Round 3 Point 2: Re-verify old copy's identity and digest right before
            // deleting it. After the delete attempt, ONLY `null` may be returned.
            val oldStillOurs = staging.isFile &&
                (oldFileKey == null || fileKeyOf(staging) == oldFileKey) &&
                streamSizeAndDigest(staging) == (expectedOldBytes to expectedOldDigest)
            if (oldStillOurs) {
                try {
                    staging.delete()
                } catch (_: Throwable) {
                }
            }
            ownedFileKeys.remove(fromName)
            null
        }

    override fun sizeOf(name: String): Long = synchronized(opLock) {
        val f = child(name)
        if (f.isFile) f.length() else -1L
    }

    override fun digestOf(name: String): String? = synchronized(opLock) {
        val f = child(name)
        if (!f.isFile) return null
        streamDigest(f)
    }

    private fun streamDigest(file: File): String? = streamSizeAndDigest(file)?.second

    private fun streamSizeAndDigest(file: File): Pair<Long, String>? {
        return try {
            val md = MessageDigest.getInstance("SHA-256")
            var total = 0L
            FileInputStream(file).use { input ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    md.update(buf, 0, n)
                }
            }
            total to md.digest().joinToString("") { "%02x".format(it) }
        } catch (_: Throwable) {
            null
        }
    }
}

/**
 * Helpers for staging picked restore files safely into `cacheDir`, querying SAF folder display
 * names, and releasing persisted SAF URI permissions during Delete all my data (D8).
 */
object RestoreFileStaging {
    const val MAX_STAGED_RESTORE_BYTES: Long = 4L * 1024L * 1024L * 1024L + 64L * 1024L * 1024L

    data class StagedFile(
        val workDir: File,
        val file: File
    ) {
        fun cleanup() {
            workDir.deleteRecursively()
        }
    }

    sealed class StageOutcome {
        data class Ready(val staged: StagedFile) : StageOutcome()
        object TooLarge : StageOutcome()
        object Failed : StageOutcome()
    }

    fun folderBridgeForUri(context: Context, uriString: String, allowLocalFileUri: Boolean): BackupFolderCallbacks? {
        val uri = Uri.parse(uriString)
        return when (uri.scheme) {
            "content" -> SafBackupFolderBridge(context, uri)
            "file" -> if (allowLocalFileUri) {
                uri.path?.let { LocalDirBackupFolderBridge(File(it)) }
            } else {
                null
            }
            else -> null
        }
    }

    fun folderDisplayName(context: Context, treeUri: Uri): String {
        if (treeUri.scheme == "file") {
            return treeUri.path?.let { File(it).name }?.takeIf { it.isNotBlank() } ?: "Backups"
        }
        return try {
            val docUri = DocumentsContract.buildDocumentUriUsingTree(
                treeUri,
                DocumentsContract.getTreeDocumentId(treeUri)
            )
            context.contentResolver.query(
                docUri,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null
            )?.use { c ->
                if (c.moveToFirst()) c.getString(0)?.takeIf { it.isNotBlank() } else null
            }
        } catch (_: Throwable) {
            null
        } ?: treeUri.lastPathComponentFallback()
    }

    private fun Uri.lastPathComponentFallback(): String {
        val raw = lastPathSegment ?: return "Backups"
        return raw.substringAfterLast(':').substringAfterLast('/').ifBlank { "Backups" }
    }

    /**
     * Copies a picked backup document URI into a private temp directory under `cacheDir` without
     * ever modifying the source file.
     */
    fun copyPickedBackupToTemp(context: Context, uri: Uri): StageOutcome {
        val workDir = File(context.cacheDir, "phone-restore-${UUID.randomUUID()}")
        if (!workDir.mkdirs()) return StageOutcome.Failed
        val displayName = sanitizeFileName(queryPickedFileName(context, uri))
        val target = File(workDir, displayName)
        return try {
            val input = if (uri.scheme == "file") {
                val src = uri.path?.let(::File) ?: return cleanupAndFail(workDir)
                if (!src.isFile) return cleanupAndFail(workDir)
                FileInputStream(src)
            } else {
                context.contentResolver.openInputStream(uri) ?: return cleanupAndFail(workDir)
            }
            var total = 0L
            input.use { stream ->
                FileOutputStream(target).use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = stream.read(buf)
                        if (n < 0) break
                        total += n
                        if (total > MAX_STAGED_RESTORE_BYTES) {
                            workDir.deleteRecursively()
                            return StageOutcome.TooLarge
                        }
                        out.write(buf, 0, n)
                    }
                    out.flush()
                }
            }
            StageOutcome.Ready(StagedFile(workDir = workDir, file = target))
        } catch (_: Throwable) {
            cleanupAndFail(workDir)
        }
    }

    private fun cleanupAndFail(workDir: File): StageOutcome {
        workDir.deleteRecursively()
        return StageOutcome.Failed
    }

    private fun queryPickedFileName(context: Context, uri: Uri): String {
        if (uri.scheme == "file") {
            return uri.path?.let { File(it).name } ?: "backup.db.gz"
        }
        return try {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        } catch (_: Throwable) {
            null
        } ?: "backup.db.gz"
    }

    private fun sanitizeFileName(raw: String?): String {
        val base = raw?.substringAfterLast('/')?.substringAfterLast('\\')?.trim()
        if (base.isNullOrEmpty() || base == "." || base == "..") return "backup.db.gz"
        return base.replace(Regex("[^A-Za-z0-9._-]"), "_")
    }

    /**
     * Releases a single persisted SAF URI grant (if held) and verifies it is no longer held.
     */
    fun releasePersistedTreePermission(context: Context, uri: Uri): Boolean {
        val resolver = context.contentResolver
        val grants = try {
            resolver.persistedUriPermissions
        } catch (_: Throwable) {
            return false
        }
        val matching = grants.filter { it.uri == uri }
        if (matching.isEmpty()) return true
        for (perm in matching) {
            val flags = (if (perm.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0) or
                (if (perm.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)
            if (flags != 0) {
                try {
                    resolver.releasePersistableUriPermission(perm.uri, flags)
                } catch (_: Throwable) {
                    return false
                }
            }
        }
        return try {
            resolver.persistedUriPermissions.none { it.uri == uri }
        } catch (_: Throwable) {
            false
        }
    }

    /**
     * Releases every persisted SAF URI grant held by this app except [keepUri] (when non-null),
     * returning true only when no unwanted persisted grants remain (Point 11d).
     * Never deletes or modifies any files inside those folders!
     */
    fun releaseUnusedPersistedTreePermissions(context: Context, keepUri: String?): Boolean {
        val resolver = context.contentResolver
        val grants = try {
            resolver.persistedUriPermissions
        } catch (_: Throwable) {
            return false
        }
        var allReleased = true
        for (perm in grants) {
            if (keepUri != null && perm.uri.toString() == keepUri) continue
            val flags = (if (perm.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0) or
                (if (perm.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)
            if (flags != 0) {
                try {
                    resolver.releasePersistableUriPermission(perm.uri, flags)
                } catch (_: Throwable) {
                    allReleased = false
                }
            }
        }
        val remaining = try {
            resolver.persistedUriPermissions
        } catch (_: Throwable) {
            return false
        }
        return allReleased && remaining.none { keepUri == null || it.uri.toString() != keepUri }
    }

    /**
     * Releases every persisted SAF URI grant held by this app during Delete all my data (D8) or
     * Stop backups, returning true only when all persisted grants are confirmed gone.
     * Never deletes or modifies any files inside those folders!
     */
    fun releaseAllPersistedTreePermissions(context: Context): Boolean =
        releaseUnusedPersistedTreePermissions(context, keepUri = null)
}
