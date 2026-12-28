package local.example.raavu.ble

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.KeyStoreException
import java.security.SecureRandom
import java.util.UUID
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec

class AndroidKeyStoreIdentityTest {
    private class FakeKeyBackend : PhoneKeyBackend {
        val keys = mutableMapOf<String, SecretKey>()
        var throwOnContains: Exception? = null
        var throwOnGet: Exception? = null
        var returnNullOnGet: Boolean = false
        var generateCalls = 0
        var hmacCalls = 0

        override fun containsKey(alias: String): Boolean {
            throwOnContains?.let { throw it }
            return keys.containsKey(alias)
        }

        override fun getKey(alias: String): SecretKey? {
            throwOnGet?.let { throw it }
            if (returnNullOnGet) return null
            return keys[alias]
        }

        override fun generateHmacKey(alias: String): SecretKey {
            generateCalls += 1
            val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
            val key = SecretKeySpec(bytes, "HmacSHA256")
            keys[alias] = key
            return key
        }

        override fun hmacSha256(key: SecretKey, message: ByteArray): ByteArray {
            hmacCalls += 1
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(key)
            return mac.doFinal(message)
        }
    }

    @Test
    fun derivesStablePhoneBoundUuidV5AndNormalizesCase() {
        val backend = FakeKeyBackend()
        val identity1 = AndroidKeyStoreIdentity(backend = backend)
        val status1 = identity1.status()
        assertTrue(status1 is PhoneIdentityStatus.Available)
        assertEquals(1, backend.generateCalls)

        val macUpper = "00:FF:00:FF:00:FF"
        val macLower = "00:ff:00:ff:00:ff"
        val uuid1 = identity1.peripheralIdForAddress(macUpper)
        val uuid2 = identity1.peripheralIdForAddress(macLower)
        assertNotNull(uuid1)
        assertEquals(uuid1, uuid2)

        // Must be a valid RFC 4122 Version 5 / Variant 1 UUID.
        val parsed = UUID.fromString(uuid1!!)
        assertEquals(5, parsed.version())
        assertEquals(2, parsed.variant())

        // Fresh instance on the SAME phone reuses the existing key and derives the exact same IDs.
        val identity2 = AndroidKeyStoreIdentity(backend = backend)
        assertEquals(status1, identity2.status())
        assertEquals(uuid1, identity2.peripheralIdForAddress(macUpper))
        assertEquals("Existing key must not be regenerated", 1, backend.generateCalls)

        // Different hardware MAC derives a different UUID on the same phone.
        val otherUuid = identity1.peripheralIdForAddress("00:FF:00:FF:00:00")
        assertNotNull(otherUuid)
        assertNotEquals(uuid1, otherUuid)
    }

    @Test
    fun rejectsMalformedHardwareAddresses() {
        val identity = AndroidKeyStoreIdentity(backend = FakeKeyBackend())
        for (bad in listOf("", "   ", "not-a-mac", "00:FF:00:FF:00", "00:FF:00:FF:00:FF:00", "GG:00:00:00:00:00")) {
            assertNull("Expected malformed address '$bad' to be rejected", identity.peripheralIdForAddress(bad))
        }
    }

