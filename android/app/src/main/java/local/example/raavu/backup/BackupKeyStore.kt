package local.example.raavu.backup

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Abstraction over AndroidKeyStore AES-256-GCM wrapping so unit tests can simulate keystore loss,
 * key invalidation, and clean erasure without requiring a device hardware keystore.
 */
interface BackupWrapBackend {
    data class WrappedBlob(val iv: ByteArray, val cipherText: ByteArray)

    fun containsKey(alias: String): Boolean
    fun ensureKey(alias: String)
    fun wrap(alias: String, plainKey: ByteArray, aad: ByteArray): WrappedBlob
    fun unwrap(alias: String, iv: ByteArray, cipherText: ByteArray, aad: ByteArray): ByteArray
    fun deleteKey(alias: String)
}

/**
 * Production AndroidKeyStore AES-256-GCM wrapper (API 31+, zero third-party dependencies).
 * Keys are non-exportable and stay bound to this phone; when cleared or lost, backups still open
 * with the owner's password and Raavu prompts for the password again.
 */
class AndroidKeyStoreWrapBackend : BackupWrapBackend {
    private fun loadKeyStore(): KeyStore =
        KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }

    override fun containsKey(alias: String): Boolean = loadKeyStore().containsAlias(alias)

    override fun ensureKey(alias: String) {
        val ks = loadKeyStore()
        if (ks.containsAlias(alias)) return
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        generator.generateKey()
    }

    override fun wrap(alias: String, plainKey: ByteArray, aad: ByteArray): BackupWrapBackend.WrappedBlob {
        val secretKey = loadKeyStore().getKey(alias, null) as? SecretKey
            ?: throw IllegalStateException("Keystore wrap key missing.")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey)
        if (aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        val cipherText = cipher.doFinal(plainKey)
        return BackupWrapBackend.WrappedBlob(iv = cipher.iv, cipherText = cipherText)
    }

    override fun unwrap(alias: String, iv: ByteArray, cipherText: ByteArray, aad: ByteArray): ByteArray {
        val secretKey = loadKeyStore().getKey(alias, null) as? SecretKey
            ?: throw IllegalStateException("Keystore wrap key missing.")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(BackupCrypto.GCM_TAG_BITS, iv))
        if (aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        return cipher.doFinal(cipherText)
    }

    override fun deleteKey(alias: String) {
        val ks = loadKeyStore()
        if (ks.containsAlias(alias)) {
            ks.deleteEntry(alias)
        }
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    }
}

/**
 * Plaintext derived backup key held strictly in transient memory while sealing one backup.
 * Always use inside `use { ... }` so [close] zeroes [key] immediately afterwards.
 */
class UnwrappedBackupKey(
    val key: ByteArray,
    val salt: ByteArray,
    val rounds: Int,
    val keyIdHex: String
) : AutoCloseable {
    override fun close() {
        BackupCrypto.zero(key)
    }
}

/**
 * Manages the password-derived 32-byte backup key wrapped under an `AndroidKeyStore` AES-256-GCM
 * key (`raavu.backup.wrap.v1`) in `<filesDir>/raavu-backup-key.json`.
 *
 * Security invariants:
 * - The user's password is NEVER persisted, logged, or stored in Android saved state.
 * - The plaintext 32-byte derived key is NEVER written to disk; only the Keystore-wrapped blob and
 *   the public header parameters (`salt`, `rounds`, `keyIdHex`) are stored.
 * - If the AndroidKeyStore key is lost or invalidated, Raavu detects `NeedsPasswordReentry`, asks
 *   the user for their backup password again (verifying `keyIdHex` against saved `salt`+`rounds`
 *   when present), re-wraps under a fresh Keystore key, and continues working seamlessly.
 * - Delete all my data removes both `raavu-backup-key.json` and the Keystore alias while leaving
 *   all backup files in the user's chosen folder openable with their password.
 */
internal interface BackupKeyStoreAccess {
    fun status(storageDir: File): BackupKeyStore.KeyStatus
    fun unwrapForBackup(storageDir: File): BackupKeyStore.UnwrapResult
    fun setNewPassword(
        storageDir: File,
        password: CharArray,
        rounds: Int = BackupCrypto.DEFAULT_PBKDF2_ROUNDS
    ): UnwrappedBackupKey
    fun reenterExistingPassword(storageDir: File, password: CharArray): BackupKeyStore.ReentryResult
    fun deleteForErase(storageDir: File): Boolean
}

