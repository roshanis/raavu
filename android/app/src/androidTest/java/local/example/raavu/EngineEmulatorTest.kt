package local.example.raavu

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Message
import android.os.Messenger
import android.system.Os
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToKey
import androidx.compose.ui.test.performTouchInput
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.PhoneIdentityStatus
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.EngineJsonParser
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.NativeEngineClient
import local.example.raavu.engine.ProcessRestartProbeService
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.engine.probeRuntime
import local.example.raavu.engine.resetPretendRing
import local.example.raavu.engine.seedSampleDatabase
import local.example.raavu.engine.setPretendRingMode
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

@RunWith(AndroidJUnit4::class)
class EngineEmulatorTest {
    companion object {
        // Exact Sleep, Readiness, and Activity scores computed on the Mac by RaavuEngine
        // (and verified against reference/build_dashboard.py) for SampleDatabase ("2026-11-16").
        private const val EXPECTED_DAY = "2026-11-16"
        private const val EXPECTED_SLEEP = 97
        private const val EXPECTED_READINESS = 99
        private const val EXPECTED_ACTIVITY = 92

        // Explicit allowlist of permissions the app may request: Android 12+ BLE + USE_BIOMETRIC
        // (normal permission required by platform BiometricPrompt for Restore / Delete all).
        private val ALLOWED_PERMISSIONS: Set<String> = setOf(
            android.Manifest.permission.BLUETOOTH_SCAN,
            android.Manifest.permission.BLUETOOTH_CONNECT,
            android.Manifest.permission.USE_BIOMETRIC
        )
    }

    @get:Rule
    val composeRule = createEmptyComposeRule()

    @Before
    fun cleanSyncStateBeforeEachTest() {
        TodayTestOverrides.reset()
        TodayTestOverrides.autoSampleEnabled = true
        runShellCommand("wm dismiss-keyguard")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupDefaultSyncFiles(context)
        awaitMinuteHeadroom()
    }

    /**
     * Avoids starting a test when fewer than [minSecondsLeft] seconds remain before Android's
     * wall-clock :00 minute boundary (or in the first 2 seconds while the :00 tick is settling).
     * Startup ticks are now guarded in `MainActivity.onClockOrZoneChanged`; keeping a clean minute
     * window avoids unsolicited post-startup `:00` reloads overlapping long multi-step UI checks.
     */
    private fun awaitMinuteHeadroom(minSecondsLeft: Int = 20) {
        val minRemainingMs = minSecondsLeft * 1000L
        val postTickSettleMs = 2_000L
        while (true) {
            val msInMinute = Math.floorMod(System.currentTimeMillis(), 60_000L)
            val remainingMs = 60_000L - msInMinute
            if (msInMinute >= postTickSettleMs && remainingMs >= minRemainingMs) {
                return
            }
            val waitMs = if (remainingMs < minRemainingMs) {
                remainingMs + postTickSettleMs
            } else {
                postTickSettleMs - msInMinute
            }
            Thread.sleep(waitMs.coerceIn(50L, 500L))
        }
    }

    @After
    fun resetOverridesAfterEachTest() {
        TodayTestOverrides.reset()
    }

    private fun cleanupDefaultSyncFiles(context: Context, markSetupComplete: Boolean = true) {
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        listOf(
            syncDb,
            File("${syncDb.absolutePath}-wal"),
            File("${syncDb.absolutePath}-shm"),
            File(context.filesDir, "raavu-sync-state.json"),
            File(context.filesDir, "raavu-settings.json"),
            File(context.filesDir, "raavu-settings.json.damaged"),
            File(context.filesDir, "raavu-privacy-on"),
            File(context.filesDir, "sleep-times.json"),
            File(context.filesDir, "score-revision.json")
        ).forEach { it.delete() }
        RaavuSyncHost.resetAndReconfigure(context)
        RaavuSyncHost.engineClient.setPretendRingMode(enabled = false, fastPace = false)
        RaavuSyncHost.engineClient.resetPretendRing()
        if (markSetupComplete) {
            RaavuSyncHost.engineClient.updateSettings(
                context.filesDir.absolutePath,
                """{"action":"finish_setup"}"""
            )
            RaavuSyncHost.engineClient.updateSettings(
                context.filesDir.absolutePath,
                """{"action":"note_features_seen"}"""
            )
        }
    }

