package local.example.raavu

import local.example.raavu.backup.BackupCrypto
import local.example.raavu.backup.BackupDecryptionException
import local.example.raavu.backup.BackupKeyStore
import local.example.raavu.backup.BackupWrapBackend
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Unit tests for Android backup cryptography (`BackupCrypto`) and Keystore key wrapping
 * (`BackupKeyStore`) using published PBKDF2-HMAC-SHA256 and NIST SP 800-38D AES-256-GCM test
 * vectors. Synthetic made-up passwords only.
 */
class BackupCryptoAndKeyStoreTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun pbkdf2HmacSha256MatchesPublishedAndPythonReferenceVectors() {
        // Published RFC 7914 / draft-josefsson-scrypt-kdf PBKDF2-HMAC-SHA256 vectors (dkLen = 32):
        assertEquals(
            "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
            BackupCrypto.toHex(
                BackupCrypto.deriveKey("password".toCharArray(), "salt".toByteArray(StandardCharsets.UTF_8), 1)
            )
        )
        assertEquals(
            "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43",
            BackupCrypto.toHex(
                BackupCrypto.deriveKey("password".toCharArray(), "salt".toByteArray(StandardCharsets.UTF_8), 2)
            )
        )
        assertEquals(
            "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a",
            BackupCrypto.toHex(
                BackupCrypto.deriveKey("password".toCharArray(), "salt".toByteArray(StandardCharsets.UTF_8), 4096)
            )
        )
        assertEquals(
            "348c89dbcbd32b2f32d814b8116e84cf2b17347ebc1800181c4e2a1fb8dd53e1",
            BackupCrypto.toHex(
                BackupCrypto.deriveKey(
                    "passwordPASSWORDpassword".toCharArray(),
                    "saltSALTsaltSALTsaltSALTsaltSALTsalt".toByteArray(StandardCharsets.UTF_8),
                    4096
                )
            )
        )
        // UTF-8 multi-byte password vector verified against Python hashlib.pbkdf2_hmac('sha256'):
        val utf8Key = BackupCrypto.deriveKey(
            "café-raavu".toCharArray(),
            BackupCrypto.fromHex("00112233445566778899aabbccddeeff")!!,
            4096
        )
        assertEquals("e9c325ea5266d11c262214dfb8d00eca122ffe24632d5fe86f381f3a04f15fe7", BackupCrypto.toHex(utf8Key))
        assertEquals("9614c921a6ce4fec", BackupCrypto.keyIdHex(utf8Key))