class BackupKeyStore(
    private val backend: BackupWrapBackend = AndroidKeyStoreWrapBackend(),
    private val keyAlias: String = DEFAULT_KEY_ALIAS
) : BackupKeyStoreAccess {

    data class StoredMeta(
        val salt: ByteArray,
        val rounds: Int,
        val keyIdHex: String,
        val wrapIv: ByteArray,
        val wrappedKey: ByteArray
    )

    sealed class KeyStatus {
        data object NotSet : KeyStatus()
        data class Ready(val salt: ByteArray, val rounds: Int, val keyIdHex: String) : KeyStatus()
        data class NeedsPasswordReentry(
            val salt: ByteArray?,
            val rounds: Int?,
            val keyIdHex: String?,
            val fileCorrupt: Boolean
        ) : KeyStatus()
    }

    sealed class UnwrapResult {
        data class Success(val key: UnwrappedBackupKey) : UnwrapResult()
        data object NotSet : UnwrapResult()
        data class NeedsPasswordReentry(
            val salt: ByteArray?,
            val rounds: Int?,
            val keyIdHex: String?,
            val fileCorrupt: Boolean
        ) : UnwrapResult()
    }

    sealed class ReentryResult {
        data class Success(val key: UnwrappedBackupKey) : ReentryResult()
        data object WrongPassword : ReentryResult()
        data class Failed(val message: String) : ReentryResult()
    }

    override fun status(storageDir: File): KeyStatus = synchronized(storeLock) {
        val file = keyFile(storageDir)
        if (!file.exists()) return KeyStatus.NotSet
        val meta = readMeta(file) ?: return KeyStatus.NeedsPasswordReentry(
            salt = null, rounds = null, keyIdHex = null, fileCorrupt = true
        )
        return try {
            if (!backend.containsKey(keyAlias)) {
                KeyStatus.NeedsPasswordReentry(meta.salt, meta.rounds, meta.keyIdHex, fileCorrupt = false)
            } else {
                val unwrapped = backend.unwrap(keyAlias, meta.wrapIv, meta.wrappedKey, wrapAad(meta.salt, meta.rounds, meta.keyIdHex))
                try {
                    val matches = unwrapped.size == BackupCrypto.KEY_BYTES &&
                        BackupCrypto.keyIdHex(unwrapped) == meta.keyIdHex
                    if (matches) {
                        KeyStatus.Ready(meta.salt, meta.rounds, meta.keyIdHex)
                    } else {
                        KeyStatus.NeedsPasswordReentry(meta.salt, meta.rounds, meta.keyIdHex, fileCorrupt = false)
                    }
                } finally {
                    BackupCrypto.zero(unwrapped)
                }
            }
        } catch (_: Exception) {
            KeyStatus.NeedsPasswordReentry(meta.salt, meta.rounds, meta.keyIdHex, fileCorrupt = false)
        }
    }

    override fun unwrapForBackup(storageDir: File): UnwrapResult = synchronized(storeLock) {
        val file = keyFile(storageDir)
        if (!file.exists()) return UnwrapResult.NotSet
        val meta = readMeta(file) ?: return UnwrapResult.NeedsPasswordReentry(
            salt = null, rounds = null, keyIdHex = null, fileCorrupt = true
        )
        return try {
            if (!backend.containsKey(keyAlias)) {
                UnwrapResult.NeedsPasswordReentry(meta.salt, meta.rounds, meta.keyIdHex, fileCorrupt = false)
            } else {
                val unwrapped = backend.unwrap(keyAlias, meta.wrapIv, meta.wrappedKey, wrapAad(meta.salt, meta.rounds, meta.keyIdHex))
                if (unwrapped.size == BackupCrypto.KEY_BYTES && BackupCrypto.keyIdHex(unwrapped) == meta.keyIdHex) {
                    UnwrapResult.Success(UnwrappedBackupKey(unwrapped, meta.salt, meta.rounds, meta.keyIdHex))
                } else {
                    BackupCrypto.zero(unwrapped)
                    UnwrapResult.NeedsPasswordReentry(meta.salt, meta.rounds, meta.keyIdHex, fileCorrupt = false)
                }
            }
        } catch (_: Exception) {
            UnwrapResult.NeedsPasswordReentry(meta.salt, meta.rounds, meta.keyIdHex, fileCorrupt = false)
        }
    }

    /**
     * Creates a new backup key from [password] with a fresh 16-byte random salt and [rounds]
     * (must be in `600_000..5_000_000`; defaults to `600_000`), wraps it under AndroidKeyStore,
     * and saves metadata atomically. Caller should zero [password] in `finally`.
     */
    override fun setNewPassword(
        storageDir: File,
        password: CharArray,
        rounds: Int
    ): UnwrappedBackupKey = synchronized(storeLock) {
        require(rounds in BackupCrypto.DEFAULT_PBKDF2_ROUNDS..BackupCrypto.MAX_PBKDF2_ROUNDS) {
            "New backup passwords must use between ${BackupCrypto.DEFAULT_PBKDF2_ROUNDS} and ${BackupCrypto.MAX_PBKDF2_ROUNDS} PBKDF2 rounds."
        }
        createAndStorePasswordLocked(storageDir, password, rounds)
    }

    /**
     * Internal test-only entry point allowing unit tests to exercise wrapping, recovery, and
     * erasure with lower round counts without weakening production [setNewPassword].
     */
    internal fun setNewPasswordForTest(
        storageDir: File,
        password: CharArray,
        rounds: Int
    ): UnwrappedBackupKey = synchronized(storeLock) {
        require(BackupCrypto.isAllowedRounds(rounds)) {
            "Test PBKDF2 rounds must be between ${BackupCrypto.MIN_PBKDF2_ROUNDS} and ${BackupCrypto.MAX_PBKDF2_ROUNDS}."
        }
        createAndStorePasswordLocked(storageDir, password, rounds)
    }

    private fun createAndStorePasswordLocked(
        storageDir: File,
        password: CharArray,
        rounds: Int
    ): UnwrappedBackupKey {
        val salt = BackupCrypto.randomSalt()
        val derived = BackupCrypto.deriveKey(password, salt, rounds)
        try {
            val keyIdHex = BackupCrypto.keyIdHex(derived)
            wrapAndStoreLocked(storageDir, derived, salt, rounds, keyIdHex)
            return UnwrappedBackupKey(derived.copyOf(), salt, rounds, keyIdHex)
        } finally {
            BackupCrypto.zero(derived)
        }
    }

    /**
     * Re-derives the existing backup key using the saved `salt`, `rounds`, and `keyIdHex` after
     * AndroidKeyStore lost its wrapping key. Returns [ReentryResult.WrongPassword] when the
     * password does not match `keyIdHex`; otherwise re-wraps under a fresh Keystore key.
     */
    override fun reenterExistingPassword(storageDir: File, password: CharArray): ReentryResult = synchronized(storeLock) {
        val meta = readMeta(keyFile(storageDir))
            ?: return ReentryResult.Failed("Raavu couldn't read its saved backup key details. Set a new backup password instead.")
        val expectedId = BackupCrypto.fromHex(meta.keyIdHex)
            ?: return ReentryResult.Failed("Raavu couldn't read its saved backup key details. Set a new backup password instead.")
        if (!BackupCrypto.isAllowedRounds(meta.rounds)) {
            return ReentryResult.Failed("Raavu couldn't read its saved backup key details. Set a new backup password instead.")
        }
        val derived = try {
            BackupCrypto.deriveKey(password, meta.salt, meta.rounds)
        } catch (_: Exception) {
            return ReentryResult.Failed("Couldn't check that backup password just now. Try again.")
        }
        try {
            val derivedId = BackupCrypto.keyId(derived)
            if (!BackupCrypto.constantTimeEquals(derivedId, expectedId)) {
                return ReentryResult.WrongPassword
            }
            // Replace any broken keystore entry cleanly before re-wrapping.
            try {
                backend.deleteKey(keyAlias)
            } catch (_: Exception) {
            }
            wrapAndStoreLocked(storageDir, derived, meta.salt, meta.rounds, meta.keyIdHex)
            ReentryResult.Success(UnwrappedBackupKey(derived.copyOf(), meta.salt, meta.rounds, meta.keyIdHex))
        } catch (_: Exception) {
            ReentryResult.Failed("Raavu couldn't save the backup key in secure storage just now. Try again.")
        } finally {
            BackupCrypto.zero(derived)
        }
    }

    /**
     * Deletes the wrapped key file (`raavu-backup-key.json` + `.tmp`) and removes this app's
     * AndroidKeyStore wrapping key (`raavu.backup.wrap.v1`). Used by Delete all my data (D8).
     * Returns `true` only when both the file and the Keystore key are confirmed gone.
     */
    override fun deleteForErase(storageDir: File): Boolean = synchronized(storeLock) {
        var ok = true
        val file = keyFile(storageDir)
        if (file.exists() && !file.delete()) ok = false
        storageDir.listFiles()?.forEach { child ->
            if (child.name.startsWith("$KEY_FILE_NAME.tmp")) {
                if (!child.delete()) ok = false
            }
        }
        try {
            backend.deleteKey(keyAlias)
            if (backend.containsKey(keyAlias)) ok = false
        } catch (_: Exception) {
            ok = false
        }
        ok && !file.exists()
    }

    private fun wrapAndStoreLocked(
        storageDir: File,
        derivedKey: ByteArray,
        salt: ByteArray,
        rounds: Int,
        keyIdHex: String
    ) {
        val aad = wrapAad(salt, rounds, keyIdHex)
        val blob = try {
            backend.ensureKey(keyAlias)
            backend.wrap(keyAlias, derivedKey, aad)
        } catch (_: Exception) {
            // If an existing keystore entry became permanently invalidated, recreate it once and wrap.
            backend.deleteKey(keyAlias)
            backend.ensureKey(keyAlias)
            backend.wrap(keyAlias, derivedKey, aad)
        }
        val b64 = Base64.getEncoder()
        val json = JSONObject().apply {
            put("schema", SCHEMA_VERSION)
            put("kind", KIND)
            put("saltBase64", b64.encodeToString(salt))
            put("rounds", rounds)
            put("keyIdHex", keyIdHex)
            put("wrapIvBase64", b64.encodeToString(blob.iv))
            put("wrappedKeyBase64", b64.encodeToString(blob.cipherText))
        }.toString()
        writeAtomic(keyFile(storageDir), json.toByteArray(StandardCharsets.UTF_8))
    }

    private fun readMeta(file: File): StoredMeta? {
        if (!file.isFile) return null
        return try {
            val obj = JSONObject(file.readText(StandardCharsets.UTF_8))
            if (obj.optInt("schema", -1) != SCHEMA_VERSION) return null
            if (obj.optString("kind", "") != KIND) return null
            val b64 = Base64.getDecoder()
            val salt = b64.decode(obj.getString("saltBase64"))
            val rounds = obj.getInt("rounds")
            val keyIdHex = obj.getString("keyIdHex").lowercase()
            val iv = b64.decode(obj.getString("wrapIvBase64"))
            val wrapped = b64.decode(obj.getString("wrappedKeyBase64"))
            if (salt.size != BackupCrypto.SALT_BYTES) return null
            if (!BackupCrypto.isAllowedRounds(rounds)) return null
            if (keyIdHex.length != BackupCrypto.KEY_ID_BYTES * 2 || BackupCrypto.fromHex(keyIdHex) == null) return null
            if (iv.size != BackupCrypto.GCM_NONCE_BYTES || wrapped.size < BackupCrypto.KEY_BYTES + BackupCrypto.GCM_TAG_BYTES) {
                return null
            }
            StoredMeta(salt, rounds, keyIdHex, iv, wrapped)
        } catch (_: Exception) {
            null
        }
    }

    private fun wrapAad(salt: ByteArray, rounds: Int, keyIdHex: String): ByteArray =
        "$KIND|v$SCHEMA_VERSION|${BackupCrypto.toHex(salt)}|$rounds|$keyIdHex".toByteArray(StandardCharsets.UTF_8)

    private fun writeAtomic(target: File, bytes: ByteArray) {
        val parent = target.parentFile ?: throw IllegalStateException("Missing parent dir for backup key file.")
        if (!parent.exists()) parent.mkdirs()
        val tmp = File(parent, "$KEY_FILE_NAME.tmp.${System.nanoTime()}")
        try {
            FileOutputStream(tmp).use { out ->
                out.write(bytes)
                out.fd.sync()
            }
            Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } catch (e: Exception) {
            tmp.delete()
            throw e
        }
    }

    private fun keyFile(storageDir: File): File = File(storageDir, KEY_FILE_NAME)

    companion object {
        const val KEY_FILE_NAME = "raavu-backup-key.json"
        const val DEFAULT_KEY_ALIAS = "raavu.backup.wrap.v1"
        private const val SCHEMA_VERSION = 1
        private const val KIND = "raavu-android-backup-key"
        private val storeLock = Any()
    }
}