    private fun waitForHostSyncStatus(
        timeoutMs: Long = 15_000L,
        predicate: (SyncStatus) -> Boolean
    ): SyncStatus {
        val deadline = System.currentTimeMillis() + timeoutMs
        var last: SyncStatus? = null
        while (System.currentTimeMillis() < deadline) {
            val hostStatus = RaavuSyncHost.latestStatus
            if (hostStatus != null) {
                last = hostStatus
                if (predicate(hostStatus)) {
                    return hostStatus
                }
            }
            Thread.sleep(30L)
        }
        throw AssertionError("Timed out after ${timeoutMs}ms waiting for RaavuSyncHost.latestStatus; last=$last")
    }

    private fun runShellCommand(command: String): String {
        val pfd = InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)
        return android.os.ParcelFileDescriptor.AutoCloseInputStream(pfd).bufferedReader().use { it.readText() }
    }

    private fun waitForSyncStatus(
        timeoutMs: Long = 15_000L,
        predicate: (SyncStatus) -> Boolean
    ): SyncStatus {
        val deadline = System.currentTimeMillis() + timeoutMs
        var last: SyncStatus? = null
        while (System.currentTimeMillis() < deadline) {
            val res = RaavuSyncHost.engineClient.syncStatus()
            if (res is EngineResult.Success) {
                last = res.data
                if (predicate(res.data)) {
                    return res.data
                }
            }
            Thread.sleep(30L)
        }
        throw AssertionError("Timed out after ${timeoutMs}ms waiting for SyncStatus; last=$last")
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

                val snapshot = activity.lastTodaySnapshot
                assertNotNull("Expected non-null TodayPageSnapshot", snapshot)
                assertEquals(EXPECTED_DAY, snapshot!!.selectedIso)
                val sleepInsight = snapshot.scoreCards["Sleep"]?.insight ?: ""
                assertTrue(
                    "Expected spaced duration in sleep insight: $sleepInsight",
                    sleepInsight.contains("6\u00A0h\u00A050\u00A0m")
                )
                assertTrue("Expected loadDurationMs >= 0", activity.loadDurationMs >= 0L)
            }

            // Verify Compose Today hero displays the exact Mac scores and UTF-16 non-breaking spaces.
            composeRule.waitUntil(timeoutMillis = 15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo()
                .assertTextContains(EXPECTED_READINESS.toString(), substring = true)
            composeRule.onNodeWithTag("hero_score_Sleep").performScrollTo()
                .assertTextContains(EXPECTED_SLEEP.toString(), substring = true)
            // On Today in the morning (before 21:00), Activity in the hero shows steps so far while
            // the Activity detail card carries the exact Activity score (92).
            composeRule.onNodeWithTag("hero_score_Activity").performScrollTo()
                .assertTextContains("steps so far", substring = true)

            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${EXPECTED_DAY}_Activity")
            composeRule.onNodeWithTag("today_slot_Activity").performClick()
            composeRule.waitUntil(timeoutMillis = 15_000L) {
                composeRule.onAllNodesWithTag("fold_less_Activity").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNode(
                hasText(EXPECTED_ACTIVITY.toString()) and hasAnyAncestor(hasTestTag("today_slot_Activity"))
            ).performScrollTo().assertIsDisplayed()

            // Unfold Sleep details and verify spaced duration (UTF-16 NBSP) renders visibly.
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${EXPECTED_DAY}_Sleep")
            composeRule.onNodeWithTag("today_slot_Sleep").performClick()
            composeRule.waitUntil(timeoutMillis = 15_000L) {
                composeRule.onAllNodesWithTag("fold_less_Sleep").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onAllNodesWithText("6\u00A0h\u00A050\u00A0m", substring = true)
                .onFirst()
                .performScrollTo()
                .assertIsDisplayed()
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
            "Expected exact Bluetooth permissions in installed app",
            ALLOWED_PERMISSIONS,
            requested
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

    @Test
    fun liveAndroidKeyStoreIdentityPersistsAndDerivesStablePhoneBoundUuid() {
        val first = AndroidKeyStoreIdentity()
        val status1 = first.status()
        assertTrue("Real AndroidKeyStore must be available on emulator: $status1", status1 is PhoneIdentityStatus.Available)
        val tag1 = (status1 as PhoneIdentityStatus.Available).bindingTag
        assertTrue("Expected non-blank binding tag", tag1.isNotBlank())

        val uuidUpper = first.peripheralIdForAddress("00:FF:00:FF:00:FF")
        val uuidLower = first.peripheralIdForAddress("00:ff:00:ff:00:ff")
        assertNotNull(uuidUpper)
        assertEquals(uuidUpper, uuidLower)
        val parsed = UUID.fromString(uuidUpper!!)
        assertEquals(5, parsed.version())
        assertEquals(2, parsed.variant())

        // Fresh instance reads the same non-exportable AndroidKeyStore key.
        val second = AndroidKeyStoreIdentity()
        val status2 = second.status() as PhoneIdentityStatus.Available
        assertEquals(tag1, status2.bindingTag)
        assertEquals(uuidUpper, second.peripheralIdForAddress("00:FF:00:FF:00:FF"))
        assertNotEquals(uuidUpper, second.peripheralIdForAddress("00:FF:00:FF:00:00"))
    }

    @Test
    fun pretendRingFullUiFlowCoversFailureDropRecoveryDoubleTapCancelConfirmScoresAndForget() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                var latch: CountDownLatch? = null
                scenario.onActivity { latch = it.loadLatch }
                assertTrue("MainActivity did not initialize in time", latch!!.await(15, TimeUnit.SECONDS))

                // Enable pretend ring (fast pace) cleanly through the Debug bridge.
                val pretendOn = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
                assertTrue("Failed to enable pretend ring mode: $pretendOn", pretendOn is EngineResult.Success)
                RaavuSyncHost.engineClient.resetPretendRing()

                // Open the Ring tab where Part 2's Search & Sync screen lives in Part 3a.
                composeRule.onNodeWithTag("tab_ring").performClick()
                composeRule.waitUntil(timeoutMillis = 5_000L) {
                    composeRule.onAllNodesWithTag("btn_search").fetchSemanticsNodes().isNotEmpty()
                }

                // 1. Tap Search for rings -> all 3 pretend candidates appear.
                composeRule.onNodeWithTag("btn_search").performScrollTo().performClick()
                val afterSearch = waitForHostSyncStatus { !it.isFinding && it.searched && it.candidates.size == 3 }
                assertEquals(3, afterSearch.candidates.size)
                assertTrue("Expected positive snapshot revision", afterSearch.revision > 0L)

                // Verify UI rendered all 3 candidate buttons.
                composeRule.waitUntil(timeoutMillis = 5_000L) {
                    afterSearch.candidates.all { c ->
                        composeRule.onAllNodesWithTag("ring_candidate_${c.peripheralId}").fetchSemanticsNodes().isNotEmpty()
                    }
                }

                // 2. Tap "R09 pretend (can't connect)" -> fails cleanly and keeps no ring pinned.
                val noAnswerId = afterSearch.candidates.first { it.displayName.contains("can't connect") }.peripheralId
                composeRule.onNodeWithTag("ring_candidate_$noAnswerId").performScrollTo().performClick()
                val afterNoAnswer = waitForSyncStatus {
                    !it.isFinding && !it.isSyncing && it.choiceMessage != null
                }
                assertFalse("Unreachable ring must NOT be pinned", afterNoAnswer.hasRing)
                assertNotNull(afterNoAnswer.choiceMessage)

                // 3. Tap "R09 pretend (stops once)" -> first sync drops halfway, ring stays saved,
                //    partial readings stay, and tapping Sync now recovers cleanly!
                val stopsOnceId = afterSearch.candidates.first { it.displayName.contains("stops once") }.peripheralId
                composeRule.onNodeWithTag("ring_candidate_$stopsOnceId").performScrollTo().performClick()
                val afterDrop = waitForSyncStatus(timeoutMs = 20_000L) {
                    !it.isFinding && !it.isSyncing && it.hasRing && it.syncProblemText != null
                }
                assertEquals("R09 pretend (stops once)", afterDrop.ringName)
                assertNotNull("Expected clear problem message after halfway drop", afterDrop.syncProblemText)

                // Second sync via UI Sync now button recovers and finishes cleanly.
                composeRule.onNodeWithTag("btn_sync").performScrollTo().performClick()
                val afterRecovery = waitForHostSyncStatus(timeoutMs = 20_000L) {
                    !it.isSyncing && it.syncProblemText == null && it.lastSync != null && it.hasData
                }
                assertTrue("Expected revision to rise past search snapshot", afterRecovery.revision > afterSearch.revision)
                assertTrue("Expected rows synced after recovery", (afterRecovery.lastSync?.rows ?: 0) > 0)
                assertNotNull("Expected battery percent from pretend ring", afterRecovery.lastSync?.battery)
                assertNotNull("Expected confirmed logging summary", afterRecovery.loggingSummary)

                // 4. Double-tap guard + Cancel mid-sync + Recovery:
                // Switch to usual pace briefly so the sync stays in flight long enough to test double-tap & cancel.
                RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = false)
                composeRule.onNodeWithTag("btn_sync").performScrollTo().performTouchInput {
                    click()
                    click()
                }
                val inFlight = waitForSyncStatus(timeoutMs = 10_000L) { it.isSyncing }
                assertTrue(inFlight.isSyncing)

                // Tap Cancel mid-sync.
                composeRule.onNodeWithTag("btn_cancel").performScrollTo().performClick()
                val afterCancel = waitForSyncStatus(timeoutMs = 10_000L) { !it.isSyncing }
                assertTrue("Readings must remain after cancelling sync", afterCancel.hasData)

                // Switch back to fast pace and verify leaving the screen (onStop) mid-sync lets
                // RaavuSyncHost finish cleanly and MainActivity picks up the result on return (onStart).
                RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
                composeRule.onNodeWithTag("btn_sync").performScrollTo().performClick()
                scenario.moveToState(Lifecycle.State.CREATED)
                val afterBackgroundSync = waitForSyncStatus(timeoutMs = 20_000L) {
                    !it.isSyncing && it.syncProblemText == null && it.lastSync != null
                }
                assertNull(afterBackgroundSync.syncProblemText)
                scenario.moveToState(Lifecycle.State.RESUMED)

                // 5. Switch to "R09 pretend (works)" via UI tap -> AlertDialog asks confirmation
                //    first, then clicking the dialog's positive button confirms and syncs!
                composeRule.onNodeWithTag("btn_search").performScrollTo().performClick()
                val secondSearch = waitForSyncStatus { !it.isFinding && it.searched && it.candidates.size == 3 }
                val worksId = secondSearch.candidates.first { it.displayName.contains("(works)") }.peripheralId

                composeRule.waitUntil(timeoutMillis = 5_000L) {
                    composeRule.onAllNodesWithTag("ring_candidate_$worksId").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("ring_candidate_$worksId").performScrollTo().performClick()

                val promptStatus = waitForHostSyncStatus { it.confirmingPeripheralId != null }
                assertNotNull(promptStatus.confirmTitle)
                assertNotNull(promptStatus.confirmMessage)
                assertNotNull(promptStatus.confirmActionLabel)

                // Wait for AlertDialog to appear, then leave and return (onStop -> onStart) with
                // the SAME snapshot revision and verify the "use this ring?" dialog comes back!
                composeRule.waitUntil(timeoutMillis = 5_000L) {
                    composeRule.onAllNodesWithTag("ring_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }

                scenario.moveToState(Lifecycle.State.CREATED)
                scenario.moveToState(Lifecycle.State.RESUMED)
                assertEquals(
                    "Snapshot revision should remain unchanged across onStop/onStart",
                    promptStatus.revision,
                    RaavuSyncHost.latestStatus?.revision
                )

                composeRule.waitUntil(timeoutMillis = 5_000L) {
                    composeRule.onAllNodesWithTag("ring_confirm_positive").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("ring_confirm_positive").performClick()

                val afterSwitch = waitForHostSyncStatus(timeoutMs = 20_000L) {
                    !it.isFinding && !it.isSyncing && it.ringName == "R09 pretend (works)" &&
                        it.lastSync != null && it.hasData
                }
                assertTrue("Expected revision to keep rising", afterSwitch.revision > afterRecovery.revision)
                assertNull(afterSwitch.syncProblemText)

                // Wait for MainActivity to reload live scores from the synced database.
                val scoreDeadline = System.currentTimeMillis() + 10_000L
                var liveScoresLoaded = false
                while (System.currentTimeMillis() < scoreDeadline && !liveScoresLoaded) {
                    scenario.onActivity { activity ->
                        val s = activity.lastScores
                        if (s != null && s.hasData && s.day != EXPECTED_DAY) {
                            liveScoresLoaded = true
                        }
                    }
                    if (!liveScoresLoaded) Thread.sleep(40L)
                }
                assertTrue("Expected MainActivity to display live synced scores from ring-debug.db", liveScoresLoaded)

                // 6. Forget ring -> asks confirmation once, then clears ring & sync state while keeping readings!
                composeRule.onNodeWithTag("btn_forget").performScrollTo().performClick()
                composeRule.waitUntil(timeoutMillis = 5_000L) {
                    composeRule.onAllNodesWithTag("ring_forget_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("ring_forget_confirm_positive").performClick()
                val afterForget = waitForHostSyncStatus(timeoutMs = 10_000L) { !it.hasRing }
                assertTrue("Expected revision to rise after forgetRing", afterForget.revision > afterSwitch.revision)
                assertNull(afterForget.ringName)
                assertNull(afterForget.lastSync)
                assertNull(afterForget.loggingSummary)
                assertTrue("Forgetting ring must keep stored readings untouched", afterForget.hasData)

                val scoresAfterForget = RaavuSyncHost.engineClient.dayScores(
                    SampleDataSupport.syncDatabaseFile(context).absolutePath,
                    "",
                    TimeZone.getDefault().id
                )
                assertTrue(scoresAfterForget is EngineResult.Success)
                assertTrue((scoresAfterForget as EngineResult.Success).data.hasData)

                composeRule.waitUntil(timeoutMillis = 5_000L) {
                    composeRule.onAllNodesWithTag("ring_last_sync_label").fetchSemanticsNodes().isEmpty()
                }
                composeRule.onNodeWithTag("ring_status_label").performScrollTo()
                    .assertTextContains(context.getString(R.string.ring_none_chosen))
                assertTrue(
                    "Expected last_sync_label hidden after forget",
                    composeRule.onAllNodesWithTag("ring_last_sync_label").fetchSemanticsNodes().isEmpty()
                )
            }
        } finally {
            cleanupDefaultSyncFiles(context)
        }
    }

    @Test
    fun persistedSyncStateAndKeyStoreSurviveRealProcessRestart() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val probeDir = File(context.filesDir, "restart-probe-${UUID.randomUUID()}")
        assertTrue(probeDir.mkdirs())
        val probeDb = File(probeDir, "ring-restart-probe.db")
        val tzId = TimeZone.getDefault().id

        val replyThread = HandlerThread("restart-probe-test-reply").apply { start() }
        try {
            fun callRemote(
                command: Int,
                waitForDisconnectAfterReply: Boolean = false
            ): Bundle {
                val bindLatch = CountDownLatch(1)
                val disconnectLatch = CountDownLatch(1)
                val serviceMessengerRef = AtomicReference<Messenger?>()
                val connection = object : ServiceConnection {
                    override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                        serviceMessengerRef.set(Messenger(service))
                        bindLatch.countDown()
                    }

                    override fun onServiceDisconnected(name: ComponentName?) {
                        disconnectLatch.countDown()
                    }
                }

                val intent = Intent(context, ProcessRestartProbeService::class.java)
                assertTrue(
                    "Failed to bind ProcessRestartProbeService",
                    context.bindService(intent, connection, Context.BIND_AUTO_CREATE)
                )
                assertTrue("Timed out waiting for ProcessRestartProbeService bind", bindLatch.await(15, TimeUnit.SECONDS))

                val replyLatch = CountDownLatch(1)
                val replyRef = AtomicReference<Bundle>()
                val replyMessenger = Messenger(object : Handler(replyThread.looper) {
                    override fun handleMessage(msg: Message) {
                        replyRef.set(Bundle(msg.data))
                        replyLatch.countDown()
                    }
                })

                val req = Message.obtain(null, command).apply {
                    replyTo = replyMessenger
                    data = Bundle().apply {
                        putString(ProcessRestartProbeService.KEY_STORAGE_DIR, probeDir.absolutePath)
                        putString(ProcessRestartProbeService.KEY_DB_PATH, probeDb.absolutePath)
                        putString(ProcessRestartProbeService.KEY_TIME_ZONE, tzId)
                    }
                }
                serviceMessengerRef.get()!!.send(req)
                assertTrue("Timed out waiting for ProcessRestartProbeService reply for cmd=$command", replyLatch.await(30, TimeUnit.SECONDS))

                if (waitForDisconnectAfterReply) {
                    // Wait for Android to detect that `:restart_probe` actually died from Process.killProcess.
                    assertTrue(
                        "Expected :restart_probe process to die and trigger onServiceDisconnected",
                        disconnectLatch.await(15, TimeUnit.SECONDS)
                    )
                }
                try {
                    context.unbindService(connection)
                } catch (_: Exception) {
                }
                return replyRef.get()!!
            }

            // 1. Run full pretend-ring choose + sync in remote OS process #1.
            val beforeKill = callRemote(ProcessRestartProbeService.MSG_SYNC_AND_RECORD)
            assertTrue(
                "Process #1 sync failed: ${beforeKill.getString(ProcessRestartProbeService.KEY_ERROR)}",
                beforeKill.getBoolean(ProcessRestartProbeService.KEY_OK)
            )
            val pid1 = beforeKill.getInt(ProcessRestartProbeService.KEY_PID)
            val tag1 = beforeKill.getString(ProcessRestartProbeService.KEY_BINDING_TAG)!!
            val uuid1 = beforeKill.getString(ProcessRestartProbeService.KEY_DERIVED_UUID)!!
            val status1 = (EngineJsonParser.parseSyncStatus(
                beforeKill.getString(ProcessRestartProbeService.KEY_STATUS_JSON)!!
            ) as EngineResult.Success).data
            val scores1 = (EngineJsonParser.parseDayScores(
                beforeKill.getString(ProcessRestartProbeService.KEY_SCORES_JSON)!!
            ) as EngineResult.Success).data
            val stateObj1 = JSONObject(beforeKill.getString(ProcessRestartProbeService.KEY_STATE_JSON)!!)

            assertTrue(status1.hasRing)
            assertEquals("R09 pretend (works)", status1.ringName)
            assertNotNull(status1.lastSync)
            assertTrue(status1.hasData)
            assertTrue(scores1.hasData)
            assertTrue(stateObj1.has("pinnedRing"))
            assertTrue(stateObj1.getJSONArray("clockSetLog").length() >= 1)

            // 2. Kill OS process #1 via Process.killProcess(Process.myPid()) and await real process death.
            val killAck = callRemote(
                ProcessRestartProbeService.MSG_KILL_SELF,
                waitForDisconnectAfterReply = true
            )
            assertEquals(pid1, killAck.getInt(ProcessRestartProbeService.KEY_PID))

            // 3. Re-bind into a BRAND-NEW OS process (#2) and verify all persisted state + KeyStore survived!
            val afterRestart = callRemote(ProcessRestartProbeService.MSG_READ_AFTER_RESTART)
            assertTrue(
                "Process #2 read failed: ${afterRestart.getString(ProcessRestartProbeService.KEY_ERROR)}",
                afterRestart.getBoolean(ProcessRestartProbeService.KEY_OK)
            )
            val pid2 = afterRestart.getInt(ProcessRestartProbeService.KEY_PID)
            assertNotEquals("Must verify across a genuine OS process restart (pid2 != pid1)", pid1, pid2)

            assertEquals(
                "AndroidKeyStore binding tag must survive OS process restart",
                tag1,
                afterRestart.getString(ProcessRestartProbeService.KEY_BINDING_TAG)
            )
            assertEquals(
                "Derived phone-bound peripheral UUID must survive OS process restart",
                uuid1,
                afterRestart.getString(ProcessRestartProbeService.KEY_DERIVED_UUID)
            )

            val status2 = (EngineJsonParser.parseSyncStatus(
                afterRestart.getString(ProcessRestartProbeService.KEY_STATUS_JSON)!!
            ) as EngineResult.Success).data
            val scores2 = (EngineJsonParser.parseDayScores(
                afterRestart.getString(ProcessRestartProbeService.KEY_SCORES_JSON)!!
            ) as EngineResult.Success).data
            val stateObj2 = JSONObject(afterRestart.getString(ProcessRestartProbeService.KEY_STATE_JSON)!!)

            assertTrue("Saved ring must survive OS process restart", status2.hasRing)
            assertEquals(status1.ringName, status2.ringName)
            assertEquals(status1.lastSync, status2.lastSync)
            assertEquals(status1.loggingSummary, status2.loggingSummary)
            assertEquals(status1.loggingIsOn, status2.loggingIsOn)
            assertTrue(status2.hasData)
            assertEquals("Scores reloaded from ring.db must match across OS restart", scores1, scores2)
            assertEquals(
                "ClockSetLog must survive OS process restart",
                stateObj1.getJSONArray("clockSetLog").length(),
                stateObj2.getJSONArray("clockSetLog").length()
            )
            assertEquals(
                "Persisted state file JSON must match across OS process restart",
                stateObj1.toString(),
                stateObj2.toString()
            )
        } finally {
            replyThread.quitSafely()
            probeDir.deleteRecursively()
        }
    }

    @Test
    fun bluetoothStateBroadcastsArriveThroughExportedReceiverOnAndroid16() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val init = RaavuSyncHost.ensureInitialized(context)
        assertTrue("Expected RaavuSyncHost to initialize: $init", init is EngineResult.Success)

        val offLatch = CountDownLatch(1)
        val onLatch = CountDownLatch(1)
        val listener: (Boolean) -> Unit = { isOn ->
            if (!isOn) offLatch.countDown() else onLatch.countDown()
        }
        RaavuSyncHost.addBluetoothBroadcastListener(listener)
        try {
            // Ensure Bluetooth starts ON before disabling so STATE_OFF transition always fires.
            runShellCommand("cmd bluetooth_manager enable")
            runShellCommand("cmd bluetooth_manager wait-for-state:STATE_ON")

            runShellCommand("cmd bluetooth_manager disable")
            runShellCommand("cmd bluetooth_manager wait-for-state:STATE_OFF")
            assertTrue(
                "Point 6: ACTION_STATE_CHANGED (OFF) broadcast did not reach RaavuSyncHost receiver (requires RECEIVER_EXPORTED on API 33+)",
                offLatch.await(15, TimeUnit.SECONDS)
            )
            assertEquals(false, RaavuSyncHost.lastBluetoothBroadcastIsOn)

            runShellCommand("cmd bluetooth_manager enable")
            runShellCommand("cmd bluetooth_manager wait-for-state:STATE_ON")
            assertTrue(
                "Point 6: ACTION_STATE_CHANGED (ON) broadcast did not reach RaavuSyncHost receiver",
                onLatch.await(15, TimeUnit.SECONDS)
            )
            assertEquals(true, RaavuSyncHost.lastBluetoothBroadcastIsOn)
        } finally {
            RaavuSyncHost.removeBluetoothBroadcastListener(listener)
            runShellCommand("cmd bluetooth_manager enable")
            runShellCommand("cmd bluetooth_manager wait-for-state:STATE_ON")
        }
    }

    @Test
    fun startupWithStoredReadingsAndFalsePhoneHasDataUsesRealDatabaseInsteadOfSampleDay() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val tempSeed = File(context.filesDir, "sample-interrupted-seed.db")
        try {
            // Seed synthetic readings into a temporary DB, copy to ring-debug.db, and write state
            // with phoneHasData=false (simulating a process killed halfway through first sync).
            val seeded = RaavuSyncHost.engineClient.seedSampleDatabase(tempSeed.absolutePath, "2026-11-20")
            assertTrue("Seed failed: $seeded", seeded is EngineResult.Success)
            val syncDb = SampleDataSupport.syncDatabaseFile(context)
            tempSeed.copyTo(syncDb, overwrite = true)
            File(context.filesDir, "raavu-sync-state.json").writeText("""{"schemaVersion":1,"phoneHasData":false}""")
            val reinit = RaavuSyncHost.resetAndReconfigure(context)
            assertTrue("Expected reconfigure to succeed: $reinit", reinit is EngineResult.Success)
            assertTrue("Point 8: startup must report hasData=true from ring.db", (reinit as EngineResult.Success).data.hasData)

            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                var latch: CountDownLatch? = null
                scenario.onActivity { latch = it.loadLatch }
                assertTrue("MainActivity did not finish loading", latch!!.await(15, TimeUnit.SECONDS))
                scenario.onActivity { activity ->
                    assertEquals(true, activity.lastSyncStatus?.hasData)
                    assertNotEquals(
                        "Point 8: MainActivity must NOT show sample day when ring-debug.db already has readings",
                        EXPECTED_DAY,
                        activity.lastScores?.day
                    )
                }
            }
        } finally {
            tempSeed.delete()
            cleanupDefaultSyncFiles(context)
        }
    }

    @Test
    fun corruptStateFileSurfacesInitErrorVisiblyOnMainActivity() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        try {
            File(context.filesDir, "raavu-sync-state.json").writeText("{not valid json")
            // Force RaavuSyncHost to re-read the corrupt file on MainActivity launch.
            val failed = RaavuSyncHost.resetAndReconfigure(context)
            assertTrue("Expected corrupt state file to fail ensureInitialized: $failed", failed is EngineResult.Failure)

            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                var latch: CountDownLatch? = null
                scenario.onActivity { latch = it.loadLatch }
                assertTrue("MainActivity did not finish loading", latch!!.await(15, TimeUnit.SECONDS))
                scenario.onActivity { activity ->
                    val err = activity.lastSyncInitError
                    assertNotNull("Point 12: MainActivity must record ensureInitialized failure", err)
                    assertEquals("state_store_error", err!!.code)
                }
                composeRule.onNodeWithTag("tab_ring").performClick()
                composeRule.waitUntil(timeoutMillis = 5_000L) {
                    composeRule.onAllNodesWithTag("ring_sync_message").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("ring_sync_message").performScrollTo().assertIsDisplayed()
                composeRule.onNode(
                    hasText("Raavu couldn't start your ring settings just now. Pull down to try again.") and
                        hasAnyAncestor(hasTestTag("ring_sync_message"))
                ).assertIsDisplayed()
                assertTrue(
                    "Ring startup error must not say 'Pull down on Today'",
                    composeRule.onAllNodesWithText("Pull down on Today", substring = true).fetchSemanticsNodes().isEmpty()
                )
                assertTrue(
                    "Ring startup error must show plain words, not raw error codes",
                    composeRule.onAllNodesWithText("state_store_error", substring = true).fetchSemanticsNodes().isEmpty()
                )
                composeRule.onNodeWithTag("btn_search").assertIsNotEnabled()
                composeRule.onNodeWithTag("btn_sync").assertIsNotEnabled()
            }
        } finally {
            cleanupDefaultSyncFiles(context)
        }
    }
}
