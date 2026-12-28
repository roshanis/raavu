package local.example.raavu

import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.system.Os
import android.widget.TextView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.NativeEngineClient
import local.example.raavu.engine.probeRuntime
import local.example.raavu.engine.seedSampleDatabase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class EngineEmulatorTest {
    companion object {
        // Exact Sleep, Readiness, and Activity scores computed on the Mac by RaavuEngine
        // (and verified against reference/build_dashboard.py) for SampleDatabase ("2026-11-16").
        private const val EXPECTED_DAY = "2026-11-16"
        private const val EXPECTED_SLEEP = 97
        private const val EXPECTED_READINESS = 99
        private const val EXPECTED_ACTIVITY = 92

        // Explicit allowlist of permissions the app may request in Part 2 (Android 12+ BLE only).
        private val ALLOWED_PERMISSIONS: Set<String> = setOf(
            android.Manifest.permission.BLUETOOTH_SCAN,
            android.Manifest.permission.BLUETOOTH_CONNECT
        )
    }

    @Test
    fun displayedScoresMatchMacEngineExactly() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            // Capture the latch on the main thread, then wait on the instrumentation thread so
            // MainActivity's runOnUiThread completion block is never blocked by our wait.
            var latch: CountDownLatch? = null
            scenario.onActivity { activity ->
                latch = activity.loadLatch
            }
            assertNotNull("Expected MainActivity loadLatch", latch)
            assertTrue(
                "MainActivity did not finish loading scores within 15s",
                latch!!.await(15, TimeUnit.SECONDS)
            )

            scenario.onActivity { activity ->
                assertNull("Unexpected engine error: ${activity.lastError}", activity.lastError)
                val scores = activity.lastScores
                assertNotNull("Expected non-null DayScores", scores)
                scores!!

                assertEquals(EXPECTED_DAY, scores.day)
                assertTrue(scores.hasData)
                assertFalse(scores.calibrating)
                assertEquals(EXPECTED_SLEEP, scores.sleep)
                assertEquals(EXPECTED_READINESS, scores.readiness)
                assertEquals(EXPECTED_ACTIVITY, scores.activity)
                assertTrue(
                    "Expected bundled SQLite 3.55.x, got ${scores.sqliteVersion}",
                    scores.sqliteVersion.startsWith("3.55.")
                )

                assertEquals(EXPECTED_DAY, activity.findViewById<TextView>(R.id.day_label).text.toString())
                assertEquals(EXPECTED_SLEEP.toString(), activity.findViewById<TextView>(R.id.sleep_score).text.toString())
                assertEquals(EXPECTED_READINESS.toString(), activity.findViewById<TextView>(R.id.readiness_score).text.toString())
                assertEquals(EXPECTED_ACTIVITY.toString(), activity.findViewById<TextView>(R.id.activity_score).text.toString())

                // Verify UTF-16 JNI preserves non-breaking spaces from RingDiaryCore.Wording.spacedDurations.
                val sleepInsight = activity.findViewById<TextView>(R.id.sleep_insight).text.toString()
                assertTrue(
                    "Expected spaced duration in sleep insight: $sleepInsight",
                    sleepInsight.contains("6\u00A0h\u00A050\u00A0m")
                )
                assertTrue("Expected loadDurationMs >= 0", activity.loadDurationMs >= 0L)
            }
        }
    }

    @Test
    fun bridgeReturnsStructuredErrorsWithoutCrashing() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val client = NativeEngineClient()

        val emptyPath = client.dayScores("   ", EXPECTED_DAY, "America/Chicago")
        assertTrue(emptyPath is EngineResult.Failure)
        assertEquals("invalid_path", (emptyPath as EngineResult.Failure).error.code)

        val samplePath = context.filesDir.resolve("sample-check.db").absolutePath
        val badDay = client.dayScores(samplePath, "not-a-date", "America/Chicago")
        assertTrue(badDay is EngineResult.Failure)
        assertEquals("invalid_day", (badDay as EngineResult.Failure).error.code)

        val badZone = client.dayScores(samplePath, "", "Mars/Olympus")
        assertTrue(badZone is EngineResult.Failure)
        assertEquals("invalid_timezone", (badZone as EngineResult.Failure).error.code)

        val emptyZone = client.dayScores(samplePath, "", "")
        assertTrue(emptyZone is EngineResult.Failure)
        assertEquals("invalid_timezone", (emptyZone as EngineResult.Failure).error.code)

        val emptyZoneExplicitDay = client.dayScores(samplePath, EXPECTED_DAY, "")
        assertTrue(emptyZoneExplicitDay is EngineResult.Failure)
        assertEquals("invalid_timezone", (emptyZoneExplicitDay as EngineResult.Failure).error.code)

        // Embedded NUL in dbPath must fail with invalid_path without modifying any existing file at the prefix.
        val sentinelFile = File(context.filesDir, "sample-nul-sentinel.db")
        sentinelFile.writeText("keep-me")
        try {
            val nulScores = client.dayScores("${sentinelFile.absolutePath}\u0000ignored", EXPECTED_DAY, "America/Chicago")
            assertTrue(nulScores is EngineResult.Failure)
            assertEquals("invalid_path", (nulScores as EngineResult.Failure).error.code)

            val nulSeed = client.seedSampleDatabase("${sentinelFile.absolutePath}\u0000ignored", EXPECTED_DAY)
            assertTrue(nulSeed is EngineResult.Failure)
            assertEquals("invalid_path", (nulSeed as EngineResult.Failure).error.code)
            assertEquals("keep-me", sentinelFile.readText())
        } finally {
            sentinelFile.delete()
        }

        val validZoneToday = client.dayScores(samplePath, "", "Asia/Kolkata")
        assertTrue("Expected valid IANA timeZoneId to succeed: $validZoneToday", validZoneToday is EngineResult.Success)

        val fixedPlusOffsetToday = client.dayScores(samplePath, "", "GMT+05:30")
        assertTrue("Expected fixed GMT+05:30 timeZoneId to succeed: $fixedPlusOffsetToday", fixedPlusOffsetToday is EngineResult.Success)

        val fixedMinusOffsetToday = client.dayScores(samplePath, "", "GMT-06:00")
        assertTrue("Expected fixed GMT-06:00 timeZoneId to succeed: $fixedMinusOffsetToday", fixedMinusOffsetToday is EngineResult.Success)

        val dirAsDb = client.dayScores(context.filesDir.absolutePath, EXPECTED_DAY, "America/Chicago")
        assertTrue(dirAsDb is EngineResult.Failure)
        assertEquals("database_error", (dirAsDb as EngineResult.Failure).error.code)

        val unsafeSeed = client.seedSampleDatabase(context.filesDir.resolve("ring.db").absolutePath, EXPECTED_DAY)
        assertTrue(unsafeSeed is EngineResult.Failure)
        assertEquals("unsafe_sample_name", (unsafeSeed as EngineResult.Failure).error.code)
    }

    @Test
    fun runtimeProbeChecksTimeZoneFilesDefaultsAndBackgroundWork() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val client = NativeEngineClient()

        val priorTmpDir = Os.getenv("TMPDIR")
        try {
            // When TMPDIR already holds a different path and overwrite=false, configureTempDirectory must fail.
            Os.setenv("TMPDIR", "/nonexistent/raavu-other-tmpdir", true)
            val conflictErr = NativeEngine.configureTempDirectory(context.cacheDir, overwrite = false)
            assertNotNull("Expected configureTempDirectory(overwrite=false) to fail when TMPDIR differs", conflictErr)
            assertEquals("temp_dir_failed", conflictErr!!.code)

            val tempErr = NativeEngine.configureTempDirectory(context.cacheDir, overwrite = true)
            assertNull("Expected configureTempDirectory(overwrite=true) to succeed for cacheDir: $tempErr", tempErr)
            assertEquals(context.cacheDir.absolutePath, Os.getenv("TMPDIR"))
        } finally {
            if (priorTmpDir == null) {
                Os.unsetenv("TMPDIR")
            } else {
                Os.setenv("TMPDIR", priorTmpDir, true)
            }
        }
        val resetErr = NativeEngine.configureTempDirectory(context.cacheDir, overwrite = true)
        assertNull("Expected configureTempDirectory to succeed for cacheDir: $resetErr", resetErr)

        val missingDirErr = NativeEngine.configureTempDirectory(File(context.cacheDir, "nonexistent-tmp-dir"))
        assertNotNull("Expected configureTempDirectory to report error for missing directory", missingDirErr)
        assertEquals("temp_dir_failed", missingDirErr!!.code)

        val first = client.probeRuntime(context.filesDir.absolutePath)
        assertTrue("Runtime probe failed: $first", first is EngineResult.Success)
        val probe = (first as EngineResult.Success).data
        assertTrue(
            "Expected bundled SQLite 3.55.x, got ${probe.sqliteVersion}",
            probe.sqliteVersion.startsWith("3.55.")
        )
        assertTrue("Expected non-empty timeZoneIdentifier", probe.timeZoneIdentifier.isNotBlank())
        assertTrue("Expected temporaryDirectoryWritable after setting TMPDIR", probe.temporaryDirectoryWritable)
        assertTrue("Expected storageDirectoryWritable", probe.storageDirectoryWritable)
        assertTrue("Expected userDefaultsRoundTrip", probe.userDefaultsRoundTrip)
        assertTrue("Expected backgroundTaskCompleted", probe.backgroundTaskCompleted)
        assertTrue("Expected backgroundRanOffCallerThread", probe.backgroundRanOffCallerThread)
        assertTrue("Expected swiftConcurrencyActorCompleted", probe.swiftConcurrencyActorCompleted)
        assertTrue("Expected swiftConcurrencyRanOffCallerThread", probe.swiftConcurrencyRanOffCallerThread)

        val second = client.probeRuntime(context.filesDir.absolutePath)
        assertTrue(second is EngineResult.Success)
        assertTrue((second as EngineResult.Success).data.userDefaultsSawPriorSentinel)
    }

    @Test
    fun installedAppRequestsOnlyAllowedPermissionsAndDisablesBackup() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val pkgInfo = context.packageManager.getPackageInfo(
            context.packageName,
            PackageManager.GET_PERMISSIONS
        )
        val requested = pkgInfo.requestedPermissions?.toSet() ?: emptySet()
        val unexpected = requested - ALLOWED_PERMISSIONS
        assertEquals(
            "Installed app requested unapproved permission(s): $unexpected (allowed: $ALLOWED_PERMISSIONS)",
            emptySet<String>(),
            unexpected
        )
        assertEquals(
            "allowBackup must be disabled",
            0,
            context.applicationInfo.flags and ApplicationInfo.FLAG_ALLOW_BACKUP
        )
    }

    @Test
    fun startScreenOverwritesExistingTmpDirAndLoadsScores() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val priorTmpDir = Os.getenv("TMPDIR")
        try {
            // Even when TMPDIR already points elsewhere, MainActivity configures it with
            // overwrite=true so a pre-existing system TMPDIR never breaks app launch.
            Os.setenv("TMPDIR", "/nonexistent/raavu-preexisting-tmpdir", true)

            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                var latch: CountDownLatch? = null
                scenario.onActivity { activity ->
                    latch = activity.loadLatch
                }
                assertNotNull("Expected MainActivity loadLatch", latch)
                assertTrue(
                    "MainActivity did not finish loading scores within 15s",
                    latch!!.await(15, TimeUnit.SECONDS)
                )

                scenario.onActivity { activity ->
                    assertNull("Unexpected engine error after overwriting TMPDIR: ${activity.lastError}", activity.lastError)
                    assertEquals(context.cacheDir.absolutePath, Os.getenv("TMPDIR"))
                    val scores = activity.lastScores
                    assertNotNull("Expected DayScores after overwriting TMPDIR", scores)
                    assertEquals(EXPECTED_SLEEP, scores!!.sleep)
                    assertEquals(EXPECTED_READINESS, scores.readiness)
                    assertEquals(EXPECTED_ACTIVITY, scores.activity)
                }
            }
        } finally {
            if (priorTmpDir == null) {
                Os.unsetenv("TMPDIR")
            } else {
                Os.setenv("TMPDIR", priorTmpDir, true)
            }
        }
    }
}