    @Test
    fun transientKeystoreErrorsDoNotReplaceExistingKey() {
        val backend = FakeKeyBackend()
        val first = AndroidKeyStoreIdentity(backend = backend)
        val originalStatus = first.status() as PhoneIdentityStatus.Available
        val originalUuid = first.peripheralIdForAddress("00:FF:00:FF:00:FF")!!
        assertEquals(1, backend.generateCalls)

        // 1. Keystore throws while checking alias -> Unavailable, NEVER generates a replacement key.
        backend.throwOnContains = KeyStoreException("keystore locked")
        val retryAfterContainsErr = AndroidKeyStoreIdentity(backend = backend)
        assertTrue(retryAfterContainsErr.status() is PhoneIdentityStatus.Unavailable)
        assertNull(retryAfterContainsErr.peripheralIdForAddress("00:FF:00:FF:00:FF"))
        assertEquals("Transient containsKey error must not generate a new key", 1, backend.generateCalls)

        // 2. Alias exists, getKey throws -> Unavailable, NEVER generates a replacement key.
        backend.throwOnContains = null
        backend.throwOnGet = KeyStoreException("transient read error")
        val retryAfterGetErr = AndroidKeyStoreIdentity(backend = backend)
        assertTrue(retryAfterGetErr.status() is PhoneIdentityStatus.Unavailable)
        assertEquals("Transient getKey error must not generate a new key", 1, backend.generateCalls)

        // 3. Alias exists, getKey returns null -> Unavailable, NEVER generates a replacement key.
        backend.throwOnGet = null
        backend.returnNullOnGet = true
        val retryAfterNull = AndroidKeyStoreIdentity(backend = backend)
        assertTrue(retryAfterNull.status() is PhoneIdentityStatus.Unavailable)
        assertEquals("Unreadable existing key must not be replaced", 1, backend.generateCalls)

        // 4. Keystore recovers -> original key still matches the saved ring identically!
        backend.returnNullOnGet = false
        val recovered = AndroidKeyStoreIdentity(backend = backend)
        assertEquals(originalStatus, recovered.status())
        assertEquals(originalUuid, recovered.peripheralIdForAddress("00:FF:00:FF:00:FF"))
        assertEquals(1, backend.generateCalls)
    }

    @Test
    fun genuinelyAbsentKeyCreatesNewIdentityInvalidatingMovedOrWipedBinding() {
        val phoneABackend = FakeKeyBackend()
        val phoneA = AndroidKeyStoreIdentity(backend = phoneABackend)
        val tagA = (phoneA.status() as PhoneIdentityStatus.Available).bindingTag
        val uuidA = phoneA.peripheralIdForAddress("00:FF:00:FF:00:FF")!!

        // Phone B (or genuinely wiped keystore): containsKey cleanly returns false -> generates a new key.
        val phoneBBackend = FakeKeyBackend()
        val phoneB = AndroidKeyStoreIdentity(backend = phoneBBackend)
        val tagB = (phoneB.status() as PhoneIdentityStatus.Available).bindingTag
        val uuidB = phoneB.peripheralIdForAddress("00:FF:00:FF:00:FF")!!

        assertNotEquals("Different phones must have different binding tags", tagA, tagB)
        assertNotEquals("Same physical ring must derive a different peripheralID on Phone B", uuidA, uuidB)
    }

    @Test
    fun cachesDerivedIdentifiersInMemoryAndSanitizesKeystoreExceptionText() {
        val backend = FakeKeyBackend()
        val identity = AndroidKeyStoreIdentity(backend = backend)
        assertTrue(identity.status() is PhoneIdentityStatus.Available)
        val hmacAfterStatus = backend.hmacCalls
        assertEquals(1, hmacAfterStatus) // binding tag only

        val first = identity.peripheralIdForAddress("00:FF:00:FF:00:FF")
        assertNotNull(first)
        assertEquals("First MAC lookup should compute HMAC once", hmacAfterStatus + 1, backend.hmacCalls)

        // Repeated lookups (including different casing) must hit memory cache with zero extra KeyStore HMAC calls.
        for (addr in listOf("00:FF:00:FF:00:FF", "00:ff:00:ff:00:ff", " 00:FF:00:FF:00:FF ")) {
            assertEquals(first, identity.peripheralIdForAddress(addr))
        }
        assertEquals("Cached lookups must not call KeyStore HMAC again", hmacAfterStatus + 1, backend.hmacCalls)

        // Keystore exception message must never leak into PhoneIdentityStatus.Unavailable.
        val failingBackend = FakeKeyBackend().apply {
            throwOnContains = KeyStoreException("sensitive R09-SECRET 00:FF:00:FF:00:FF")
        }
        val unavailable = AndroidKeyStoreIdentity(backend = failingBackend).status() as PhoneIdentityStatus.Unavailable
        assertTrue("Expected non-blank safe message", unavailable.reason.isNotBlank())
        assertTrue(!unavailable.reason.contains("R09-SECRET"))
        assertTrue(!unavailable.reason.contains("00:FF:00:FF:00:FF"))
    }
}
