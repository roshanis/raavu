package local.example.raavu.backup

import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Arrays
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * Thrown when AES-256-GCM decryption fails authentication (tampered bytes, wrong AAD, wrong key,
 * or truncated ciphertext).
 */
class BackupDecryptionException(message: String, cause: Throwable? = null) :
    GeneralSecurityException(message, cause)

/**
 * Platform-only backup cryptography using Android / JDK JCA primitives (zero third-party crypto
 * libraries and zero custom ciphers):
 * - PBKDF2-HMAC-SHA256 (`SecretKeyFactory("PBKDF2WithHmacSHA256")`) with >= 600,000 rounds for
 *   password-derived 32-byte keys (BackupKeyKind.password = 2 in `PhoneBackupLock.swift`).
 * - AES-256-GCM (`Cipher("AES/GCM/NoPadding")`) producing `nonce(12) || ciphertext || tag(16)`
 *   with the 34-byte `"RRBK"` header as AAD — byte-for-byte compatible with Apple CryptoKit's
 *   `AES.GCM.SealedBox.combined`.
 *
 * Passwords and derived keys are never logged, persisted in clear, or saved in UI state.
 */
object BackupCrypto {
    const val DEFAULT_PBKDF2_ROUNDS = 600_000
    const val MIN_PBKDF2_ROUNDS = 1
    /** Upper cap on rounds read from a backup file so a damaged/crafted header cannot hang the phone. */
    const val MAX_PBKDF2_ROUNDS = 5_000_000
    const val MIN_PASSWORD_LENGTH = 8

    const val SALT_BYTES = 16
    const val KEY_BYTES = 32
    const val KEY_ID_BYTES = 8
    const val GCM_NONCE_BYTES = 12
    const val GCM_TAG_BITS = 128
    const val GCM_TAG_BYTES = 16

    private const val PBKDF2_ALGORITHM = "PBKDF2WithHmacSHA256"
    private const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
    private val KEY_ID_PREFIX = "roshi-ring backup key v1".toByteArray(StandardCharsets.UTF_8)

    private val secureRandom = SecureRandom()

    fun randomSalt(): ByteArray = ByteArray(SALT_BYTES).also { secureRandom.nextBytes(it) }

    fun randomNonce(): ByteArray = ByteArray(GCM_NONCE_BYTES).also { secureRandom.nextBytes(it) }

    fun isAllowedRounds(rounds: Int): Boolean = rounds in MIN_PBKDF2_ROUNDS..MAX_PBKDF2_ROUNDS

    /**
     * Derives a 32-byte AES key from [password] (UTF-8 encoded by JCA PBKDF2WithHmacSHA256),
     * [salt], and [rounds]. Rejects out-of-range round counts before doing any work.
     */
    fun deriveKey(password: CharArray, salt: ByteArray, rounds: Int): ByteArray {
        require(password.isNotEmpty()) { "Backup password must not be empty." }
        require(salt.isNotEmpty()) { "Backup salt must not be empty." }
        require(isAllowedRounds(rounds)) {
            "Backup PBKDF2 rounds must be between $MIN_PBKDF2_ROUNDS and $MAX_PBKDF2_ROUNDS."
        }
        val spec = PBEKeySpec(password, salt, rounds, KEY_BYTES * 8)
        return try {
            val factory = SecretKeyFactory.getInstance(PBKDF2_ALGORITHM)
            val encoded = factory.generateSecret(spec).encoded
            require(encoded.size == KEY_BYTES) { "Unexpected PBKDF2 output length." }
            encoded
        } finally {
            spec.clearPassword()
        }
    }

    /**
     * Computes the 8-byte key identifier matching `BackupLock.keyID(_:)` in `PhoneBackupLock.swift`:
     * first 8 bytes of `SHA-256("roshi-ring backup key v1" || key)`.
     */
    fun keyId(key: ByteArray): ByteArray {
        require(key.size == KEY_BYTES) { "Backup key must be $KEY_BYTES bytes." }
        val sha = MessageDigest.getInstance("SHA-256")
        sha.update(KEY_ID_PREFIX)
        sha.update(key)
        return sha.digest().copyOf(KEY_ID_BYTES)
    }

    fun keyIdHex(key: ByteArray): String = toHex(keyId(key))

    /**
     * Seals [plain] with AES-256-GCM, authenticating [aad] and using [nonce] (fresh random 12-byte
     * nonce by default). Returns `nonce(12) || ciphertext || tag(16)` matching CryptoKit's combined
     * sealed-box representation.
     */
    fun sealAesGcm(
        plain: ByteArray,
        key: ByteArray,
        aad: ByteArray,
        nonce: ByteArray = randomNonce()
    ): ByteArray {
        require(key.size == KEY_BYTES) { "AES-256 key must be $KEY_BYTES bytes." }
        require(nonce.size == GCM_NONCE_BYTES) { "GCM nonce must be $GCM_NONCE_BYTES bytes." }
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(GCM_TAG_BITS, nonce))
        if (aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        val outLen = cipher.getOutputSize(plain.size)
        val combined = ByteArray(GCM_NONCE_BYTES + outLen)
        System.arraycopy(nonce, 0, combined, 0, GCM_NONCE_BYTES)
        val written = cipher.doFinal(plain, 0, plain.size, combined, GCM_NONCE_BYTES)
        return if (written == outLen) combined else combined.copyOf(GCM_NONCE_BYTES + written)
    }

    /**
     * Opens a combined `nonce(12) || ciphertext || tag(16)` AES-256-GCM buffer with [key] and [aad].
     * Throws [BackupDecryptionException] when truncated or authentication fails.
     */
    fun openAesGcm(sealed: ByteArray, key: ByteArray, aad: ByteArray): ByteArray {
        require(key.size == KEY_BYTES) { "AES-256 key must be $KEY_BYTES bytes." }
        if (sealed.size < GCM_NONCE_BYTES + GCM_TAG_BYTES) {
            throw BackupDecryptionException("Sealed backup buffer is truncated.")
        }
        val nonce = sealed.copyOfRange(0, GCM_NONCE_BYTES)
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        return try {
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(GCM_TAG_BITS, nonce))
            if (aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            cipher.doFinal(sealed, GCM_NONCE_BYTES, sealed.size - GCM_NONCE_BYTES)
        } catch (e: AEADBadTagException) {
            throw BackupDecryptionException("Sealed backup failed authentication.", e)
        } catch (e: GeneralSecurityException) {
            throw BackupDecryptionException("Sealed backup could not be opened.", e)
        }
    }

    fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean = MessageDigest.isEqual(a, b)

    fun zero(bytes: ByteArray?) {
        if (bytes != null) Arrays.fill(bytes, 0.toByte())
    }

    fun zero(chars: CharArray?) {
        if (chars != null) Arrays.fill(chars, '\u0000')
    }

    fun toHex(bytes: ByteArray): String {
        val hexChars = "0123456789abcdef"
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = hexChars[v ushr 4]
            out[i * 2 + 1] = hexChars[v and 0x0F]
        }
        return String(out)
    }

    fun fromHex(hex: String): ByteArray? {
        if (hex.length % 2 != 0) return null
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            val hi = Character.digit(hex[i * 2], 16)
            val lo = Character.digit(hex[i * 2 + 1], 16)
            if (hi < 0 || lo < 0) return null
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }
}
