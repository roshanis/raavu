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

    private fun scriptFile(): File {
        val script = File(androidRoot(), "scripts/fetch-gradle-wrapper.sh")
        assertTrue("Expected fetch-gradle-wrapper.sh at $script", script.isFile)
        return script
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun runFetch(envOverrides: Map<String, String>): Pair<Int, String> {
        val pb = ProcessBuilder("bash", scriptFile().absolutePath)
        pb.environment().apply {
            remove("RAAVU_GRADLE_WRAPPER_URL")
            remove("RAAVU_GRADLE_WRAPPER_SHA256")
            remove("RAAVU_GRADLE_WRAPPER_OUT_PATH")
            putAll(envOverrides)
        }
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
        val outPath = File(tempFolder.newFolder("wrapper-ok"), "gradle-wrapper.jar")

        val (rc1, out1) = runFetch(
            mapOf(
                "RAAVU_GRADLE_WRAPPER_URL" to sourceJar.toURI().toString(),
                "RAAVU_GRADLE_WRAPPER_SHA256" to expectedSha,
                "RAAVU_GRADLE_WRAPPER_OUT_PATH" to outPath.absolutePath
            )
        )
        assertEquals("Expected fetch-gradle-wrapper.sh to succeed: $out1", 0, rc1)
        assertTrue(outPath.isFile)
        assertEquals(content.decodeToString(), outPath.readText())

        // Second run with unreachable URL must succeed via verified fast path.
        val (rc2, out2) = runFetch(
            mapOf(
                "RAAVU_GRADLE_WRAPPER_URL" to "file:///nonexistent.jar",
                "RAAVU_GRADLE_WRAPPER_SHA256" to expectedSha,
                "RAAVU_GRADLE_WRAPPER_OUT_PATH" to outPath.absolutePath
            )
        )
        assertEquals("Expected verified fast path to succeed: $out2", 0, rc2)
        assertTrue(out2.contains("already verified"))
    }

    @Test
    fun failsLoudlyAndWritesNothingOnChecksumMismatch() {
        val sourceJar = tempFolder.newFile("synthetic-bad.jar")
        sourceJar.writeBytes("tampered-bytes".toByteArray())
        val outPath = File(tempFolder.newFolder("wrapper-bad"), "gradle-wrapper.jar")

        val (rc, out) = runFetch(
            mapOf(
                "RAAVU_GRADLE_WRAPPER_URL" to sourceJar.toURI().toString(),
                "RAAVU_GRADLE_WRAPPER_SHA256" to "0".repeat(64),
                "RAAVU_GRADLE_WRAPPER_OUT_PATH" to outPath.absolutePath
            )
        )
        assertNotEquals("Expected non-zero exit on checksum mismatch", 0, rc)
        assertTrue(out.contains("SHA-256 mismatch"))
        assertFalse(outPath.exists())
    }

    @Test
    fun refusesOverridesWithoutNonDefaultOutPath() {
        val (rcMissing, outMissing) = runFetch(
            mapOf("RAAVU_GRADLE_WRAPPER_SHA256" to "0".repeat(64))
        )
        assertNotEquals("Expected override without RAAVU_GRADLE_WRAPPER_OUT_PATH to fail", 0, rcMissing)
        assertTrue(outMissing.contains("require RAAVU_GRADLE_WRAPPER_OUT_PATH"))

        val defaultJar = File(androidRoot(), "gradle/wrapper/gradle-wrapper.jar")
        val (rcDefault, outDefault) = runFetch(
            mapOf(
                "RAAVU_GRADLE_WRAPPER_URL" to "file:///tmp/fake.jar",
                "RAAVU_GRADLE_WRAPPER_OUT_PATH" to defaultJar.absolutePath
            )
        )
        assertNotEquals("Expected override targeting default wrapper path to fail", 0, rcDefault)
        assertTrue(outDefault.contains("cannot target the default wrapper path"))
    }
}
