package local.example.raavu.ble

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey

/**
 * Abstraction over AndroidKeyStore operations so unit tests can exercise every failure mode
 * (available, transient read error not replacing the key, existing alias unreadable, and genuinely
 * absent key generating a new phone-bound key) without needing a real device keystore.
 */
interface PhoneKeyBackend {
    /**
     * Loads the keystore and checks whether [alias] exists.
     * Throws on transient keystore errors (locked/corrupt/provider error).
     */
    fun containsKey(alias: String): Boolean

    /**
     * Reads an existing [SecretKey] for [alias]. May return null or throw on transient error.
     */
    fun getKey(alias: String): SecretKey?

    /**
     * Generates and stores a new non-exportable HMAC-SHA256 [SecretKey] at [alias].
     * Called ONLY when [containsKey] succeeded cleanly and returned `false`.
     */
    fun generateHmacKey(alias: String): SecretKey

    /**
     * Computes HMAC-SHA256 over [message] with [key].
     */
    fun hmacSha256(key: SecretKey, message: ByteArray): ByteArray

    /**
     * Deletes [alias] from the keystore if present (used by Delete all my data, Promise D8).
     */
    fun deleteKey(alias: String) {}
}

/**
 * Production AndroidKeyStore backend (API 31+, zero third-party dependencies).
 * Keys generated inside AndroidKeyStore are non-exportable and never move when app files are
 * copied to another phone.
 */
