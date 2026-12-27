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

    private fun scriptFile(): File {
        val srcProp = System.getProperty("raavu.appSrcDir")
        val appDir = if (!srcProp.isNullOrBlank()) File(srcProp).parentFile else File(".").canonicalFile
        val script = File(appDir.parentFile, "scripts/fetch-sqlite.sh")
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

    private fun runFetch(
        zipUrl: String,
        zipSha: String,
        cSha: String,
        hSha: String,
        outDir: File
    ): Pair<Int, String> {
        val pb = ProcessBuilder("bash", scriptFile().absolutePath)
        pb.environment().apply {
            put("RAAVU_SQLITE_URL", zipUrl)
            put("RAAVU_SQLITE_ZIP_SHA256", zipSha)
            put("RAAVU_SQLITE_C_SHA256", cSha)
            put("RAAVU_SQLITE_H_SHA256", hSha)
            put("RAAVU_SQLITE_OUT_DIR", outDir.absolutePath)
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

        val (rc1, out1) = runFetch(zip.toURI().toString(), zipSha, cSha, hSha, outDir)
        assertEquals("Expected fetch-sqlite.sh to succeed: $out1", 0, rc1)
        assertEquals(cBytes.decodeToString(), File(outDir, "sqlite3.c").readText())
        assertEquals(hBytes.decodeToString(), File(outDir, "sqlite3.h").readText())

        // Second run with an invalid URL must succeed via verified cache without re-downloading.
        val (rc2, out2) = runFetch("file:///nonexistent.zip", zipSha, cSha, hSha, outDir)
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
        val (rcZip, outZip) = runFetch(zip.toURI().toString(), wrongSha, cSha, hSha, badZipDir)
        assertNotEquals("Expected non-zero exit on zip SHA-256 mismatch", 0, rcZip)
        assertTrue(outZip.contains("SHA-256 mismatch"))
        assertFalse(File(badZipDir, "sqlite3.c").exists())
        assertFalse(File(badZipDir, "sqlite3.h").exists())

        val badMemberDir = tempFolder.newFolder("vendor-bad-member")
        val (rcMember, outMember) = runFetch(zip.toURI().toString(), zipSha, wrongSha, hSha, badMemberDir)
        assertNotEquals("Expected non-zero exit on sqlite3.c SHA-256 mismatch", 0, rcMember)
        assertTrue(outMember.contains("SHA-256 mismatch"))
        assertFalse(File(badMemberDir, "sqlite3.c").exists())
        assertFalse(File(badMemberDir, "sqlite3.h").exists())
    }
}
