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

class FetchGradleWrapperScriptTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun androidRoot(): File {
        val srcProp = System.getProperty("raavu.appSrcDir")
        val appDir = if (!srcProp.isNullOrBlank()) checkNotNull(File(srcProp).parentFile) else File(".").canonicalFile
        return checkNotNull(appDir.parentFile)
    }

    private fun repoScriptFile(): File {
        val script = File(androidRoot(), "scripts/fetch-gradle-wrapper.sh")
        assertTrue("Expected fetch-gradle-wrapper.sh at $script", script.isFile)
        return script
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private data class TempAndroidTree(val androidDir: File, val script: File, val wrapperJar: File)

    /**
     * Copies fetch-gradle-wrapper.sh into a temporary android/ directory and patches ONLY
     * WRAPPER_URL and WRAPPER_SHA256 in that copy, exercising the script's real default output path.
     */
    private fun copyScriptIntoTempTree(name: String, url: String, sha256: String): TempAndroidTree {
        val androidDir = tempFolder.newFolder(name)
        val scriptsDir = File(androidDir, "scripts").apply { mkdirs() }
        val scriptCopy = File(scriptsDir, "fetch-gradle-wrapper.sh")
        var text = repoScriptFile().readText()
        text = replaceConst(text, "WRAPPER_URL", url)
        text = replaceConst(text, "WRAPPER_SHA256", sha256)
        scriptCopy.writeText(text)
        scriptCopy.setExecutable(true)
        val wrapperJar = File(androidDir, "gradle/wrapper/gradle-wrapper.jar")
        return TempAndroidTree(androidDir, scriptCopy, wrapperJar)
    }

    private fun replaceConst(script: String, name: String, value: String): String {
        val regex = Regex("""^$name=".*"$""", RegexOption.MULTILINE)
        assertTrue("Expected constant $name in fetch-gradle-wrapper.sh", regex.containsMatchIn(script))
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
    fun verifiesChecksumInstallsJarAndIsIdempotent() {
        val sourceJar = tempFolder.newFile("synthetic-wrapper.jar")
        val content = "synthetic-gradle-wrapper-jar-bytes".toByteArray()
        sourceJar.writeBytes(content)
        val expectedSha = sha256Hex(content)

        val tree = copyScriptIntoTempTree("android-ok", sourceJar.toURI().toString(), expectedSha)
        val (rc1, out1) = runScript(tree.script)
        assertEquals("Expected fetch-gradle-wrapper.sh to succeed: $out1", 0, rc1)
        assertTrue(tree.wrapperJar.isFile)
        assertEquals(content.decodeToString(), tree.wrapperJar.readText())

        // Re-running with unreachable URL must succeed via verified fast path.
        tree.script.writeText(replaceConst(tree.script.readText(), "WRAPPER_URL", "file:///nonexistent.jar"))
        val (rc2, out2) = runScript(tree.script)
        assertEquals("Expected verified fast path to succeed: $out2", 0, rc2)
        assertTrue(out2.contains("already verified"))
    }

    @Test
    fun failsLoudlyAndWritesNothingOnChecksumMismatch() {
        val sourceJar = tempFolder.newFile("synthetic-bad.jar")
        sourceJar.writeBytes("tampered-bytes".toByteArray())

        val tree = copyScriptIntoTempTree("android-bad", sourceJar.toURI().toString(), "0".repeat(64))
        val (rc, out) = runScript(tree.script)
        assertNotEquals("Expected non-zero exit on checksum mismatch", 0, rc)
        assertTrue(out.contains("SHA-256 mismatch"))
        assertFalse(tree.wrapperJar.exists())
    }

    @Test
    fun refusesDirectoryAtTargetWrapperPath() {
        val sourceJar = tempFolder.newFile("synthetic-dir-test.jar")
        val content = "synthetic-gradle-wrapper-jar-bytes".toByteArray()
        sourceJar.writeBytes(content)
        val expectedSha = sha256Hex(content)

        val tree = copyScriptIntoTempTree("android-dir-target", sourceJar.toURI().toString(), expectedSha)
        assertTrue(tree.wrapperJar.mkdirs())

        val (rc, out) = runScript(tree.script)
        assertNotEquals("Expected non-zero exit when gradle-wrapper.jar path is a directory: $out", 0, rc)
        assertTrue("Expected directory refusal message: $out", out.contains("is a directory"))
        assertTrue("Blocking directory must remain a directory", tree.wrapperJar.isDirectory)
        assertEquals(
            "Nothing may be moved inside the blocking directory",
            emptyList<String>(),
            tree.wrapperJar.list()?.toList() ?: emptyList<String>()
        )
    }

    @Test
    fun ignoresEnvironmentOverridesAndRejectsTamperedWrapperJar() {
        val checkedInText = repoScriptFile().readText()
        assertFalse(
            "fetch-gradle-wrapper.sh must not read RAAVU_GRADLE_WRAPPER_* environment variables",
            checkedInText.contains("RAAVU_GRADLE_WRAPPER_")
        )

        val goodBytes = "good-wrapper-jar".toByteArray()
        val goodJar = tempFolder.newFile("good-wrapper.jar").apply { writeBytes(goodBytes) }
        val goodSha = sha256Hex(goodBytes)

        val tree = copyScriptIntoTempTree("android-tampered", "file:///nonexistent.jar", goodSha)
        checkNotNull(tree.wrapperJar.parentFile).mkdirs()
        tree.wrapperJar.writeBytes("BAD!".toByteArray())
        val tamperedSha = sha256Hex("BAD!".toByteArray())

        // Both a direct alternate path and a dot-dot traversal back to gradle-wrapper.jar must be ignored.
        val traversalPath = File(tree.androidDir, "gradle/wrapper/x/../gradle-wrapper.jar").path
        for (envOutPath in listOf(goodJar.absolutePath, traversalPath)) {
            val (rc, out) = runScript(
                tree.script,
                mapOf(
                    "RAAVU_GRADLE_WRAPPER_URL" to goodJar.toURI().toString(),
                    "RAAVU_GRADLE_WRAPPER_SHA256" to tamperedSha,
                    "RAAVU_GRADLE_WRAPPER_OUT_PATH" to envOutPath
                )
            )
            assertNotEquals("Script must ignore env overrides ($envOutPath): $out", 0, rc)
            assertTrue(
                "Expected tampered wrapper jar at real path to fail verification: $out",
                out.contains("did not match pinned SHA-256")
            )
        }
    }

    @Test
    fun windowsWrapperChecksPinnedGradleWrapperSha256() {
        val scriptText = repoScriptFile().readText()
        val pinnedShaMatch = Regex("""^WRAPPER_SHA256="([0-9a-f]{64})"$""", RegexOption.MULTILINE)
            .find(scriptText)
        assertTrue("Expected pinned 64-hex WRAPPER_SHA256 in fetch-gradle-wrapper.sh", pinnedShaMatch != null)
        val pinnedSha = pinnedShaMatch!!.groupValues[1]

        val gradlewBat = File(androidRoot(), "gradlew.bat")
        assertTrue("Expected gradlew.bat at $gradlewBat", gradlewBat.isFile)
        val batText = gradlewBat.readText()
        assertTrue(
            "gradlew.bat must pin the exact same WRAPPER_SHA256 ($pinnedSha) as fetch-gradle-wrapper.sh",
            batText.contains("EXPECTED_WRAPPER_SHA256=$pinnedSha")
        )
        assertTrue(
            "gradlew.bat must verify SHA-256 with Get-FileHash before launching java",
            batText.contains("Get-FileHash -Algorithm SHA256")
        )
        assertTrue(
            "gradlew.bat must fail closed when gradle-wrapper.jar is missing",
            batText.contains("if not exist \"%WRAPPER_JAR%\"")
        )
    }

    @Test
    fun failedMoveLeavesNoTmpFileAndTermSignalExitsCleanly() {
        val sourceJar = tempFolder.newFile("synthetic-trap.jar")
        val content = "synthetic-gradle-wrapper-jar-bytes".toByteArray()
        sourceJar.writeBytes(content)
        val expectedSha = sha256Hex(content)

        // 1. Failed mv must clean up gradle-wrapper.jar.tmp.<pid> via EXIT trap.
        val mvFailTree = copyScriptIntoTempTree("android-mv-fail", sourceJar.toURI().toString(), expectedSha)
        val fakeBinMv = tempFolder.newFolder("fake-bin-mv-gradle")
        File(fakeBinMv, "mv").apply {
            writeText("#!/usr/bin/env bash\nexit 1\n")
            setExecutable(true)
        }
        val (rcMv, _) = runScript(
            mvFailTree.script,
            mapOf("PATH" to "${fakeBinMv.absolutePath}:${System.getenv("PATH") ?: "/usr/bin:/bin"}")
        )
        assertNotEquals("Expected non-zero exit when mv fails", 0, rcMv)
        assertFalse(mvFailTree.wrapperJar.exists())
        val leftoverTmp = mvFailTree.wrapperJar.parentFile?.listFiles()?.map { it.name } ?: emptyList()
        assertEquals("Failed mv must leave no .tmp files behind: $leftoverTmp", emptyList<String>(), leftoverTmp)

        // 2. SIGTERM during cp must end the script immediately (exit 143) without running mv or leaving .tmp files.
        val termTree = copyScriptIntoTempTree("android-term-gradle", sourceJar.toURI().toString(), expectedSha)
        val fakeBinTerm = tempFolder.newFolder("fake-bin-term-gradle")
        File(fakeBinTerm, "cp").apply {
            writeText("#!/usr/bin/env bash\n/bin/cp \"$@\"\nkill -TERM ${'$'}PPID\nsleep 0.2\nexit 0\n")
            setExecutable(true)
        }
        val (rcTerm, _) = runScript(
            termTree.script,
            mapOf("PATH" to "${fakeBinTerm.absolutePath}:${System.getenv("PATH") ?: "/usr/bin:/bin"}")
        )
        assertEquals("Expected fetch-gradle-wrapper.sh to exit 143 on SIGTERM", 143, rcTerm)
        assertFalse("SIGTERM must stop script before mv installs gradle-wrapper.jar", termTree.wrapperJar.exists())
        val termLeftovers = termTree.wrapperJar.parentFile?.listFiles()?.map { it.name } ?: emptyList()
        assertEquals("SIGTERM must leave no .tmp files behind: $termLeftovers", emptyList<String>(), termLeftovers)
    }
}
