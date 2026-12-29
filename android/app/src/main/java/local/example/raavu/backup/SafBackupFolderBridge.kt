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
    fun rename(fromName: String, toName: String): String?
    fun replace(
        targetName: String,
        fromName: String,
        expectedOldDigest: String,
        expectedNewDigest: String,
        expectedNewBytes: Long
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
 * - `replace(targetName, fromName, expectedDigest)` re-verifies `targetName`'s SHA-256 under a
 *   process lock, stages `targetName` to a hidden free name, renames the already-verified `fromName`
 *   to `targetName` (rolling back on failure), and only afterwards deletes the staged old copy.
 */
class SafBackupFolderBridge internal constructor(
    private val ops: SafDocumentOps
) : BackupFolderCallbacks {
    constructor(context: Context, treeUri: Uri) : this(
        ContentResolverSafDocumentOps(context.contentResolver, treeUri)
    )

    private val opLock = Any()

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
            null
        } catch (t: Throwable) {
            deleteQuietly(createdUri)
            if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "copy_failed"
        }
    }

    override fun rename(fromName: String, toName: String): String? = synchronized(opLock) {
        val children = queryChildren() ?: return "list_failed"
        if (children.any { it.name == toName }) return "destination_exists"
        val src = children.firstOrNull { it.name == fromName } ?: return "source_missing"
        return try {
            val renamed = ops.renameDocument(src.handle, toName)
                ?: return "rename_failed"
            val actualName = queryDisplayName(renamed)
            if (actualName != toName) "rename_name_mismatch" else null
        } catch (_: Throwable) {
            "rename_failed"
        }
    }

    override fun replace(
        targetName: String,
        fromName: String,
        expectedOldDigest: String,
        expectedNewDigest: String,
        expectedNewBytes: Long
    ): String? =
        synchronized(opLock) {
            if (expectedOldDigest.isEmpty() || expectedNewDigest.isEmpty() || expectedNewBytes <= 0L) {
                return "invalid_expected_copy"
            }
            val children = queryChildren() ?: return "list_failed"
            val target = children.firstOrNull { it.name == targetName } ?: return "target_missing"
            val source = children.firstOrNull { it.name == fromName } ?: return "source_missing"

            // R2: Re-verify the existing file under targetName still has the recorded old digest.
            val liveOldDigest = streamDigest(target.handle) ?: return "digest_failed"
            if (liveOldDigest != expectedOldDigest) {
                return BackupFolderCallbacks.ERROR_FILE_CHANGED
            }

            // R3: Re-verify the new temp file matches the verified size & digest BEFORE moving target.
            val sourceCheck = streamSizeAndDigest(source.handle) ?: return "source_verify_failed"
            if (sourceCheck.first != expectedNewBytes || sourceCheck.second != expectedNewDigest) {
                return "new_file_mismatch"
            }

            val names = children.mapTo(HashSet()) { it.name }
            val stagingName = (1..99)
                .map { ".$targetName.replacing-$it.tmp" }
                .firstOrNull { it !in names }
                ?: return "no_staging_name"

            // R4: Move the old copy to the hidden staging name and verify via a fresh listing
            //     (catches both throws and provider false-successes).
            val stagedHandle = try {
                ops.renameDocument(target.handle, stagingName)
            } catch (_: Throwable) {
                null
            }
            val afterStage = queryChildren()
            val stagedEntry = afterStage?.firstOrNull { it.name == stagingName }
            val targetStillPresentAfterStage = afterStage?.any { it.name == targetName } ?: true
            if (stagedHandle == null || stagedEntry == null || targetStillPresentAfterStage) {
                // If the provider threw after actually moving target -> stagingName, roll it back.
                if (stagedEntry != null && !targetStillPresentAfterStage) {
                    try {
                        ops.renameDocument(stagedEntry.handle, targetName)
                    } catch (_: Throwable) {
                    }
                }
                return "stage_rename_failed"
            }

            fun rollbackStagedOriginal() {
                val cur = queryChildren()
                val badTarget = cur?.firstOrNull { it.name == targetName && it.documentId != stagedEntry.documentId }
                if (badTarget != null) {
                    val curNames = cur.mapTo(HashSet()) { it.name }
                    val abortedName = (1..99)
                        .map { ".$targetName.aborted-$it.tmp" }
                        .firstOrNull { it !in curNames }
                    val movedAside = if (abortedName != null) {
                        try {
                            val moved = ops.renameDocument(badTarget.handle, abortedName)
                            moved != null && queryDisplayName(moved) == abortedName
                        } catch (_: Throwable) {
                            false
                        }
                    } else {
                        false
                    }
                    if (!movedAside) {
                        // Only delete the failed new copy so targetName is free for the original.
                        deleteQuietly(badTarget.handle)
                    }
                }
                val liveStaged = queryChildren()?.firstOrNull { it.name == stagingName }?.handle ?: stagedEntry.handle
                try {
                    ops.renameDocument(liveStaged, targetName)
                } catch (_: Throwable) {
                }
            }

            // R5: Move the verified temp copy into targetName.
            val swappedUri = try {
                ops.renameDocument(source.handle, targetName)
            } catch (_: Throwable) {
                null
            }
            if (swappedUri == null || queryDisplayName(swappedUri) != targetName) {
                rollbackStagedOriginal()
                return "swap_rename_failed"
            }

            // R6: Freshly list and re-verify the file under targetName against expectedNewBytes
            //     and expectedNewDigest BEFORE deleting the staged original copy!
            val afterSwap = queryChildren()
            val finalTarget = afterSwap?.firstOrNull {
                it.name == targetName && it.documentId != stagedEntry.documentId
            }
            val finalCheck = finalTarget?.let { streamSizeAndDigest(it.handle) }
            if (finalCheck == null ||
                finalCheck.first != expectedNewBytes ||
                finalCheck.second != expectedNewDigest
            ) {
                rollbackStagedOriginal()
                return "final_verify_failed"
            }

            // R7: Final target is freshly listed and proven byte-for-byte; now remove only staged old copy.
            val stagedToDelete = afterSwap.firstOrNull { it.name == stagingName }?.handle ?: stagedEntry.handle
            deleteQuietly(stagedToDelete)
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
            null
        } catch (t: Throwable) {
            dst.delete()
            if (isNoSpaceThrowable(t)) BackupFolderCallbacks.ERROR_NO_SPACE else "copy_failed"
        }
    }

    override fun rename(fromName: String, toName: String): String? = synchronized(opLock) {
        val src = child(fromName)
        val dst = child(toName)
        if (!src.exists()) return "source_missing"
        if (dst.exists()) return "destination_exists"
        return if (src.renameTo(dst)) null else "rename_failed"
    }

    override fun replace(
        targetName: String,
        fromName: String,
        expectedOldDigest: String,
        expectedNewDigest: String,
        expectedNewBytes: Long
    ): String? =
        synchronized(opLock) {
            if (expectedOldDigest.isEmpty() || expectedNewDigest.isEmpty() || expectedNewBytes <= 0L) {
                return "invalid_expected_copy"
            }
            val target = child(targetName)
            val src = child(fromName)
            if (!target.isFile) return "target_missing"
            if (!src.isFile) return "source_missing"
            val liveDigest = streamDigest(target) ?: return "digest_failed"
            if (liveDigest != expectedOldDigest) {
                return BackupFolderCallbacks.ERROR_FILE_CHANGED
            }
            val srcCheck = streamSizeAndDigest(src) ?: return "source_verify_failed"
            if (srcCheck.first != expectedNewBytes || srcCheck.second != expectedNewDigest) {
                return "new_file_mismatch"
            }
            val staging = (1..99)
                .map { child(".$targetName.replacing-$it.tmp") }
                .firstOrNull { !it.exists() }
                ?: return "no_staging_name"
            if (!target.renameTo(staging) || !staging.isFile || target.exists()) {
                if (staging.isFile && !target.exists()) {
                    staging.renameTo(target)
                }
                return "stage_rename_failed"
            }

            fun rollback() {
                if (target.exists()) {
                    val aborted = (1..99)
                        .map { child(".$targetName.aborted-$it.tmp") }
                        .firstOrNull { !it.exists() }
                    if (aborted == null || !target.renameTo(aborted)) {
                        target.delete()
                    }
                }
                if (staging.isFile && !target.exists()) {
                    staging.renameTo(target)
                }
            }

            if (!src.renameTo(target) || !target.isFile) {
                rollback()
                return "swap_rename_failed"
            }
            val finalCheck = streamSizeAndDigest(target)
            if (finalCheck == null ||
                finalCheck.first != expectedNewBytes ||
                finalCheck.second != expectedNewDigest
            ) {
                rollback()
                return "final_verify_failed"
            }
            staging.delete()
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
