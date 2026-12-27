package local.example.raavu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class FetchSqliteScriptTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun androidRoot(): File {
        val srcProp = System.getProperty("raavu.appSrcDir")
        val appDir = if (!srcProp.isNullOrBlank()) checkNotNull(File(srcProp).parentFile) else File(".").canonicalFile
        return checkNotNull(appDir.parentFile)
    }

    private fun scriptFile(): File {
        val script = File(androidRoot(), "scripts/fetch-sqlite.sh")
        assertTrue("Expected fetch-sqlite.sh at $script", script.isFile)
        return script
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun makeZip(cContent: ByteArray, hContent: ByteArray): File {
        val zip = tempFolder.newFile("synthetic-sqlite.zip")
        ZipOutputStream(zip.outputStream()).use { out ->
            out.putNextEntry(ZipEntry("sqlite-amalgamation/sqlite3.c"))
            out.write(cContent)
            out.closeEntry()
            out.putNextEntry(ZipEntry("sqlite-amalgamation/sqlite3.h"))
            out.write(hContent)
            out.closeEntry()
        }
        return zip
    }

    private fun runFetch(envOverrides: Map<String, String>): Pair<Int, String> {
        val pb = ProcessBuilder("bash", scriptFile().absolutePath)
        pb.environment().apply {
            remove("RAAVU_SQLITE_URL")
            remove("RAAVU_SQLITE_ZIP_SHA256")
            remove("RAAVU_SQLITE_C_SHA256")
            remove("RAAVU_SQLITE_H_SHA256")
            remove("RAAVU_SQLITE_OUT_DIR")
            putAll(envOverrides)
        }
        pb.redirectErrorStream(true)
        val proc = pb.start()
        val output = proc.inputStream.bufferedReader().readText()
        return proc.waitFor() to output
    }

    @Test
    fun verifiesChecksumsExtractsFilesAndIsIdempotent() {
        val cBytes = "/* synthetic sqlite3.c */\n".toByteArray()
        val hBytes = "/* synthetic sqlite3.h */\n".toByteArray()
        val zip = makeZip(cBytes, hBytes)
        val outDir = tempFolder.newFolder("vendor-ok")

        val zipSha = sha256Hex(zip.readBytes())
        val cSha = sha256Hex(cBytes)
        val hSha = sha256Hex(hBytes)

        val (rc1, out1) = runFetch(
            mapOf(
                "RAAVU_SQLITE_URL" to zip.toURI().toString(),
                "RAAVU_SQLITE_ZIP_SHA256" to zipSha,
                "RAAVU_SQLITE_C_SHA256" to cSha,
                "RAAVU_SQLITE_H_SHA256" to hSha,
                "RAAVU_SQLITE_OUT_DIR" to outDir.absolutePath
            )
        )
        assertEquals("Expected fetch-sqlite.sh to succeed: $out1", 0, rc1)
        assertEquals(cBytes.decodeToString(), File(outDir, "sqlite3.c").readText())
        assertEquals(hBytes.decodeToString(), File(outDir, "sqlite3.h").readText())

        // Second run with an invalid URL must succeed via verified cache without re-downloading.
        val (rc2, out2) = runFetch(
            mapOf(
                "RAAVU_SQLITE_URL" to "file:///nonexistent.zip",
                "RAAVU_SQLITE_ZIP_SHA256" to zipSha,
                "RAAVU_SQLITE_C_SHA256" to cSha,
                "RAAVU_SQLITE_H_SHA256" to hSha,
                "RAAVU_SQLITE_OUT_DIR" to outDir.absolutePath
            )
        )
        assertEquals("Expected cached fast path to succeed: $out2", 0, rc2)
        assertTrue(out2.contains("already verified"))
    }

    @Test
    fun failsLoudlyAndWritesNothingOnZipOrMemberChecksumMismatch() {
        val cBytes = "/* synthetic sqlite3.c */\n".toByteArray()
        val hBytes = "/* synthetic sqlite3.h */\n".toByteArray()
        val zip = makeZip(cBytes, hBytes)
        val zipSha = sha256Hex(zip.readBytes())
        val cSha = sha256Hex(cBytes)
        val hSha = sha256Hex(hBytes)
        val wrongSha = "0".repeat(64)

        val badZipDir = tempFolder.newFolder("vendor-bad-zip")
        val (rcZip, outZip) = runFetch(
            mapOf(
                "RAAVU_SQLITE_URL" to zip.toURI().toString(),
                "RAAVU_SQLITE_ZIP_SHA256" to wrongSha,
                "RAAVU_SQLITE_C_SHA256" to cSha,
                "RAAVU_SQLITE_H_SHA256" to hSha,
                "RAAVU_SQLITE_OUT_DIR" to badZipDir.absolutePath
            )
        )
        assertNotEquals("Expected non-zero exit on zip SHA-256 mismatch", 0, rcZip)
        assertTrue(outZip.contains("SHA-256 mismatch"))
        assertFalse(File(badZipDir, "sqlite3.c").exists())
        assertFalse(File(badZipDir, "sqlite3.h").exists())

        val badMemberDir = tempFolder.newFolder("vendor-bad-member")
        val (rcMember, outMember) = runFetch(
            mapOf(
                "RAAVU_SQLITE_URL" to zip.toURI().toString(),
                "RAAVU_SQLITE_ZIP_SHA256" to zipSha,
                "RAAVU_SQLITE_C_SHA256" to wrongSha,
                "RAAVU_SQLITE_H_SHA256" to hSha,
                "RAAVU_SQLITE_OUT_DIR" to badMemberDir.absolutePath
            )
        )
        assertNotEquals("Expected non-zero exit on sqlite3.c SHA-256 mismatch", 0, rcMember)
        assertTrue(outMember.contains("SHA-256 mismatch"))
        assertFalse(File(badMemberDir, "sqlite3.c").exists())
        assertFalse(File(badMemberDir, "sqlite3.h").exists())
    }

    @Test
    fun refusesChecksumOrUrlOverridesWithoutNonDefaultOutDir() {
        val (rcMissingDir, outMissingDir) = runFetch(
            mapOf("RAAVU_SQLITE_ZIP_SHA256" to "0".repeat(64))
        )
        assertNotEquals("Expected override without RAAVU_SQLITE_OUT_DIR to fail", 0, rcMissingDir)
        assertTrue(outMissingDir.contains("require RAAVU_SQLITE_OUT_DIR"))

        val defaultVendor = File(androidRoot().parentFile, "ios/RingKit/Sources/CSQLiteAndroid/vendor")
        val (rcDefaultDir, outDefaultDir) = runFetch(
            mapOf(
                "RAAVU_SQLITE_URL" to "file:///tmp/fake.zip",
                "RAAVU_SQLITE_OUT_DIR" to defaultVendor.absolutePath
            )
        )
        assertNotEquals("Expected override targeting default vendor dir to fail", 0, rcDefaultDir)
        assertTrue(outDefaultDir.contains("cannot target the default vendor directory"))
    }
}
