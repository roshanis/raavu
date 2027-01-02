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
    fun deleteOwnTemp(name: String, expectedDigest: String): String?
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

internal fun parseChildDocumentsCursor(
    cursor: android.database.Cursor,
    entryFactory: (docId: String, name: String, mime: String, size: Long?) -> SafChildEntry
): List<SafChildEntry>? {
    // Round 5 B1 (Codex 1): An incomplete/loading cursor, an error cursor, or a cursor missing
    // required columns or any row's id/name counts as a failed listing (null).
    val extras = cursor.extras
    if (extras != null) {
        if (extras.getBoolean(DocumentsContract.EXTRA_LOADING, false)) {
            return null
        }
        if (extras.containsKey(DocumentsContract.EXTRA_ERROR)) {
            return null
        }
    }
    val idIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
    val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
    if (idIdx < 0 || nameIdx < 0) return null
    val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
    val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
    val out = ArrayList<SafChildEntry>()
    while (cursor.moveToNext()) {
        val docId = cursor.getString(idIdx)
        val name = cursor.getString(nameIdx)
        if (docId.isNullOrEmpty() || name.isNullOrEmpty()) return null
        val mime = if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: "" else ""
        val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
            val raw = cursor.getLong(sizeIdx)
            if (raw >= 0L) raw else null
        } else {
            null
        }
        out.add(entryFactory(docId, name, mime, size))
    }
    return out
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
            resolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                parseChildDocumentsCursor(cursor) { docId, name, mime, size ->
                    val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                    SafChildEntry(docId, docUri, name, mime, size)
                }
            }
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

    private data class TrackedDoc(
        val handle: Any,
        val documentId: String?,
        val createdByThisRun: Boolean,
        val previousName: String? = null,
        val expectedBytesAndDigest: Pair<Long, String>? = null
    )

    private sealed class StageSetAsideResult {
        data class Confirmed(val handle: Any, val docId: String?) : StageSetAsideResult()
        data class Failed(val error: String) : StageSetAsideResult()
    }

    private val opLock = Any()
    private val runHandles = HashMap<String, TrackedDoc>()
    private val seenReservedNames = HashSet<String>()
    private val observedExistingDocs = HashMap<String, Pair<Any, String?>>()
    private val observedExistingSizeAndDigest = HashMap<String, Pair<Long, String>>()
    private var lastRenamedTargetName: String? = null
    private var lastRenamedDoc: TrackedDoc? = null

    private fun isReservedSlotName(name: String): Boolean =
        name.contains(".set-aside-") ||
            name.contains(".aborted-") ||
            (name.startsWith(".") && name.endsWith(".tmp"))

    private fun recordReservedIfSpecial(name: String) {
        if (isReservedSlotName(name)) {
            seenReservedNames.add(name)
        }
    }

    private fun isTrackedAnywhereInRunHandles(entry: SafChildEntry): Boolean =
        runHandles.values.any { doc ->
            entry.handle == doc.handle || (doc.documentId != null && entry.documentId == doc.documentId)
        }

    private fun queryChildren(): List<SafChildEntry>? {
        val raw = try {
            ops.queryChildren()
        } catch (_: Throwable) {
            return null
        } ?: return null
        // Round 5 B1 (Codex 1): Reject any listing row missing an id or name, and remember every
        // pre-existing/external set-aside, aborted, or temporary name seen in use for the rest of
        // this run (our own currently-active handles are already tracked in `runHandles`).
        for (entry in raw) {
            if (entry.documentId.isEmpty() || entry.name.isEmpty()) {
                return null
            }
            if (!isTrackedAnywhereInRunHandles(entry)) {
                recordReservedIfSpecial(entry.name)
            }
        }
        return raw
    }

    private fun queryDisplayName(handle: Any): String? = try {
        ops.queryDisplayName(handle)
    } catch (_: Throwable) {
        null
    }

    private fun resolveDocId(handle: Any, fallback: String?): String? {
        if (handle is Uri) {
            try {
                val id = DocumentsContract.getDocumentId(handle)
                if (!id.isNullOrEmpty()) return id
            } catch (_: Throwable) {
            }
        }
        return fallback
    }

    private fun resolveDocIdAfterRename(newHandle: Any, previousHandle: Any, previousDocId: String?): String? =
        resolveDocId(newHandle, if (newHandle == previousHandle) previousDocId else null)

    private fun isKnownOwnEntry(
        entry: SafChildEntry,
        ownHandles: Set<Any>,
        ownDocIds: Set<String>
    ): Boolean = entry.handle in ownHandles || entry.documentId in ownDocIds

    private fun hasOtherDocumentNamed(
        children: List<SafChildEntry>,
        name: String,
        ownHandles: Set<Any> = emptySet(),
        ownDocIds: Set<String> = emptySet()
    ): Boolean = children.any { entry ->
        entry.name == name && !isKnownOwnEntry(entry, ownHandles, ownDocIds)
    }

    private fun isTrackedUnderAnotherName(entry: SafChildEntry, name: String): Boolean =
        runHandles.any { (trackedName, doc) ->
            trackedName != name &&
                (entry.handle == doc.handle || (doc.documentId != null && entry.documentId == doc.documentId))
        }

    /**
     * Resolves a document handle for reading bytes (`digestOf`, `sizeOf`, `copyToLocalFile`).
     * Round 4 A1: Uses `runHandles[name]` first for every file this run made or moved (so a
     * lagging drive listing never hides our handle, while a conflict rename to another name is
     * detected and rejected). Falls back to `queryChildren()` only for names this run never
     * touched, ignoring stale listing entries for handles moved elsewhere and refusing ambiguous
     * duplicate entries (A5).
     */
    private fun resolveHandleForRead(name: String): Any? {
        val tracked = runHandles[name]
        if (tracked != null) {
            val dn = queryDisplayName(tracked.handle)
            if (dn == name) {
                return tracked.handle
            }
            val ownHandles = setOf(tracked.handle)
            val ownDocIds = setOfNotNull(tracked.documentId)
            val fresh = queryChildren()
            if (dn != null) {
                if (fresh != null && fresh.any { it.name == name && isKnownOwnEntry(it, ownHandles, ownDocIds) }) {
                    return tracked.handle
                }
                // Provider reports a different display name and fresh listing does not confirm it
                // at `name` (e.g. drive conflict-renamed it away). Drop stale mapping and fall back.
                runHandles.remove(name)
            } else {
                if (fresh == null) {
                    return tracked.handle
                }
                if (fresh.any { it.name == name && isKnownOwnEntry(it, ownHandles, ownDocIds) }) {
                    return tracked.handle
                }
                val movedElsewhere = fresh.any {
                    isKnownOwnEntry(it, ownHandles, ownDocIds) &&
                        it.name != name &&
                        it.name != tracked.previousName
                }
                if (movedElsewhere) {
                    runHandles.remove(name)
                } else {
                    return tracked.handle
                }
            }
        }
        val children = queryChildren() ?: return null
        val matches = children.filter {
            it.name == name && !it.isDirectory && !isTrackedUnderAnotherName(it, name)
        }
        if (matches.size != 1) return null
        observedExistingDocs.putIfAbsent(name, matches[0].handle to matches[0].documentId)
        return matches[0].handle
    }

    private fun confirmNameMatch(createdUri: Any, expectedName: String): Pair<Boolean, String?> {
        if (queryDisplayName(createdUri) == expectedName) {
            return true to resolveDocId(createdUri, null)
        }
        val fresh = queryChildren()
        val matched = fresh?.firstOrNull { it.handle == createdUri && it.name == expectedName }
        return if (matched != null) true to matched.documentId else false to null
    }

    private fun findChild(name: String): SafChildEntry? = queryChildren()?.firstOrNull { it.name == name }

    private fun deleteQuietly(handle: Any) {
        try {
            ops.deleteDocument(handle)
        } catch (_: Throwable) {
        }
    }

    override fun listJson(): String? = synchronized(opLock) {
        val children = queryChildren() ?: return null
        // Round 4 A5: Ignore stale listing entries for handles this run already moved to another
        // name, and collapse duplicate display names into a single entry with `bytes = null` so
        // ambiguous entries are never mistaken for this install's own copy (`isOwnCopy` -> false).
        val visible = children.filter { !isTrackedUnderAnotherName(it, it.name) }
        val grouped = LinkedHashMap<String, MutableList<SafChildEntry>>()
        for (entry in visible) {
            grouped.getOrPut(entry.name) { ArrayList(1) }.add(entry)
        }
        val arr = JSONArray()
        for ((name, entries) in grouped) {
            val obj = JSONObject().put("name", name)
            if (entries.size == 1 && !entries[0].isDirectory && entries[0].size != null) {
                if (!runHandles.containsKey(name)) {
                    observedExistingDocs.putIfAbsent(name, entries[0].handle to entries[0].documentId)
                }
                obj.put("bytes", entries[0].size)
            } else {
                obj.put("bytes", JSONObject.NULL)
            }
            arr.put(obj)
        }
        // Round 5 B1: Keep any set-aside, aborted, or temp name already seen in use during this
        // run visible as occupied (bytes = null) even if a later listing omits it.
        for (reserved in seenReservedNames) {
            if (!grouped.containsKey(reserved)) {
                arr.put(JSONObject().put("name", reserved).put("bytes", JSONObject.NULL))
            }
        }
        arr.toString()
    }

    override fun readMarkerStatus(): Int = synchronized(opLock) {
        val children = queryChildren() ?: return BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        val matches = children.filter {
            it.name == BackupFolderCallbacks.MARKER_NAME && !isTrackedUnderAnotherName(it, it.name)
        }
        if (matches.isEmpty()) return BackupFolderCallbacks.MARKER_ABSENT
        // Round 4 A5: Multiple documents named as the marker is ambiguous -> unreadable, touch nothing.
        if (matches.size > 1) return BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        val entry = matches[0]
        if (entry.isDirectory) return BackupFolderCallbacks.MARKER_BYTES
        val bytes = readCappedBytes(entry.handle) ?: return BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        if (bytes.isEmpty() && entry.size == null) BackupFolderCallbacks.MARKER_NOT_DOWNLOADED
        else BackupFolderCallbacks.MARKER_BYTES
    }

    override fun readMarkerBytes(): ByteArray? = synchronized(opLock) {
        val children = queryChildren() ?: return null
        val matches = children.filter {
            it.name == BackupFolderCallbacks.MARKER_NAME && !isTrackedUnderAnotherName(it, it.name)
        }
        if (matches.size != 1) return null
        val entry = matches[0]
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
        if (children.any { it.name == name && !isTrackedUnderAnotherName(it, name) } ||
            runHandles.containsKey(name) ||
            name in seenReservedNames
        ) {
            return "already_exists"
        }
        val createdUri = try {
            ops.createDocument("application/octet-stream", name)
        } catch (_: Throwable) {
            null
        } ?: run {
            // A lost answer after createDocument may have left a ghost reserved file on the drive.
            recordReservedIfSpecial(name)
            return "create_failed"
        }

        val (nameOk, createdDocId) = confirmNameMatch(createdUri, name)
        if (!nameOk) {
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
            val expectedDigest = MessageDigest.getInstance("SHA-256")
                .digest(contents)
                .joinToString("") { "%02x".format(it) }
            runHandles[name] = TrackedDoc(
                handle = createdUri,
                documentId = createdDocId,
                createdByThisRun = true,
                expectedBytesAndDigest = contents.size.toLong() to expectedDigest
            )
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
        if (children.any { it.name == destName && !isTrackedUnderAnotherName(it, destName) } ||
            runHandles.containsKey(destName) ||
            destName in seenReservedNames
        ) {
            return "already_exists"
        }

        val createdUri = try {
            ops.createDocument("application/octet-stream", destName)
        } catch (_: Throwable) {
            null
        } ?: run {
            recordReservedIfSpecial(destName)
            return "create_failed"
        }

        val (nameOk, createdDocId) = confirmNameMatch(createdUri, destName)
        if (!nameOk) {
            deleteQuietly(createdUri)
            return "provider_renamed"
        }

        return try {
            val out = ops.openOutputStream(createdUri, "wt")
            if (out == null) {
                deleteQuietly(createdUri)
                return "open_output_failed"
            }
            val md = MessageDigest.getInstance("SHA-256")
            var total = 0L
            FileInputStream(sourceFile).use { input ->
                out.use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        total += n
                        md.update(buf, 0, n)
                        output.write(buf, 0, n)
                    }
                    output.flush()
                }
            }
            val expectedDigest = md.digest().joinToString("") { "%02x".format(it) }
            runHandles[destName] = TrackedDoc(
                handle = createdUri,
                documentId = createdDocId,
                createdByThisRun = true,
                expectedBytesAndDigest = total to expectedDigest
            )
            null
        } catch (t: Throwable) {
            deleteQuietly(createdUri)
            if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "copy_failed"
        }
    }

    override fun copyToLocalFile(name: String, destLocalPath: String, maxBytes: Long): String? =
        synchronized(opLock) {
            if (maxBytes <= 0L) return "invalid_limit"
            val handle = resolveHandleForRead(name) ?: return "source_missing"
            val dst = File(destLocalPath)
            dst.parentFile?.mkdirs()
            return try {
                val input = ops.openInputStream(handle) ?: return "open_input_failed"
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

    /**
     * Shared Point 1 helper used by both `replace()` (R4) and `rename()` (when moving today's
     * earlier backup to a set-aside slot).
     *
     * When `ops.renameDocument` returned a handle (`returnedHandle`), ONLY that returned document
     * counts as ours — equal bytes alone never adopt another entry. If the provider gave our old
     * backup another name than `setAsideName` (e.g. a conflict name because another file landed
     * in the slot), verifies our returned handle's bytes, checks a fresh listing for `targetName`,
     * and moves it back to `targetName` through the returned handle. If moving back fails, touches
     * nothing else and returns `ERROR_KEPT_AS_PREFIX + realName`.
     */
    private fun confirmReturnedSetAsideMoveOrRestore(
        returnedHandle: Any,
        previousHandle: Any,
        previousDocId: String?,
        targetName: String,
        setAsideName: String,
        expectedOldBytes: Long,
        expectedOldDigest: String,
        failureCode: String,
        requireConfirmedBytes: Boolean
    ): StageSetAsideResult {
        val returnedDocId = resolveDocIdAfterRename(returnedHandle, previousHandle, previousDocId)
        val returnedHandles = setOf(returnedHandle)
        val returnedDocIds = setOfNotNull(returnedDocId)
        val stageDn = queryDisplayName(returnedHandle)
        if (stageDn == setAsideName) {
            return if (!requireConfirmedBytes ||
                streamSizeAndDigest(returnedHandle) == (expectedOldBytes to expectedOldDigest)
            ) {
                StageSetAsideResult.Confirmed(returnedHandle, returnedDocId)
            } else {
                StageSetAsideResult.Failed(failureCode)
            }
        }
        val afterStage = queryChildren()
        val ownEntry = afterStage?.firstOrNull { entry ->
            isKnownOwnEntry(entry, returnedHandles, returnedDocIds)
        }
        if (ownEntry != null && ownEntry.name == setAsideName) {
            return if (!requireConfirmedBytes ||
                streamSizeAndDigest(ownEntry.handle) == (expectedOldBytes to expectedOldDigest)
            ) {
                StageSetAsideResult.Confirmed(ownEntry.handle, ownEntry.documentId)
            } else {
                StageSetAsideResult.Failed(failureCode)
            }
        }
        // Provider gave our old backup another name than the chosen slot (e.g., a conflict name).
        // Move it back to targetName through the returned handle with the same byte and listing
        // checks as now; if that can't be done, touch nothing else and report its real name.
        val actualStageName = (ownEntry?.name ?: stageDn)?.takeIf { it.isNotEmpty() }
        if (actualStageName == null || actualStageName == targetName) {
            return StageSetAsideResult.Failed(failureCode)
        }
        val actualDocId = ownEntry?.documentId ?: returnedDocId
        val actualOwnHandles = setOf(returnedHandle)
        val actualOwnDocIds = setOfNotNull(actualDocId)
        runHandles.remove(targetName)
        runHandles[actualStageName] = TrackedDoc(
            handle = returnedHandle,
            documentId = actualDocId,
            createdByThisRun = false,
            previousName = targetName
        )
        val bytesOk = streamSizeAndDigest(returnedHandle) == (expectedOldBytes to expectedOldDigest)
        if (!bytesOk) {
            recordReservedIfSpecial(actualStageName)
            return StageSetAsideResult.Failed(failureCode)
        }
        val preBack = queryChildren()
        val occupiedByOther = preBack == null ||
            hasOtherDocumentNamed(preBack, targetName, actualOwnHandles, actualOwnDocIds)
        var movedBack = false
        var reportedKeptName = actualStageName
        if (!occupiedByOther) {
            try {
                val back = ops.renameDocument(returnedHandle, targetName)
                val backCand = back ?: returnedHandle
                val backDocId = resolveDocIdAfterRename(backCand, returnedHandle, actualDocId)
                val backOwnHandles = if (back != null) setOf(back) else actualOwnHandles
                val backOwnDocIds = if (back != null) setOfNotNull(backDocId) else actualOwnDocIds
                val backDn = queryDisplayName(backCand)
                val backListing = if (backDn == targetName) null else queryChildren()
                val backMatched = backListing?.firstOrNull {
                    it.name == targetName && isKnownOwnEntry(it, backOwnHandles, backOwnDocIds)
                }
                val backNameOk = backDn == targetName || backMatched != null
                if (backNameOk && streamSizeAndDigest(backCand) == (expectedOldBytes to expectedOldDigest)) {
                    movedBack = true
                    runHandles.remove(actualStageName)
                    runHandles[targetName] = TrackedDoc(
                        handle = backMatched?.handle ?: backCand,
                        documentId = backMatched?.documentId ?: backDocId,
                        createdByThisRun = false,
                        previousName = actualStageName
                    )
                } else if (back != null) {
                    val backOwnEntry = backListing?.firstOrNull {
                        isKnownOwnEntry(it, backOwnHandles, backOwnDocIds)
                    }
                    val newRealName = (backOwnEntry?.name ?: backDn)?.takeIf {
                        it.isNotEmpty() && it != targetName
                    }
                    if (newRealName != null) {
                        reportedKeptName = newRealName
                        runHandles.remove(actualStageName)
                        runHandles[newRealName] = TrackedDoc(
                            handle = backOwnEntry?.handle ?: back,
                            documentId = backOwnEntry?.documentId ?: backDocId,
                            createdByThisRun = false,
                            previousName = actualStageName
                        )
                    }
                }
            } catch (_: Throwable) {
            }
        }
        if (!movedBack) {
            recordReservedIfSpecial(reportedKeptName)
            return StageSetAsideResult.Failed("${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$reportedKeptName")
        }
        return StageSetAsideResult.Failed(failureCode)
    }

    override fun rename(fromName: String, toName: String): String? = synchronized(opLock) {
        lastRenamedTargetName = null
        lastRenamedDoc = null
        // Round 4 A1: Use this run's tracked handle first; consult the listing only for names
        // this run never touched, and refuse ambiguous duplicate names (A5).
        val trackedSrc = runHandles[fromName]
        val srcHandle: Any
        val srcDocId: String?
        val srcCreatedByRun: Boolean
        if (trackedSrc != null) {
            srcHandle = trackedSrc.handle
            srcDocId = trackedSrc.documentId
            srcCreatedByRun = trackedSrc.createdByThisRun
        } else {
            val children = queryChildren() ?: return "list_failed"
            val matches = children.filter { it.name == fromName && !isTrackedUnderAnotherName(it, fromName) }
            if (matches.isEmpty()) return "source_missing"
            if (matches.size > 1) return "ambiguous_source"
            srcHandle = matches[0].handle
            srcDocId = matches[0].documentId
            srcCreatedByRun = false
        }

        // Round 4 A4 + Round 5 B1 & B2: Ask the listing directly right before renaming whether
        // another document (or a slot already seen in use this run) occupies the destination; when
        // moving today's copy to a set-aside name, also require that the fresh listing still shows
        // this exact same source document under `fromName` (and no other document there).
        val existingTrackedDest = runHandles[toName]
        if (existingTrackedDest != null && existingTrackedDest.handle != srcHandle) {
            return "destination_exists"
        }
        if (toName in seenReservedNames && runHandles[toName]?.handle != srcHandle) {
            return "destination_exists"
        }
        val preChildren = queryChildren() ?: return "list_failed"
        val srcOwnHandles = setOf(srcHandle)
        val srcOwnDocIds = setOfNotNull(srcDocId)
        if (toName.contains(".set-aside-")) {
            val observed = observedExistingDocs[fromName]
            if (trackedSrc == null && observed != null) {
                val obsMatch = srcHandle == observed.first || (observed.second != null && srcDocId == observed.second)
                if (!obsMatch) {
                    return "source_changed"
                }
            }
            val srcShownAtFrom = preChildren.any {
                it.name == fromName && isKnownOwnEntry(it, srcOwnHandles, srcOwnDocIds)
            }
            if (!srcShownAtFrom || hasOtherDocumentNamed(preChildren, fromName, srcOwnHandles, srcOwnDocIds)) {
                return "source_moved_or_missing"
            }
        }
        if (hasOtherDocumentNamed(preChildren, toName, ownHandles = srcOwnHandles, ownDocIds = srcOwnDocIds)) {
            return "destination_exists"
        }
        // Final check Point 1 & Follow-up (8312843695):
        // - Moving today's file to a set-aside name: read today's bytes LAST right after the fresh
        //   listing and right before ops.renameDocument() with nothing in between.
        // - Moving this run's temporary copy to its destination (today's name or marker): read the
        //   temporary copy right after the fresh listing and compare size & digest right before
        //   ops.renameDocument() with nothing in between; on mismatch rename nothing & delete nothing.
        var preMoveOldCheck: Pair<Long, String>? = null
        if (toName.contains(".set-aside-")) {
            val expectedBytesAndDigest = observedExistingSizeAndDigest[fromName]
            if (trackedSrc == null && expectedBytesAndDigest != null) {
                val liveCheck = streamSizeAndDigest(srcHandle)
                if (liveCheck == null || liveCheck != expectedBytesAndDigest) {
                    return "source_bytes_changed"
                }
                preMoveOldCheck = liveCheck
            } else {
                preMoveOldCheck = streamSizeAndDigest(srcHandle) ?: return "digest_failed"
            }
        } else if (trackedSrc != null && trackedSrc.createdByThisRun) {
            val expectedNew = trackedSrc.expectedBytesAndDigest
            if (expectedNew != null) {
                val liveNewCheck = streamSizeAndDigest(srcHandle)
                if (liveNewCheck == null || liveNewCheck != expectedNew) {
                    return "new_file_mismatch"
                }
            }
        }

        return try {
            val renamed = try {
                ops.renameDocument(srcHandle, toName)
            } catch (_: Throwable) {
                null
            }
            val confirmedHandle: Any
            val confirmedDocId: String?
            if (toName.contains(".set-aside-") && renamed != null && preMoveOldCheck != null) {
                // Shared Point 1 helper: if the provider gave our old backup a conflict name,
                // move it back to today's name through the returned handle or return kept_as:<realName>.
                when (
                    val res = confirmReturnedSetAsideMoveOrRestore(
                        returnedHandle = renamed,
                        previousHandle = srcHandle,
                        previousDocId = srcDocId,
                        targetName = fromName,
                        setAsideName = toName,
                        expectedOldBytes = preMoveOldCheck.first,
                        expectedOldDigest = preMoveOldCheck.second,
                        failureCode = "rename_name_mismatch",
                        requireConfirmedBytes = false
                    )
                ) {
                    is StageSetAsideResult.Confirmed -> {
                        confirmedHandle = res.handle
                        confirmedDocId = res.docId
                    }
                    is StageSetAsideResult.Failed -> return res.error
                }
            } else {
                // Round 4 A3: A rename worked when the returned handle has the wanted display name
                // (a lagging listing showing the old name doesn't fail it). If the display name is
                // late or the reply was dropped, one fresh listing showing our handle at `toName`
                // is also enough.
                val candidateHandle = renamed ?: srcHandle
                val dn = queryDisplayName(candidateHandle)
                if (dn == toName) {
                    confirmedHandle = candidateHandle
                    confirmedDocId = resolveDocIdAfterRename(candidateHandle, srcHandle, srcDocId)
                } else {
                    val after = queryChildren()
                    val renameOwnHandles = if (renamed != null) setOf(renamed) else setOf(srcHandle)
                    val renameOwnDocIds = if (renamed != null) {
                        setOfNotNull(resolveDocIdAfterRename(renamed, srcHandle, srcDocId))
                    } else {
                        srcOwnDocIds
                    }
                    val matched = after?.firstOrNull {
                        it.name == toName && isKnownOwnEntry(it, renameOwnHandles, renameOwnDocIds)
                    }
                    if (matched == null) {
                        return if (renamed == null) "rename_failed" else "rename_name_mismatch"
                    }
                    confirmedHandle = matched.handle
                    confirmedDocId = matched.documentId
                }
            }
            runHandles.remove(fromName)
            recordReservedIfSpecial(toName)
            val nextTracked = TrackedDoc(
                handle = confirmedHandle,
                documentId = confirmedDocId,
                createdByThisRun = srcCreatedByRun,
                previousName = fromName,
                expectedBytesAndDigest = trackedSrc?.expectedBytesAndDigest
            )
            runHandles[toName] = nextTracked
            if (srcCreatedByRun) {
                lastRenamedTargetName = toName
                lastRenamedDoc = nextTracked
            }
            null
        } catch (_: Throwable) {
            "rename_failed"
        }
    }

    override fun moveOwnRenamedAside(name: String): String? = synchronized(opLock) {
        val doc = lastRenamedDoc
        if (lastRenamedTargetName != name || doc == null) {
            return "not_own_renamed"
        }
        lastRenamedTargetName = null
        lastRenamedDoc = null
        // Round 4 A1: Use the tracked handle directly; verify it is still at `name`.
        val cur = queryChildren() ?: return "list_failed"
        val ownHandles = setOf(doc.handle)
        val ownDocIds = setOfNotNull(doc.documentId)
        val dn = queryDisplayName(doc.handle)
        val listedAtName = cur.any { it.name == name && isKnownOwnEntry(it, ownHandles, ownDocIds) }
        if (dn != name && !listedAtName) {
            return "foreign_or_missing"
        }
        // If `cur` explicitly shows a DIFFERENT entry at `name` and our handle is not even there, refuse.
        if (!listedAtName && cur.any { it.name == name && !isKnownOwnEntry(it, ownHandles, ownDocIds) }) {
            return "foreign_or_missing"
        }
        val curNames = cur.mapTo(HashSet()) { it.name }
        val abortedName = (1..99)
            .map { ".$name.aborted-$it.tmp" }
            .firstOrNull { it !in curNames && !runHandles.containsKey(it) && it !in seenReservedNames }
            ?: return "no_aborted_name"
        return try {
            val moved = try {
                ops.renameDocument(doc.handle, abortedName)
            } catch (_: Throwable) {
                null
            }
            val cand = moved ?: doc.handle
            val movedOk = queryDisplayName(cand) == abortedName ||
                queryChildren()?.any {
                    it.name == abortedName && isKnownOwnEntry(it, setOfNotNull(moved, doc.handle), ownDocIds)
                } == true
            if (movedOk) {
                runHandles.remove(name)
                recordReservedIfSpecial(abortedName)
                runHandles[abortedName] = TrackedDoc(
                    handle = cand,
                    documentId = resolveDocId(cand, doc.documentId),
                    createdByThisRun = true,
                    previousName = name
                )
                null
            } else {
                "aborted_move_failed"
            }
        } catch (_: Throwable) {
            "aborted_move_failed"
        }
    }

    override fun deleteOwnTemp(name: String, expectedDigest: String): String? = synchronized(opLock) {
        if (expectedDigest.isEmpty() || !name.startsWith(".") || !name.endsWith(".tmp")) {
            return "not_own_temp"
        }
        val tracked = runHandles[name] ?: return "not_own_temp"
        if (!tracked.createdByThisRun) return "not_own_temp"
        val dn = queryDisplayName(tracked.handle)
        if (dn != null && dn != name) {
            val listedHere = queryChildren()?.any {
                it.name == name && isKnownOwnEntry(it, setOf(tracked.handle), setOfNotNull(tracked.documentId))
            } == true
            if (!listedHere) return "name_changed"
        }
        val check = streamSizeAndDigest(tracked.handle) ?: return "digest_failed"
        if (check.second != expectedDigest) return "digest_mismatch"
        val deleted = try {
            ops.deleteDocument(tracked.handle)
        } catch (_: Throwable) {
            false
        }
        return if (deleted || streamSizeAndDigest(tracked.handle) == null) {
            runHandles.remove(name)
            if (lastRenamedTargetName == name) {
                lastRenamedTargetName = null
                lastRenamedDoc = null
            }
            null
        } else {
            "delete_failed"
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

            // Round 4 A1 & A5: Resolve target and source via runHandles first, falling back to
            // listing only for untouched names (refusing ambiguous duplicates).
            val initialChildren = queryChildren()
            val trackedTarget = runHandles[targetName]
            val targetHandle: Any
            val oldDocId: String?
            if (trackedTarget != null) {
                targetHandle = trackedTarget.handle
                oldDocId = trackedTarget.documentId
            } else {
                val list = initialChildren ?: return "list_failed"
                val matches = list.filter { it.name == targetName && !isTrackedUnderAnotherName(it, targetName) }
                if (matches.isEmpty()) return "target_missing"
                if (matches.size > 1) return "target_ambiguous"
                val observed = observedExistingDocs[targetName]
                if (observed != null) {
                    val obsMatch = matches[0].handle == observed.first ||
                        (observed.second != null && matches[0].documentId == observed.second)
                    if (!obsMatch) return "target_changed"
                }
                targetHandle = matches[0].handle
                oldDocId = matches[0].documentId
            }

            val trackedSource = runHandles[fromName]
            val sourceHandle: Any
            val newDocId: String?
            if (trackedSource != null) {
                sourceHandle = trackedSource.handle
                newDocId = trackedSource.documentId
            } else {
                val list = initialChildren ?: return "list_failed"
                val matches = list.filter { it.name == fromName && !isTrackedUnderAnotherName(it, fromName) }
                if (matches.size != 1) return "source_missing"
                sourceHandle = matches[0].handle
                newDocId = matches[0].documentId
            }

            // R1 (Final check Point 1): Verify the new temporary copy FIRST.
            val sourceCheck = streamSizeAndDigest(sourceHandle) ?: return "source_verify_failed"
            if (sourceCheck.first != expectedNewBytes || sourceCheck.second != expectedNewDigest) {
                return "new_file_mismatch"
            }

            // R2 (A2, A4 & Round 5 B1, B2): Fresh listing with name and occupant checks (never
            // using the listing's size to decide):
            // - Skip any slot already seen in use during this run (B1 / Codex 1).
            // - Require that this SAME target document is still shown under `targetName` with no
            //   other document there (B2 / Codex 2).
            val preStageChildren = queryChildren() ?: return "list_failed"
            val preStageNames = preStageChildren.mapTo(HashSet()) { it.name }
            val setAsideName = setAsideCandidates.firstOrNull {
                it !in preStageNames && !runHandles.containsKey(it) && it !in seenReservedNames
            } ?: return "no_set_aside_name"
            val targetOwnHandles = setOf(targetHandle)
            val targetOwnDocIds = setOfNotNull(oldDocId)
            val targetShownAtName = preStageChildren.any {
                it.name == targetName && isKnownOwnEntry(it, targetOwnHandles, targetOwnDocIds)
            }
            if (!targetShownAtName) {
                return "target_moved_or_missing"
            }
            if (hasOtherDocumentNamed(preStageChildren, targetName, targetOwnHandles, targetOwnDocIds)) {
                return "target_ambiguous"
            }

            // R3 (Final check Point 1): Read today's file LAST and compare its streamed size and
            // SHA-256 right before ops.renameDocument() with nothing in between.
            val oldCheck = streamSizeAndDigest(targetHandle) ?: return "digest_failed"
            val observedOldBytesAndDigest = observedExistingSizeAndDigest[targetName]
            if (oldCheck.second != expectedOldDigest ||
                (trackedTarget == null && observedOldBytesAndDigest != null && oldCheck != observedOldBytesAndDigest)
            ) {
                return BackupFolderCallbacks.ERROR_FILE_CHANGED
            }
            val expectedOldBytes = oldCheck.first

            // R4: Rename the old copy to the visible set-aside name and confirm via handle first (A3).
            val stagedHandle = try {
                ops.renameDocument(targetHandle, setAsideName)
            } catch (_: Throwable) {
                null
            }
            var confirmedOldHandle: Any? = null
            var confirmedOldDocId: String? = null
            if (stagedHandle != null) {
                // Shared Point 1 helper (8311893258 & 8312843695): ONLY stagedHandle counts as
                // ours; on conflict name move back through stagedHandle or return kept_as:<realName>.
                when (
                    val res = confirmReturnedSetAsideMoveOrRestore(
                        returnedHandle = stagedHandle,
                        previousHandle = targetHandle,
                        previousDocId = oldDocId,
                        targetName = targetName,
                        setAsideName = setAsideName,
                        expectedOldBytes = expectedOldBytes,
                        expectedOldDigest = expectedOldDigest,
                        failureCode = "stage_rename_failed",
                        requireConfirmedBytes = true
                    )
                ) {
                    is StageSetAsideResult.Confirmed -> {
                        confirmedOldHandle = res.handle
                        confirmedOldDocId = res.docId
                    }
                    is StageSetAsideResult.Failed -> return res.error
                }
            } else {
                // Lost reply (renameDocument returned null or threw): keep the present lookup and
                // never proceed to swap or delete.
                val stageDn = queryDisplayName(targetHandle)
                if (stageDn == setAsideName) {
                    if (streamSizeAndDigest(targetHandle) == (expectedOldBytes to expectedOldDigest)) {
                        confirmedOldHandle = targetHandle
                        confirmedOldDocId = oldDocId
                    }
                }
                if (confirmedOldHandle == null) {
                    val afterStage = queryChildren()
                    val matched = afterStage?.firstOrNull { entry ->
                        entry.name == setAsideName && (
                            isKnownOwnEntry(entry, setOf(targetHandle), setOfNotNull(oldDocId)) ||
                                streamSizeAndDigest(entry.handle) == (expectedOldBytes to expectedOldDigest)
                            )
                    }
                    if (matched != null && streamSizeAndDigest(matched.handle) == (expectedOldBytes to expectedOldDigest)) {
                        confirmedOldHandle = matched.handle
                        confirmedOldDocId = matched.documentId
                    }
                }
                if (confirmedOldHandle != null) {
                    val ownOldHandles = setOf(confirmedOldHandle)
                    val ownOldDocIds = setOfNotNull(confirmedOldDocId)
                    runHandles.remove(targetName)
                    runHandles[setAsideName] = TrackedDoc(
                        handle = confirmedOldHandle,
                        documentId = confirmedOldDocId,
                        createdByThisRun = false,
                        previousName = targetName
                    )
                    val bytesOk = streamSizeAndDigest(confirmedOldHandle) == (expectedOldBytes to expectedOldDigest)
                    val preBack = if (bytesOk) queryChildren() else null
                    val occupiedByOther = preBack == null ||
                        hasOtherDocumentNamed(preBack, targetName, ownOldHandles, ownOldDocIds)
                    var movedBack = false
                    if (bytesOk && !occupiedByOther) {
                        try {
                            val back = ops.renameDocument(confirmedOldHandle, targetName)
                            val backCand = back ?: confirmedOldHandle
                            val backDocId = resolveDocIdAfterRename(backCand, confirmedOldHandle, confirmedOldDocId)
                            val backOwnHandles = if (back != null) setOf(back) else ownOldHandles
                            val backOwnDocIds = if (back != null) setOfNotNull(backDocId) else ownOldDocIds
                            val backOk = (queryDisplayName(backCand) == targetName ||
                                queryChildren()?.any {
                                    it.name == targetName && isKnownOwnEntry(it, backOwnHandles, backOwnDocIds)
                                } == true) &&
                                streamSizeAndDigest(backCand) == (expectedOldBytes to expectedOldDigest)
                            if (backOk) {
                                movedBack = true
                                runHandles.remove(setAsideName)
                                runHandles[targetName] = TrackedDoc(
                                    handle = backCand,
                                    documentId = backDocId,
                                    createdByThisRun = false,
                                    previousName = setAsideName
                                )
                            }
                        } catch (_: Throwable) {
                        }
                    }
                    if (!movedBack) {
                        recordReservedIfSpecial(setAsideName)
                        return "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
                    }
                }
                return "stage_rename_failed"
            }

            // A1: Record our verified staged old copy in runHandles (kept in runHandles while at
            // setAsideName, and promoted to seenReservedNames if rollback fails).
            val stagedOldHandle = confirmedOldHandle
            val stagedOldDocId = confirmedOldDocId
            val ownOldHandles = setOf(stagedOldHandle)
            val ownOldDocIds = setOfNotNull(stagedOldDocId)
            var keptOldName = setAsideName
            runHandles.remove(targetName)
            runHandles[setAsideName] = TrackedDoc(
                handle = stagedOldHandle,
                documentId = stagedOldDocId,
                createdByThisRun = false,
                previousName = targetName
            )

            // Place 2 of rollback (A1, A3, A4, A5, Point 5 & 8311893258 Point 1):
            // - Never touch any foreign document at targetName.
            // - When renameDocument returned a handle (or before swap was attempted), equal bytes
            //   alone NEVER make another entry ours.
            // - Never delete any file by handle/address alone (delete ONLY if streamed bytes match new copy).
            // - Read & verify stagedOldHandle bytes FIRST, then query a fresh listing right BEFORE
            //   renaming stagedOldHandle back to targetName so a newly arrived document is NEVER overwritten!
            fun rollbackOldFromSetAside(
                swappedNewHandle: Any?,
                swapRenameAttemptedWithNoHandle: Boolean = false
            ): Boolean {
                val ownNewHandles = when {
                    swappedNewHandle != null -> setOf(swappedNewHandle)
                    swapRenameAttemptedWithNoHandle -> setOf(sourceHandle)
                    else -> emptySet()
                }
                val ownNewDocIds = when {
                    swappedNewHandle != null -> setOfNotNull(resolveDocIdAfterRename(swappedNewHandle, sourceHandle, newDocId))
                    swapRenameAttemptedWithNoHandle -> setOfNotNull(newDocId)
                    else -> emptySet()
                }
                val cur = queryChildren() ?: return false
                val atTarget = cur.filter {
                    it.name == targetName && !isKnownOwnEntry(it, ownOldHandles, ownOldDocIds)
                }
                val handlesToMoveAside = LinkedHashSet<Any>()
                for (occ in atTarget) {
                    val isOurNew = isKnownOwnEntry(occ, ownNewHandles, ownNewDocIds) ||
                        (swappedNewHandle == null && swapRenameAttemptedWithNoHandle &&
                            streamSizeAndDigest(occ.handle) == (expectedNewBytes to expectedNewDigest))
                    if (!isOurNew) {
                        return false
                    }
                    handlesToMoveAside.add(occ.handle)
                }
                // A1: Also check our own swapped handle directly in case the listing lagged.
                if (swappedNewHandle != null && queryDisplayName(swappedNewHandle) == targetName) {
                    handlesToMoveAside.add(swappedNewHandle)
                }
                if (handlesToMoveAside.isNotEmpty()) {
                    val curNames = cur.mapTo(HashSet()) { it.name }
                    for (ownH in handlesToMoveAside) {
                        val abortedName = (1..99)
                            .map { ".$targetName.aborted-$it.tmp" }
                            .firstOrNull { it !in curNames && !runHandles.containsKey(it) && it !in seenReservedNames }
                        var cleared = false
                        if (abortedName != null) {
                            curNames.add(abortedName)
                            val moved = try {
                                ops.renameDocument(ownH, abortedName)
                            } catch (_: Throwable) {
                                null
                            }
                            val movedCand = moved ?: ownH
                            val movedDocId = resolveDocIdAfterRename(movedCand, ownH, newDocId)
                            val movedOwnHandles = if (moved != null) setOf(moved) else ownNewHandles + ownH
                            val movedOwnDocIds = if (moved != null) setOfNotNull(movedDocId) else ownNewDocIds
                            val movedOk = queryDisplayName(movedCand) == abortedName ||
                                queryChildren()?.any {
                                    it.name == abortedName && isKnownOwnEntry(it, movedOwnHandles, movedOwnDocIds)
                                } == true
                            if (movedOk) {
                                cleared = true
                                runHandles.remove(fromName)
                                runHandles.remove(targetName)
                                recordReservedIfSpecial(abortedName)
                                runHandles[abortedName] = TrackedDoc(
                                    handle = movedCand,
                                    documentId = movedDocId,
                                    createdByThisRun = true,
                                    previousName = targetName
                                )
                            }
                        }
                        if (!cleared) {
                            // Point 5: Delete ONLY when streamed size & digest match this run's new copy!
                            if (streamSizeAndDigest(ownH) != (expectedNewBytes to expectedNewDigest)) {
                                return false
                            }
                            deleteQuietly(ownH)
                            if (streamSizeAndDigest(ownH) != null) {
                                return false
                            }
                            runHandles.remove(fromName)
                            runHandles.remove(targetName)
                        }
                    }
                }
                // Verify staged old copy bytes FIRST (via handle directly, A1).
                if (streamSizeAndDigest(stagedOldHandle) != (expectedOldBytes to expectedOldDigest)) {
                    return false
                }
                // A4 (Codex Blocker 1): Query ONE fresh listing AFTER all reading of bytes is done,
                // right BEFORE renaming stagedOldHandle back to targetName! If ANY other document
                // is at targetName (or listing fails -> A5), refuse without touching it!
                val preRestore = queryChildren() ?: return false
                if (hasOtherDocumentNamed(preRestore, targetName, ownOldHandles, ownOldDocIds)) {
                    return false
                }
                return try {
                    val restored = ops.renameDocument(stagedOldHandle, targetName)
                    val restCand = restored ?: stagedOldHandle
                    val restDocId = resolveDocIdAfterRename(restCand, stagedOldHandle, stagedOldDocId)
                    val restOwnHandles = if (restored != null) setOf(restored) else ownOldHandles
                    val restOwnDocIds = if (restored != null) setOfNotNull(restDocId) else ownOldDocIds
                    val restDn = queryDisplayName(restCand)
                    val restListing = if (restDn == targetName) null else queryChildren()
                    val restMatched = restListing?.firstOrNull {
                        it.name == targetName && isKnownOwnEntry(it, restOwnHandles, restOwnDocIds)
                    }
                    val restNameOk = restDn == targetName || restMatched != null
                    if (!restNameOk) {
                        if (restored != null) {
                            val restOwnEntry = restListing?.firstOrNull {
                                isKnownOwnEntry(it, restOwnHandles, restOwnDocIds)
                            }
                            val restRealName = (restOwnEntry?.name ?: restDn)?.takeIf {
                                it.isNotEmpty() && it != targetName
                            }
                            if (restRealName != null) {
                                keptOldName = restRealName
                                runHandles.remove(setAsideName)
                                runHandles[restRealName] = TrackedDoc(
                                    handle = restOwnEntry?.handle ?: restored,
                                    documentId = restOwnEntry?.documentId ?: restDocId,
                                    createdByThisRun = false,
                                    previousName = setAsideName
                                )
                            }
                        }
                        return false
                    }
                    if (streamSizeAndDigest(restCand) != (expectedOldBytes to expectedOldDigest)) return false
                    runHandles.remove(setAsideName)
                    runHandles[targetName] = TrackedDoc(
                        handle = restMatched?.handle ?: restCand,
                        documentId = restMatched?.documentId ?: restDocId,
                        createdByThisRun = false,
                        previousName = setAsideName
                    )
                    true
                } catch (_: Throwable) {
                    false
                }
            }

            // R5 (A4): Check fresh listing right BEFORE swapping source into targetName.
            val preSwap = queryChildren()
            if (preSwap == null || hasOtherDocumentNamed(preSwap, targetName, ownOldHandles, ownOldDocIds)) {
                // Another document is at targetName (or listing failed -> A5). Do NOT rename source!
                val rolledBack = if (preSwap == null) rollbackOldFromSetAside(swappedNewHandle = null) else false
                if (!rolledBack) recordReservedIfSpecial(keptOldName)
                return if (rolledBack) "swap_rename_failed" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$keptOldName"
            }

            // Point 2 (8311893258): Re-read the temporary copy right after the fresh pre-swap
            // listing and right BEFORE ops.renameDocument(sourceHandle, targetName) with nothing
            // in between. On a mismatch (or unreadable temp), restore the old backup and leave the
            // other file completely alone (no rename to today's name, none to `.aborted-N.tmp`,
            // no delete).
            val preSwapSourceCheck = streamSizeAndDigest(sourceHandle)
            if (preSwapSourceCheck == null ||
                preSwapSourceCheck.first != expectedNewBytes ||
                preSwapSourceCheck.second != expectedNewDigest
            ) {
                val rolledBack = rollbackOldFromSetAside(swappedNewHandle = null)
                if (!rolledBack) recordReservedIfSpecial(keptOldName)
                return if (rolledBack) "new_file_mismatch" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$keptOldName"
            }

            val swappedUri = try {
                ops.renameDocument(sourceHandle, targetName)
            } catch (_: Throwable) {
                null
            }

            // R6 (A3 & 8311893258 Point 1): Confirm swap via returned handle first (a lagging
            // listing showing the old name does NOT fail it). When renameDocument returned a
            // handle, ONLY that returned handle counts as ours — equal bytes alone never make
            // another entry ours. When renameDocument returned null or threw, keep the present
            // fallback lookup.
            val swapCand = swappedUri ?: sourceHandle
            val swapDn = queryDisplayName(swapCand)
            var finalHandle: Any? = null
            var finalDocId: String? = resolveDocIdAfterRename(swapCand, sourceHandle, newDocId)
            var swapPlacedAtTarget = (swapDn == targetName)
            if (swapDn == targetName) {
                if (streamSizeAndDigest(swapCand) == (expectedNewBytes to expectedNewDigest)) {
                    finalHandle = swapCand
                }
            }
            if (finalHandle == null) {
                val afterSwap = queryChildren()
                val matched = if (swappedUri != null) {
                    val returnedSwapDocId = resolveDocIdAfterRename(swappedUri, sourceHandle, newDocId)
                    afterSwap?.firstOrNull { entry ->
                        entry.name == targetName &&
                            !isKnownOwnEntry(entry, ownOldHandles, ownOldDocIds) &&
                            isKnownOwnEntry(entry, setOf(swappedUri), setOfNotNull(returnedSwapDocId))
                    }
                } else {
                    afterSwap?.firstOrNull { entry ->
                        entry.name == targetName &&
                            !isKnownOwnEntry(entry, ownOldHandles, ownOldDocIds) && (
                                isKnownOwnEntry(entry, setOf(sourceHandle), setOfNotNull(newDocId)) ||
                                    streamSizeAndDigest(entry.handle) == (expectedNewBytes to expectedNewDigest)
                                )
                    }
                }
                if (matched != null) {
                    swapPlacedAtTarget = true
                    if (streamSizeAndDigest(matched.handle) == (expectedNewBytes to expectedNewDigest)) {
                        finalHandle = matched.handle
                        finalDocId = matched.documentId
                    }
                }
            }

            if (finalHandle == null) {
                val rolledBack = rollbackOldFromSetAside(
                    swappedNewHandle = swappedUri,
                    swapRenameAttemptedWithNoHandle = (swappedUri == null)
                )
                if (!rolledBack) recordReservedIfSpecial(keptOldName)
                val code = if (swappedUri == null || !swapPlacedAtTarget) "swap_rename_failed" else "final_verify_failed"
                return if (rolledBack) code else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$keptOldName"
            }

            // A4 & Round 5 B3 (Codex 3): Check fresh listing AGAIN after swap, right BEFORE
            // deleting the old copy:
            // - If listing fails -> roll back or keep old copy (never delete).
            // - If another document also has `targetName` -> keep old copy and don't report saved.
            // - If the new document (by its own handle/id) is NOT shown under `targetName` (for
            //   example the provider resolved it to a conflict name) -> keep old copy and don't
            //   report saved!
            val postSwapChildren = queryChildren()
            val ownNewHandles = if (swappedUri != null) {
                setOf(finalHandle, swappedUri)
            } else {
                setOf(finalHandle, sourceHandle)
            }
            val ownNewDocIds = if (swappedUri != null) {
                setOfNotNull(finalDocId, resolveDocIdAfterRename(swappedUri, sourceHandle, newDocId))
            } else {
                setOfNotNull(finalDocId, newDocId)
            }
            val allOwnHandles = ownNewHandles + stagedOldHandle
            val allOwnDocIds = ownNewDocIds + setOfNotNull(stagedOldDocId)
            if (postSwapChildren == null) {
                val rolledBack = rollbackOldFromSetAside(swappedNewHandle = finalHandle)
                if (!rolledBack) recordReservedIfSpecial(keptOldName)
                return if (rolledBack) "final_verify_failed" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$keptOldName"
            }
            if (hasOtherDocumentNamed(postSwapChildren, targetName, allOwnHandles, allOwnDocIds)) {
                // Move ONLY our own new handle aside to a free `.aborted-N.tmp` if possible so
                // the foreign document stays alone and untouched at targetName and the old copy
                // stays visibly at setAsideName. Never delete the old copy and never report saved.
                val curNames = postSwapChildren.mapTo(HashSet()) { it.name }
                val abortedName = (1..99)
                    .map { ".$targetName.aborted-$it.tmp" }
                    .firstOrNull { it !in curNames && !runHandles.containsKey(it) && it !in seenReservedNames }
                if (abortedName != null) {
                    try {
                        val moved = ops.renameDocument(finalHandle, abortedName)
                        if (moved != null && queryDisplayName(moved) == abortedName) {
                            runHandles.remove(fromName)
                            recordReservedIfSpecial(abortedName)
                            runHandles[abortedName] = TrackedDoc(
                                handle = moved,
                                documentId = resolveDocIdAfterRename(moved, finalHandle, finalDocId),
                                createdByThisRun = true,
                                previousName = targetName
                            )
                        }
                    } catch (_: Throwable) {
                    }
                }
                recordReservedIfSpecial(keptOldName)
                return "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$keptOldName"
            }
            val newShownAtTarget = postSwapChildren.any {
                it.name == targetName && isKnownOwnEntry(it, ownNewHandles, ownNewDocIds)
            }
            if (!newShownAtTarget) {
                val rolledBack = rollbackOldFromSetAside(swappedNewHandle = finalHandle)
                if (!rolledBack) recordReservedIfSpecial(keptOldName)
                return if (rolledBack) "final_verify_failed" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$keptOldName"
            }

            // R7 (A1 + A2 + B + Round 3 Point 2): Re-verify our staged old copy handle's bytes
            // directly BEFORE deleting it. After the delete attempt, ONLY `null` may be returned.
            if (stagedOldHandle != finalHandle &&
                streamSizeAndDigest(stagedOldHandle) == (expectedOldBytes to expectedOldDigest)
            ) {
                deleteQuietly(stagedOldHandle)
            }
            runHandles.remove(fromName)
            runHandles.remove(setAsideName)
            runHandles[targetName] = TrackedDoc(
                handle = finalHandle,
                documentId = finalDocId,
                createdByThisRun = true,
                previousName = fromName
            )
            null
        }

    override fun sizeOf(name: String): Long = synchronized(opLock) {
        // Round 4 A1 & A2: Use tracked handle first and ALWAYS count the actual streamed bytes —
        // never trust COLUMN_SIZE or queryAssetLength from the provider listing.
        val handle = resolveHandleForRead(name) ?: return -1L
        val check = streamSizeAndDigest(handle) ?: return -1L
        if (!runHandles.containsKey(name)) {
            observedExistingSizeAndDigest.putIfAbsent(name, check)
        }
        check.first
    }

    override fun digestOf(name: String): String? = synchronized(opLock) {
        val handle = resolveHandleForRead(name) ?: return null
        val check = streamSizeAndDigest(handle) ?: return null
        if (!runHandles.containsKey(name)) {
            observedExistingSizeAndDigest.putIfAbsent(name, check)
        }
        check.second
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
    private data class TrackedLocalFile(
        val fileKey: Any,
        val createdByThisRun: Boolean,
        val expectedBytesAndDigest: Pair<Long, String>? = null
    )

    private val opLock = Any()
    private val runFileKeys = HashMap<String, TrackedLocalFile>()
    private val seenReservedNames = HashSet<String>()
    private val observedExistingFileKeys = HashMap<String, Any>()
    private val observedExistingSizeAndDigest = HashMap<String, Pair<Long, String>>()
    private var lastRenamedTargetName: String? = null
    private var lastRenamedFileKey: Any? = null

    private fun isReservedSlotName(name: String): Boolean =
        name.contains(".set-aside-") ||
            name.contains(".aborted-") ||
            (name.startsWith(".") && name.endsWith(".tmp"))

    private fun isTrackedLocalKey(key: Any?): Boolean =
        key != null && runFileKeys.values.any { it.fileKey == key }

    private fun child(name: String): File {
        require(!name.contains('/') && !name.contains('\\') && name != "." && name != "..") {
            "Invalid backup child name."
        }
        return File(directory, name)
    }

    override fun listJson(): String? = synchronized(opLock) {
        if (!directory.isDirectory) return null
        val files = directory.listFiles() ?: return null
        val listedNames = HashSet<String>(files.size)
        val arr = JSONArray()
        for (f in files) {
            listedNames.add(f.name)
            val fk = fileKeyOf(f)
            if (isReservedSlotName(f.name) && !isTrackedLocalKey(fk)) {
                seenReservedNames.add(f.name)
            }
            val obj = JSONObject().put("name", f.name)
            if (f.isFile) {
                if (fk != null && !runFileKeys.containsKey(f.name)) {
                    observedExistingFileKeys.putIfAbsent(f.name, fk)
                }
                obj.put("bytes", f.length())
            } else {
                obj.put("bytes", JSONObject.NULL)
            }
            arr.put(obj)
        }
        for (reserved in seenReservedNames) {
            if (reserved !in listedNames) {
                arr.put(JSONObject().put("name", reserved).put("bytes", JSONObject.NULL))
            }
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
        if (f.exists() || name in seenReservedNames) return "already_exists"
        return try {
            if (!f.createNewFile()) return "already_exists"
            FileOutputStream(f).use {
                it.write(contents)
                it.fd.sync()
            }
            val expectedDigest = MessageDigest.getInstance("SHA-256")
                .digest(contents)
                .joinToString("") { "%02x".format(it) }
            fileKeyOf(f)?.let {
                runFileKeys[name] = TrackedLocalFile(
                    fileKey = it,
                    createdByThisRun = true,
                    expectedBytesAndDigest = contents.size.toLong() to expectedDigest
                )
            }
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
        if (dst.exists() || destName in seenReservedNames) return "already_exists"
        return try {
            if (!dst.createNewFile()) return "already_exists"
            val md = MessageDigest.getInstance("SHA-256")
            var total = 0L
            FileInputStream(src).use { input ->
                FileOutputStream(dst).use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        total += n
                        md.update(buf, 0, n)
                        output.write(buf, 0, n)
                    }
                    output.fd.sync()
                }
            }
            val expectedDigest = md.digest().joinToString("") { "%02x".format(it) }
            fileKeyOf(dst)?.let {
                runFileKeys[destName] = TrackedLocalFile(
                    fileKey = it,
                    createdByThisRun = true,
                    expectedBytesAndDigest = total to expectedDigest
                )
            }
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
        if (dst.exists() || toName in seenReservedNames) return "destination_exists"
        val tracked = runFileKeys[fromName]
        val srcKey = fileKeyOf(src)
        if (tracked != null && srcKey != tracked.fileKey) {
            return "source_handle_mismatch"
        }
        if (toName.contains(".set-aside-")) {
            val observed = observedExistingFileKeys[fromName]
            if (tracked == null && observed != null && srcKey != observed) {
                return "source_changed"
            }
            val expectedBytesAndDigest = observedExistingSizeAndDigest[fromName]
            if (tracked == null && expectedBytesAndDigest != null) {
                val liveCheck = streamSizeAndDigest(src)
                if (liveCheck == null || liveCheck != expectedBytesAndDigest) {
                    return "source_bytes_changed"
                }
            }
        } else if (tracked != null && tracked.createdByThisRun) {
            val expectedNew = tracked.expectedBytesAndDigest
            if (expectedNew != null) {
                val liveCheck = streamSizeAndDigest(src)
                if (liveCheck == null || liveCheck != expectedNew) {
                    return "new_file_mismatch"
                }
            }
        }
        return if (moveWithoutOverwrite(src, dst)) {
            runFileKeys.remove(fromName)
            if (isReservedSlotName(toName)) seenReservedNames.add(toName)
            val newKey = fileKeyOf(dst) ?: tracked?.fileKey
            val createdByRun = tracked?.createdByThisRun == true
            if (newKey != null) {
                runFileKeys[toName] = TrackedLocalFile(
                    fileKey = newKey,
                    createdByThisRun = createdByRun,
                    expectedBytesAndDigest = tracked?.expectedBytesAndDigest
                )
            }
            if (createdByRun) {
                lastRenamedTargetName = toName
                lastRenamedFileKey = newKey
            }
            null
        } else {
            if (dst.exists()) "destination_exists" else "rename_failed"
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
            .firstOrNull { !it.exists() && it.name !in seenReservedNames }
            ?: return "no_aborted_name"
        return if (moveWithoutOverwrite(target, aborted) && aborted.isFile && !target.exists()) {
            runFileKeys.remove(name)
            seenReservedNames.add(aborted.name)
            fileKeyOf(aborted)?.let { runFileKeys[aborted.name] = TrackedLocalFile(it, createdByThisRun = true) }
            null
        } else {
            "aborted_move_failed"
        }
    }

    override fun deleteOwnTemp(name: String, expectedDigest: String): String? = synchronized(opLock) {
        if (expectedDigest.isEmpty() || !name.startsWith(".") || !name.endsWith(".tmp")) {
            return "not_own_temp"
        }
        val tracked = runFileKeys[name] ?: return "not_own_temp"
        if (!tracked.createdByThisRun) return "not_own_temp"
        val f = child(name)
        if (!f.isFile) {
            runFileKeys.remove(name)
            return null
        }
        if (fileKeyOf(f) != tracked.fileKey) return "foreign_file"
        val check = streamSizeAndDigest(f) ?: return "digest_failed"
        if (check.second != expectedDigest) return "digest_mismatch"
        return if (f.delete() || !f.exists()) {
            runFileKeys.remove(name)
            null
        } else {
            "delete_failed"
        }
    }

    private fun fileKeyOf(file: File): Any? = try {
        Files.readAttributes(file.toPath(), BasicFileAttributes::class.java).fileKey()
    } catch (_: Throwable) {
        null
    }

    /**
     * Point 3 (8311893258): Refuses an occupied destination instead of overwriting it.
     * Uses kernel-atomic `Files.createLink` + `Files.delete` on POSIX filesystems so a
     * concurrent arrival at `dst` fails with `FileAlreadyExistsException` without ever
     * overwriting `dst`, falling back to `Files.move` (without `REPLACE_EXISTING`) only if
     * hard links are unsupported.
     */
    private fun moveWithoutOverwrite(src: File, dst: File): Boolean {
        val srcPath = src.toPath()
        val dstPath = dst.toPath()
        return try {
            Files.createLink(dstPath, srcPath)
            try {
                Files.delete(srcPath)
                true
            } catch (_: Throwable) {
                val srcKey = fileKeyOf(src)
                val dstKey = fileKeyOf(dst)
                if (srcKey != null && dstKey == srcKey) {
                    try {
                        Files.deleteIfExists(dstPath)
                    } catch (_: Throwable) {
                    }
                }
                false
            }
        } catch (_: java.nio.file.FileAlreadyExistsException) {
            false
        } catch (_: java.nio.file.NoSuchFileException) {
            false
        } catch (_: Throwable) {
            if (dst.exists()) return false
            try {
                Files.move(srcPath, dstPath)
                true
            } catch (_: Throwable) {
                false
            }
        }
    }

    internal var onBeforeStageMoveForTest: ((String) -> Unit)? = null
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
            val trackedSrc = runFileKeys[fromName]
            if (trackedSrc != null && fileKeyOf(src) != trackedSrc.fileKey) {
                return "source_missing"
            }
            // Final check Point 1: Verify the new temporary copy FIRST.
            val srcCheck = streamSizeAndDigest(src) ?: return "source_verify_failed"
            if (srcCheck.first != expectedNewBytes || srcCheck.second != expectedNewDigest) {
                return "new_file_mismatch"
            }
            val newFileKey = fileKeyOf(src)

            // Fresh directory/name check next: pick a free visible set-aside name and verify
            // target is still present with the expected file key.
            val setAsideName = setAsideCandidates.firstOrNull { cand ->
                !child(cand).exists() && !runFileKeys.containsKey(cand) && cand !in seenReservedNames
            } ?: return "no_set_aside_name"
            if (!target.isFile) {
                return "target_moved_or_missing"
            }
            val oldFileKey = fileKeyOf(target)
            val observedOldKey = observedExistingFileKeys[targetName]
            if (!runFileKeys.containsKey(targetName) && observedOldKey != null && oldFileKey != observedOldKey) {
                return "target_changed"
            }
            val staging = child(setAsideName)
            // Read today's file LAST and compare size and digest right before moving without overwrite.
            val oldCheck = streamSizeAndDigest(target) ?: return "digest_failed"
            val observedOldBytesAndDigest = observedExistingSizeAndDigest[targetName]
            if (oldCheck.second != expectedOldDigest ||
                (!runFileKeys.containsKey(targetName) && observedOldBytesAndDigest != null && oldCheck != observedOldBytesAndDigest)
            ) {
                return BackupFolderCallbacks.ERROR_FILE_CHANGED
            }
            val expectedOldBytes = oldCheck.first
            onBeforeStageMoveForTest?.invoke(setAsideName)
            if (!moveWithoutOverwrite(target, staging) || !staging.isFile || target.exists()) {
                if (staging.isFile && !target.exists()) {
                    val keyMatch = oldFileKey == null || fileKeyOf(staging) == oldFileKey
                    if (keyMatch && streamSizeAndDigest(staging) == (expectedOldBytes to expectedOldDigest)) {
                        // A4 Place 1: re-check target is still absent right after reading bytes.
                        if (target.exists() || !moveWithoutOverwrite(staging, target)) {
                            return "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
                        }
                    }
                }
                return "stage_rename_failed"
            }
            runFileKeys.remove(targetName)
            (fileKeyOf(staging) ?: oldFileKey)?.let {
                runFileKeys[setAsideName] = TrackedLocalFile(it, createdByThisRun = false)
            }

            onAfterStageForTest?.invoke(setAsideName)

            // Points A4, B, Round 3 Point 5 & 8311893258 Points 1–3: Never delete by fileKey/address
            // alone, never adopt a foreign occupant by bytes alone, and refuse occupied destinations.
            fun rollback(swapAttempted: Boolean): Boolean {
                if (target.exists()) {
                    if (!swapAttempted) {
                        return false
                    }
                    val occupantMatchesNewKey =
                        newFileKey != null && fileKeyOf(target) == newFileKey
                    if (!occupantMatchesNewKey) {
                        return false
                    }
                    val aborted = (1..99)
                        .map { child(".$targetName.aborted-$it.tmp") }
                        .firstOrNull { !it.exists() && it.name !in seenReservedNames }
                    val movedAside = aborted != null && moveWithoutOverwrite(target, aborted)
                    val cleared = if (movedAside) {
                        seenReservedNames.add(aborted!!.name)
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
                // A4 Place 2: Re-check target does not exist AFTER reading bytes, right before move.
                if (target.exists()) return false
                val movedBack = moveWithoutOverwrite(staging, target) &&
                    target.isFile &&
                    !staging.exists() &&
                    streamSizeAndDigest(target) == (expectedOldBytes to expectedOldDigest)
                if (movedBack) {
                    runFileKeys.remove(setAsideName)
                    (fileKeyOf(target) ?: oldFileKey)?.let {
                        runFileKeys[targetName] = TrackedLocalFile(it, createdByThisRun = false)
                    }
                }
                return movedBack
            }

            // Never overwrite an unrelated file that appeared under targetName between stage & swap!
            if (target.exists()) {
                val rolledBack = rollback(swapAttempted = false)
                if (!rolledBack) seenReservedNames.add(setAsideName)
                return if (rolledBack) "swap_rename_failed" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
            }
            // Point 2 (8311893258): Re-read the temporary copy right before moving it to targetName
            // with nothing in between. On mismatch, restore old backup and leave temp untouched.
            val preSwapSrcCheck = streamSizeAndDigest(src)
            if (preSwapSrcCheck == null ||
                preSwapSrcCheck.first != expectedNewBytes ||
                preSwapSrcCheck.second != expectedNewDigest
            ) {
                val rolledBack = rollback(swapAttempted = false)
                if (!rolledBack) seenReservedNames.add(setAsideName)
                return if (rolledBack) "new_file_mismatch" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
            }
            if (!moveWithoutOverwrite(src, target) || !target.isFile) {
                val rolledBack = rollback(swapAttempted = false)
                if (!rolledBack) seenReservedNames.add(setAsideName)
                return if (rolledBack) "swap_rename_failed" else "${BackupFolderCallbacks.ERROR_KEPT_AS_PREFIX}$setAsideName"
            }
            onAfterSwapForTest?.invoke()
            // Round 5 B3: Verify our new file (by its fileKey/inode and bytes) is shown under targetName
            // right before deleting the old copy.
            val finalCheck = streamSizeAndDigest(target)
            if (!target.isFile ||
                (newFileKey != null && fileKeyOf(target) != newFileKey) ||
                finalCheck == null ||
                finalCheck.first != expectedNewBytes ||
                finalCheck.second != expectedNewDigest
            ) {
                val rolledBack = rollback(swapAttempted = true)
                if (!rolledBack) seenReservedNames.add(setAsideName)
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
            runFileKeys.remove(fromName)
            runFileKeys.remove(setAsideName)
            (fileKeyOf(target) ?: newFileKey)?.let {
                runFileKeys[targetName] = TrackedLocalFile(it, createdByThisRun = true)
            }
            null
        }

    override fun sizeOf(name: String): Long = synchronized(opLock) {
        val f = child(name)
        if (!f.isFile) return -1L
        val check = streamSizeAndDigest(f) ?: return -1L
        if (!runFileKeys.containsKey(name)) {
            observedExistingSizeAndDigest.putIfAbsent(name, check)
        }
        check.first
    }

    override fun digestOf(name: String): String? = synchronized(opLock) {
        val f = child(name)
        if (!f.isFile) return null
        val check = streamSizeAndDigest(f) ?: return null
        if (!runFileKeys.containsKey(name)) {
            observedExistingSizeAndDigest.putIfAbsent(name, check)
        }
        check.second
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
    const val LOCAL_STORAGE_AUTHORITY: String = "com.android.externalstorage.documents"

    /**
     * Part A1 / A4: Accepts backup folders ONLY on this phone (`com.android.externalstorage.documents`:
     * internal storage, SD card, USB), plus debug-only `file://` test folders when [allowLocalFileUri]
     * is explicitly enabled. Uses pure JDK URI parsing so both Android runtime and JVM unit tests
     * execute the exact same rule.
     */
    fun isAllowedBackupFolderUri(uriString: String, allowLocalFileUri: Boolean): Boolean {
        val trimmed = uriString.trim()
        if (trimmed.isEmpty()) return false
        val parsed = try {
            java.net.URI(trimmed)
        } catch (_: Throwable) {
            return false
        }
        return when (parsed.scheme) {
            "content" -> parsed.rawAuthority == LOCAL_STORAGE_AUTHORITY
            "file" -> allowLocalFileUri && !parsed.path.isNullOrBlank()
            else -> false
        }
    }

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
        if (!isAllowedBackupFolderUri(uriString, allowLocalFileUri)) return null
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