class AndroidKeyStoreBackend : PhoneKeyBackend {
    private fun loadKeyStore(): KeyStore =
        KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }

    override fun containsKey(alias: String): Boolean = loadKeyStore().containsAlias(alias)

    override fun getKey(alias: String): SecretKey? = loadKeyStore().getKey(alias, null) as? SecretKey

    override fun generateHmacKey(alias: String): SecretKey {
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_HMAC_SHA256,
            ANDROID_KEYSTORE
        )
        val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN).build()
        generator.init(spec)
        return generator.generateKey()
    }

    override fun hmacSha256(key: SecretKey, message: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(key)
        return mac.doFinal(message)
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
 * Derives phone-bound RFC 4122 Version 5 UUIDs for Android BLE `BluetoothDevice` addresses using
 * a non-exportable AndroidKeyStore HMAC-SHA256 key (Promise R3).
 *
 * Key unavailability policy:
 * - "Not available right now" (keystore load/read throws, or alias exists but `getKey` fails):
 *   returns [PhoneIdentityStatus.Unavailable] and NEVER generates a replacement key.
 * - "Gone" (keystore opens cleanly and confirms `!containsKey(alias)`):
 *   generates a fresh key; any pin saved under an earlier key will fail matching so the user
 *   chooses the ring again while keeping all readings in `ring.db`.
 */
class AndroidKeyStoreIdentity(
    private val backend: PhoneKeyBackend = AndroidKeyStoreBackend(),
    private val keyAlias: String = DEFAULT_KEY_ALIAS
) : PhoneRingIdentity {
    private val lock = Any()

    @Volatile
    private var cachedKey: SecretKey? = null

    @Volatile
    private var cachedBindingTag: String? = null

    private val derivedIdCache = ConcurrentHashMap<String, String>()

    private sealed class KeyResolution {
        data class Ready(val key: SecretKey, val bindingTag: String) : KeyResolution()
        data class Failed(val reason: String) : KeyResolution()
    }

    private fun resolveKey(): KeyResolution {
        val existingKey = cachedKey
        val existingTag = cachedBindingTag
        if (existingKey != null && existingTag != null) {
            return KeyResolution.Ready(existingKey, existingTag)
        }
        synchronized(lock) {
            val k = cachedKey
            val t = cachedBindingTag
            if (k != null && t != null) {
                return KeyResolution.Ready(k, t)
            }
            val exists = try {
                backend.containsKey(keyAlias)
            } catch (_: Exception) {
                return KeyResolution.Failed("Phone ring identity key is temporarily unavailable. Try again later.")
            }

            val secretKey = if (exists) {
                try {
                    backend.getKey(keyAlias)
                        ?: return KeyResolution.Failed("Phone ring identity key exists but could not be read right now.")
                } catch (_: Exception) {
                    return KeyResolution.Failed("Phone ring identity key could not be read right now. Try again later.")
                }
            } else {
                try {
                    backend.generateHmacKey(keyAlias)
                } catch (_: Exception) {
                    return KeyResolution.Failed("Phone ring identity key could not be created right now.")
                }
            }

            val tag = try {
                val digest = backend.hmacSha256(secretKey, BINDING_CHECK_CONTEXT.toByteArray(StandardCharsets.UTF_8))
                digest.toHexLower()
            } catch (_: Exception) {
                return KeyResolution.Failed("Phone ring identity key could not be verified right now.")
            }

            if (cachedBindingTag != tag) {
                derivedIdCache.clear()
            }
            cachedKey = secretKey
            cachedBindingTag = tag
            return KeyResolution.Ready(secretKey, tag)
        }
    }

    override fun status(): PhoneIdentityStatus = when (val res = resolveKey()) {
        is KeyResolution.Ready -> PhoneIdentityStatus.Available(res.bindingTag)
        is KeyResolution.Failed -> PhoneIdentityStatus.Unavailable(res.reason)
    }

    override fun peripheralIdForAddress(hardwareAddress: String): String? {
        val canonical = normalizeMacAddress(hardwareAddress) ?: return null
        val ready = resolveKey() as? KeyResolution.Ready ?: return null
        derivedIdCache[canonical]?.let { return it }
        val digest = try {
            backend.hmacSha256(
                ready.key,
                (PERIPHERAL_PREFIX + canonical).toByteArray(StandardCharsets.UTF_8)
            )
        } catch (_: Exception) {
            return null
        }
        if (digest.size < 16) return null
        val uuid = formatUuidV5(digest)
        if (derivedIdCache.size >= MAX_CACHE_ENTRIES) {
            derivedIdCache.clear()
        }
        derivedIdCache[canonical] = uuid
        return uuid
    }

    /**
     * Deletes this app's phone-binding HMAC key from AndroidKeyStore and clears in-memory caches
     * (Delete all my data, Promise D8). Returns `true` only when confirmed absent.
     */
    fun deleteForErase(): Boolean = synchronized(lock) {
        cachedKey = null
        cachedBindingTag = null
        derivedIdCache.clear()
        try {
            backend.deleteKey(keyAlias)
            !backend.containsKey(keyAlias)
        } catch (_: Exception) {
            false
        }
    }

    companion object {
        const val DEFAULT_KEY_ALIAS = "raavu.ring.phone-binding.v1"
        private const val MAX_CACHE_ENTRIES = 512
        private const val BINDING_CHECK_CONTEXT = "raavu-binding-check-v1"
        private const val PERIPHERAL_PREFIX = "raavu-android-peripheral-v1:"
        private val MAC_REGEX = Regex("^[0-9A-F]{2}(:[0-9A-F]{2}){5}$")

        fun normalizeMacAddress(raw: String): String? {
            val trimmed = raw.trim().uppercase(Locale.ROOT)
            return if (MAC_REGEX.matches(trimmed)) trimmed else null
        }

        fun formatUuidV5(digest: ByteArray): String {
            require(digest.size >= 16) { "Expected at least 16 digest bytes" }
            val b = digest.copyOfRange(0, 16)
            // RFC 4122 Version 5 (name-based) and Variant 1 (DCE 1.1).
            b[6] = ((b[6].toInt() and 0x0F) or 0x50).toByte()
            b[8] = ((b[8].toInt() and 0x3F) or 0x80).toByte()
            return buildString(36) {
                for (i in 0 until 16) {
                    if (i == 4 || i == 6 || i == 8 || i == 10) append('-')
                    append("%02X".format(Locale.ROOT, b[i].toInt() and 0xFF))
                }
            }
        }

        private fun ByteArray.toHexLower(): String =
            joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 0xFF) }
    }
}