        // Production 600,000-round vector verified against Python hashlib.pbkdf2_hmac('sha256'):
        val key600k = BackupCrypto.deriveKey(
            "synthetic-backup-passphrase".toCharArray(),
            BackupCrypto.fromHex("0123456789abcdef0123456789abcdef")!!,
            BackupCrypto.DEFAULT_PBKDF2_ROUNDS
        )
        assertEquals("935bc1924487542b1cb826139d93035c957453f817d1a92652ca2b25ec4bfa7c", BackupCrypto.toHex(key600k))
        assertEquals("18d875702c3a05fb", BackupCrypto.keyIdHex(key600k))
    }

    @Test
    fun aes256GcmMatchesNistSp80038dTestCases14And16() {
        // NIST SP 800-38D Test Case 14 (256-bit key, empty PT, empty AAD, 96-bit IV):
        val k14 = BackupCrypto.fromHex("0000000000000000000000000000000000000000000000000000000000000000")!!
        val iv14 = BackupCrypto.fromHex("000000000000000000000000")!!
        val sealed14 = BackupCrypto.sealAesGcm(ByteArray(0), k14, ByteArray(0), nonce = iv14)
        assertEquals(
            "000000000000000000000000530f8afbc74536b9a963b4f1c4cb738b",
            BackupCrypto.toHex(sealed14)
        )
        assertArrayEquals(ByteArray(0), BackupCrypto.openAesGcm(sealed14, k14, ByteArray(0)))

        // NIST SP 800-38D Test Case 16 (256-bit key, 60-byte PT, 20-byte AAD, 96-bit IV):
        val k16 = BackupCrypto.fromHex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308")!!
        val iv16 = BackupCrypto.fromHex("cafebabefacedbaddecaf888")!!
        val pt16 = BackupCrypto.fromHex(
            "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72" +
                "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39"
        )!!
        val aad16 = BackupCrypto.fromHex("feedfacedeadbeeffeedfacedeadbeefabaddad2")!!
        val expectedCt16 =
            "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa" +
                "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662"
        val expectedTag16 = "76fc6ece0f4e1768cddf8853bb2d551b"

        val sealed16 = BackupCrypto.sealAesGcm(pt16, k16, aad16, nonce = iv16)
        assertEquals(
            "cafebabefacedbaddecaf888$expectedCt16$expectedTag16",
            BackupCrypto.toHex(sealed16)
        )
        assertArrayEquals(pt16, BackupCrypto.openAesGcm(sealed16, k16, aad16))

        // Flipping any ciphertext, tag, or AAD byte MUST fail authentication loudly.
        val tamperedCt = sealed16.copyOf().apply { this[20] = (this[20].toInt() xor 0x01).toByte() }
        var threwCt = false
        try {
            BackupCrypto.openAesGcm(tamperedCt, k16, aad16)
        } catch (_: BackupDecryptionException) {
            threwCt = true
        }
        assertTrue("Tampered ciphertext must throw BackupDecryptionException", threwCt)

        val tamperedAad = aad16.copyOf().apply { this[0] = (this[0].toInt() xor 0x80).toByte() }
        var threwAad = false
        try {
            BackupCrypto.openAesGcm(sealed16, k16, tamperedAad)
        } catch (_: BackupDecryptionException) {
            threwAad = true
        }
        assertTrue("Tampered AAD must throw BackupDecryptionException", threwAad)
    }

    @Test
    fun pbkdf2RoundsUpperAndLowerLimitsRejectDamagedOrMaliciousHeadersImmediately() {
        val salt = ByteArray(16) { 0x42 }
        for (badRounds in listOf(0, -1, BackupCrypto.MAX_PBKDF2_ROUNDS + 1, Int.MAX_VALUE)) {
            assertFalse(BackupCrypto.isAllowedRounds(badRounds))
            var threw = false
            try {
                BackupCrypto.deriveKey("synthetic-pass".toCharArray(), salt, badRounds)
            } catch (_: IllegalArgumentException) {
                threw = true
            }
            assertTrue("Rounds=$badRounds must throw IllegalArgumentException immediately", threw)
        }
    }

    private class FakeWrapBackend : BackupWrapBackend {
        private val keys = HashMap<String, ByteArray>()

        override fun containsKey(alias: String): Boolean = keys.containsKey(alias)

        override fun ensureKey(alias: String) {
            keys.computeIfAbsent(alias) { BackupCrypto.randomSalt() + BackupCrypto.randomSalt() }
        }

        override fun wrap(alias: String, plainKey: ByteArray, aad: ByteArray): BackupWrapBackend.WrappedBlob {
            val k = keys[alias] ?: throw IllegalStateException("Key missing")
            val iv = BackupCrypto.randomNonce()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(k, "AES"), GCMParameterSpec(128, iv))
            cipher.updateAAD(aad)
            return BackupWrapBackend.WrappedBlob(iv = iv, cipherText = cipher.doFinal(plainKey))
        }

        override fun unwrap(alias: String, iv: ByteArray, cipherText: ByteArray, aad: ByteArray): ByteArray {
            val k = keys[alias] ?: throw IllegalStateException("Key missing")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(k, "AES"), GCMParameterSpec(128, iv))
            cipher.updateAAD(aad)
            return cipher.doFinal(cipherText)
        }

        override fun deleteKey(alias: String) {
            keys.remove(alias)
        }
    }

    @Test
    fun backupKeyStoreWrapsNeverStoresPlaintextRecoversAfterKeystoreLossAndErasesCleanly() {
        val dir = tempFolder.newFolder("backup-keystore")
        val backend = FakeWrapBackend()
        val store = BackupKeyStore(backend = backend)
        val pw = "synthetic-4b-passphrase"

        assertTrue(store.status(dir) is BackupKeyStore.KeyStatus.NotSet)

        // 1. Set password (using internal test helper with smaller rounds; 600,000 minimum tested below).
        val firstKeyBytes: ByteArray
        val firstKeyId: String
        val firstSalt: ByteArray
        store.setNewPasswordForTest(dir, pw.toCharArray(), rounds = 4096).use { created ->
            firstKeyBytes = created.key.copyOf()
            firstKeyId = created.keyIdHex
            firstSalt = created.salt.copyOf()
        }

        // Metadata file MUST NEVER contain the password or the plaintext derived key!
        val metaFile = File(dir, BackupKeyStore.KEY_FILE_NAME)
        assertTrue(metaFile.isFile)
        val rawMeta = metaFile.readText()
        assertFalse("Password must NEVER be written to disk", rawMeta.contains(pw))
        assertFalse("Plaintext key hex must NEVER be written to disk", rawMeta.contains(BackupCrypto.toHex(firstKeyBytes)))
        assertFalse(
            "Plaintext key base64 must NEVER be written to disk",
            rawMeta.contains(Base64.getEncoder().encodeToString(firstKeyBytes))
        )

        // 2. Unwrap returns the exact same derived key, and close() zeroes it.
        assertTrue(store.status(dir) is BackupKeyStore.KeyStatus.Ready)
        val unwrapped = store.unwrapForBackup(dir) as BackupKeyStore.UnwrapResult.Success
        val leakedRef = unwrapped.key.key
        unwrapped.key.use { k ->
            assertArrayEquals(firstKeyBytes, k.key)
            assertEquals(firstKeyId, k.keyIdHex)
            assertArrayEquals(firstSalt, k.salt)
        }
        assertTrue("close() must zero plaintext key bytes", leakedRef.all { it == 0.toByte() })

        // 3. Simulate AndroidKeyStore losing the wrapping key -> NeedsPasswordReentry!
        backend.deleteKey(BackupKeyStore.DEFAULT_KEY_ALIAS)
        val lostStatus = store.status(dir)
        assertTrue(lostStatus is BackupKeyStore.KeyStatus.NeedsPasswordReentry)
        assertEquals(firstKeyId, (lostStatus as BackupKeyStore.KeyStatus.NeedsPasswordReentry).keyIdHex)
        assertTrue(store.unwrapForBackup(dir) is BackupKeyStore.UnwrapResult.NeedsPasswordReentry)

        // Wrong password is refused cleanly.
        assertTrue(
            store.reenterExistingPassword(dir, "wrong-synthetic-password".toCharArray())
                is BackupKeyStore.ReentryResult.WrongPassword
        )
        // Right password re-derives the exact same key (same salt/rounds/keyId) and re-wraps!
        val recovered = store.reenterExistingPassword(dir, pw.toCharArray())
        assertTrue(recovered is BackupKeyStore.ReentryResult.Success)
        (recovered as BackupKeyStore.ReentryResult.Success).key.use { k ->
            assertArrayEquals(firstKeyBytes, k.key)
            assertEquals(firstKeyId, k.keyIdHex)
        }
        assertTrue(store.status(dir) is BackupKeyStore.KeyStatus.Ready)

        // 4. Setting a brand-new password generates a fresh random salt!
        store.setNewPasswordForTest(dir, "another-synthetic-pass".toCharArray(), rounds = 4096).use { second ->
            assertNotEquals(BackupCrypto.toHex(firstSalt), BackupCrypto.toHex(second.salt))
            assertNotEquals(firstKeyId, second.keyIdHex)
        }

        // 5. deleteForErase removes BOTH file and Keystore alias cleanly!
        assertTrue(store.deleteForErase(dir))
        assertFalse(metaFile.exists())
        assertFalse(backend.containsKey(BackupKeyStore.DEFAULT_KEY_ALIAS))
        assertTrue(store.status(dir) is BackupKeyStore.KeyStatus.NotSet)
    }

    @Test
    fun setNewPasswordRefusesFewerThan600000Rounds() {
        val dir = tempFolder.newFolder("backup-keystore-rounds")
        val backend = FakeWrapBackend()
        val store = BackupKeyStore(backend = backend)
        for (badRounds in listOf(0, 1, 4096, 599_999, 5_000_001)) {
            assertThrows(IllegalArgumentException::class.java) {
                store.setNewPassword(dir, "synthetic-4b-passphrase".toCharArray(), rounds = badRounds)
            }
        }
        assertTrue(
            "Refused setNewPassword must not write any key file",
            store.status(dir) is BackupKeyStore.KeyStatus.NotSet
        )
    }
}
