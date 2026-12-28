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

    private fun repoScriptFile(): File {
        val script = File(androidRoot(), "scripts/fetch-sqlite.sh")
        assertTrue("Expected fetch-sqlite.sh at $script", script.isFile)
        return script
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun makeZip(cContent: ByteArray, hContent: ByteArray): File {
        val zip = tempFolder.newFile("synthetic-sqlite-${System.nanoTime()}.zip")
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

    private data class TempRepo(val root: File, val script: File, val vendorDir: File)

    /**
     * Copies fetch-sqlite.sh into a temporary repo layout and patches ONLY the pinned
     * URL and SHA-256 constants in that copy, exercising the script's real default output path.
     */
    private fun copyScriptIntoTempRepo(
        name: String,
        url: String,
        zipSha: String,
        cSha: String,
        hSha: String
    ): TempRepo {
        val root = tempFolder.newFolder(name)
        val scriptsDir = File(root, "android/scripts").apply { mkdirs() }
        val scriptCopy = File(scriptsDir, "fetch-sqlite.sh")
        var text = repoScriptFile().readText()
        text = replaceConst(text, "SQLITE_URL", url)
        text = replaceConst(text, "SQLITE_ZIP_SHA256", zipSha)
        text = replaceConst(text, "SQLITE_C_SHA256", cSha)
        text = replaceConst(text, "SQLITE_H_SHA256", hSha)
        scriptCopy.writeText(text)
        scriptCopy.setExecutable(true)
        val vendorDir = File(root, "ios/RingKit/Sources/CSQLiteAndroid/vendor")
        return TempRepo(root, scriptCopy, vendorDir)
    }

    private fun replaceConst(script: String, name: String, value: String): String {
        val regex = Regex("""^$name=".*"$""", RegexOption.MULTILINE)
        assertTrue("Expected constant $name in fetch-sqlite.sh", regex.containsMatchIn(script))
        return regex.replaceFirst(script, Regex.escapeReplacement("""$name="$value""""))
    }

    private fun runScript(script: File, extraEnv: Map<String, String> = emptyMap()): Pair<Int, String> {
        val pb = ProcessBuilder("bash", script.absolutePath)
        pb.environment().putAll(extraEnv)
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

        val zipSha = sha256Hex(zip.readBytes())
        val cSha = sha256Hex(cBytes)
        val hSha = sha256Hex(hBytes)

        val repo = copyScriptIntoTempRepo("repo-ok", zip.toURI().toString(), zipSha, cSha, hSha)
        val (rc1, out1) = runScript(repo.script)
        assertEquals("Expected fetch-sqlite.sh to succeed: $out1", 0, rc1)
        assertEquals(cBytes.decodeToString(), File(repo.vendorDir, "sqlite3.c").readText())
        assertEquals(hBytes.decodeToString(), File(repo.vendorDir, "sqlite3.h").readText())

        // Re-running the same repo with an unreachable URL must succeed via verified cache.
        repo.script.writeText(replaceConst(repo.script.readText(), "SQLITE_URL", "file:///nonexistent.zip"))
        val (rc2, out2) = runScript(repo.script)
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

        val badZipRepo = copyScriptIntoTempRepo("repo-bad-zip", zip.toURI().toString(), wrongSha, cSha, hSha)
        val (rcZip, outZip) = runScript(badZipRepo.script)
        assertNotEquals("Expected non-zero exit on zip SHA-256 mismatch", 0, rcZip)
        assertTrue(outZip.contains("SHA-256 mismatch"))
        assertFalse(File(badZipRepo.vendorDir, "sqlite3.c").exists())
        assertFalse(File(badZipRepo.vendorDir, "sqlite3.h").exists())

        val badMemberRepo = copyScriptIntoTempRepo("repo-bad-member", zip.toURI().toString(), zipSha, wrongSha, hSha)
        val (rcMember, outMember) = runScript(badMemberRepo.script)
        assertNotEquals("Expected non-zero exit on sqlite3.c SHA-256 mismatch", 0, rcMember)
        assertTrue(outMember.contains("SHA-256 mismatch"))
        assertFalse(File(badMemberRepo.vendorDir, "sqlite3.c").exists())
        assertFalse(File(badMemberRepo.vendorDir, "sqlite3.h").exists())

        val badHeaderRepo = copyScriptIntoTempRepo("repo-bad-header", zip.toURI().toString(), zipSha, cSha, wrongSha)
        val (rcHeader, outHeader) = runScript(badHeaderRepo.script)
        assertNotEquals("Expected non-zero exit on sqlite3.h SHA-256 mismatch", 0, rcHeader)
        assertTrue("Expected sqlite3.h SHA-256 mismatch message: $outHeader", outHeader.contains("SHA-256 mismatch"))
        assertTrue("Expected sqlite3.h label in error: $outHeader", outHeader.contains("sqlite3.h"))
        assertFalse(File(badHeaderRepo.vendorDir, "sqlite3.c").exists())
        assertFalse(File(badHeaderRepo.vendorDir, "sqlite3.h").exists())
    }

    @Test
    fun refusesDirectoryAtTargetFilePath() {
        val cBytes = "/* synthetic sqlite3.c */\n".toByteArray()
        val hBytes = "/* synthetic sqlite3.h */\n".toByteArray()
        val zip = makeZip(cBytes, hBytes)
        val zipSha = sha256Hex(zip.readBytes())
        val cSha = sha256Hex(cBytes)
        val hSha = sha256Hex(hBytes)

        for (blockedName in listOf("sqlite3.c", "sqlite3.h")) {
            val repo = copyScriptIntoTempRepo("repo-dir-$blockedName", zip.toURI().toString(), zipSha, cSha, hSha)
            val blockingDir = File(repo.vendorDir, blockedName).apply { mkdirs() }
            val (rc, out) = runScript(repo.script)
            assertNotEquals("Expected non-zero exit when $blockedName is a directory: $out", 0, rc)
            assertTrue("Expected directory refusal message: $out", out.contains("is a directory"))
            assertTrue("Blocking directory must remain a directory", blockingDir.isDirectory)
            assertEquals("Nothing may be moved inside the blocking directory", emptyList<String>(), blockingDir.list()?.toList() ?: emptyList<String>())
        }
    }

    @Test
    fun ignoresEnvironmentOverridesAndRejectsTamperedVendorFiles() {
        // Real checked-in script must not accept any RAAVU_SQLITE_* environment overrides.
        val checkedInText = repoScriptFile().readText()
        assertFalse(
            "fetch-sqlite.sh must not read RAAVU_SQLITE_* environment variables",
            checkedInText.contains("RAAVU_SQLITE_")
        )

        val goodC = "/* good sqlite3.c */\n".toByteArray()
        val goodH = "/* good sqlite3.h */\n".toByteArray()
        val goodZip = makeZip(goodC, goodH)
        val goodZipSha = sha256Hex(goodZip.readBytes())
        val goodCSha = sha256Hex(goodC)
        val goodHSha = sha256Hex(goodH)

        // Stage a separate directory holding valid files and a tampered 4-byte file at the real vendor path.
        val alternateDir = tempFolder.newFolder("alt-vendor")
        File(alternateDir, "sqlite3.c").writeBytes(goodC)
        File(alternateDir, "sqlite3.h").writeBytes(goodH)

        val repo = copyScriptIntoTempRepo(
            "repo-tampered",
            "file:///nonexistent.zip",
            goodZipSha,
            goodCSha,
            goodHSha
        )
        repo.vendorDir.mkdirs()
        File(repo.vendorDir, "sqlite3.c").writeBytes("BAD!".toByteArray())
        File(repo.vendorDir, "sqlite3.h").writeBytes("BAD!".toByteArray())

        val tamperedSha = sha256Hex("BAD!".toByteArray())
        val (rc, out) = runScript(
            repo.script,
            mapOf(
                "RAAVU_SQLITE_URL" to goodZip.toURI().toString(),
                "RAAVU_SQLITE_ZIP_SHA256" to goodZipSha,
                "RAAVU_SQLITE_C_SHA256" to tamperedSha,
                "RAAVU_SQLITE_H_SHA256" to tamperedSha,
                "RAAVU_SQLITE_OUT_DIR" to alternateDir.absolutePath
            )
        )
        assertNotEquals("Script must ignore env overrides and reject tampered real vendor files: $out", 0, rc)
        assertTrue(
            "Expected tampered real vendor file to fail pinned SHA-256 verification: $out",
            out.contains("did not match pinned SHA-256")
        )
    }

    @Test
    fun failedMoveLeavesNoTmpFilesAndTermSignalExitsCleanly() {
        val cBytes = "/* synthetic sqlite3.c */\n".toByteArray()
        val hBytes = "/* synthetic sqlite3.h */\n".toByteArray()
        val zip = makeZip(cBytes, hBytes)
        val zipSha = sha256Hex(zip.readBytes())
        val cSha = sha256Hex(cBytes)
        val hSha = sha256Hex(hBytes)

        // 1. Failed mv must clean up both sqlite3.c.tmp.<pid> and sqlite3.h.tmp.<pid>.
        val mvFailRepo = copyScriptIntoTempRepo("repo-mv-fail", zip.toURI().toString(), zipSha, cSha, hSha)
        val fakeBinMv = tempFolder.newFolder("fake-bin-mv-sqlite")
        File(fakeBinMv, "mv").apply {
            writeText("#!/usr/bin/env bash\nexit 1\n")
            setExecutable(true)
        }
        val (rcMv, _) = runScript(
            mvFailRepo.script,
            mapOf("PATH" to "${fakeBinMv.absolutePath}:${System.getenv("PATH") ?: "/usr/bin:/bin"}")
        )
        assertNotEquals("Expected non-zero exit when mv fails", 0, rcMv)
        val leftoverTmp = mvFailRepo.vendorDir.listFiles()?.map { it.name } ?: emptyList()
        assertEquals("Failed mv must leave no .tmp files behind: $leftoverTmp", emptyList<String>(), leftoverTmp)

        // 2. SIGTERM during cp must end the script immediately (exit 143) without installing files or leaving .tmp files.
        val termRepo = copyScriptIntoTempRepo("repo-term-sqlite", zip.toURI().toString(), zipSha, cSha, hSha)
        val fakeBinTerm = tempFolder.newFolder("fake-bin-term-sqlite")
        File(fakeBinTerm, "cp").apply {
            writeText("#!/usr/bin/env bash\n/bin/cp \"$@\"\nkill -TERM ${'$'}PPID\nsleep 0.2\nexit 0\n")
            setExecutable(true)
        }
        val (rcTerm, _) = runScript(
            termRepo.script,
            mapOf("PATH" to "${fakeBinTerm.absolutePath}:${System.getenv("PATH") ?: "/usr/bin:/bin"}")
        )
        assertEquals("Expected fetch-sqlite.sh to exit 143 on SIGTERM", 143, rcTerm)
        assertFalse(File(termRepo.vendorDir, "sqlite3.c").exists())
        assertFalse(File(termRepo.vendorDir, "sqlite3.h").exists())
        val termLeftovers = termRepo.vendorDir.listFiles()?.map { it.name } ?: emptyList()
        assertEquals("SIGTERM must leave no .tmp files behind: $termLeftovers", emptyList<String>(), termLeftovers)
    }
}
