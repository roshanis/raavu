package local.example.raavu

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.os.ParcelFileDescriptor
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToKey
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.engine.resetPretendRing
import local.example.raavu.engine.seedSampleDatabase
import local.example.raavu.engine.setPretendRingMode
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.Calendar
import java.util.GregorianCalendar
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/**
 * End-to-end Android 16 emulator UI tests for Part 3b (Trends and redesigned Ring screens):
 * - Trends 7-day & 30-day switching (including rotation persistence), Last week review
 *   (settled card, "More about last week" disclosure, seenWeekEnd persistence), Scores,
 *   Recovery, Stress & steps, Weekdays vs weekends, Data coverage dot explanations,
 *   explainer bottom sheet surviving rotation, TalkBack chart descriptions, empty/newer-version
 *   states, and midnight rollover.
 * - Redesigned Ring screen: trimmed battery header (Level, Drain, Time left, projection,
 *   "Charge soon" pill, and empty-battery sentence), Choose my ring, Sync now & Last sync details,
 *   Overnight logging & Sensor logging settings (HR interval + SpO2 switch + Apply confirmation),
 *   single-instance "Use this ring?" confirmation surviving rotation, automatic clearing of
 *   "Wait for the current sync..." when sync ends, and Android-only wording (no "iPhone").
 * - Deferred Part 3a follow-ups: Bluetooth pendingPermissionAction surviving Activity rotation
 *   and dispatching on permission result; overnight saved-state restoration resetting earlier-day
 *   selection, nightNumbersDay, and morningOpen; 200% text scale on 320x640 across all 3 tabs.
 */
@RunWith(AndroidJUnit4::class)
class TrendsAndRingEmulatorTest {
    companion object {
        // 2026-11-16 is a Monday, so Last week (Mon 9 Nov - Sun 15 Nov) is settled.
        private const val SAMPLE_DAY = "2026-11-16"
        private const val TIME_ZONE_CHICAGO = "America/Chicago"
        private const val SWIFT_REF_EPOCH_OFFSET_SECONDS = 978_307_200L
    }

    @get:Rule
    val composeRule = createEmptyComposeRule()

    private val tempArtifacts = mutableListOf<File>()
    private var initialFontScale: String? = null

    @Before
    fun setUp() {
        TodayTestOverrides.reset()
        initialFontScale = readCurrentFontScale()
        runShellCommand("wm dismiss-keyguard")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupDefaultSyncFiles(context)
        awaitMinuteHeadroom()
    }

    /**
     * Avoids starting a test right across Android's wall-clock `:00` `Intent.ACTION_TIME_TICK`
     * boundary so post-startup reloads do not overlap multi-step UI checks on a slow CI emulator.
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
    fun tearDown() {
        TodayTestOverrides.reset()
        initialFontScale?.let { restoreFontScale(it) }
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupDefaultSyncFiles(context)
        tempArtifacts.forEach { it.deleteRecursively() }
        tempArtifacts.clear()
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

    private fun runShellCommand(command: String): String {
        val pfd: ParcelFileDescriptor =
            InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)
        return ParcelFileDescriptor.AutoCloseInputStream(pfd).bufferedReader().use { it.readText() }
    }

    private fun readCurrentFontScale(): String =
        runShellCommand("settings get system font_scale").trim().ifBlank { "1.0" }

    private fun restoreFontScale(scale: String) {
        val clean = scale.toFloatOrNull()?.let { scale } ?: "1.0"
        runShellCommand("settings put system font_scale $clean")
        waitForFontScale(clean.toFloatOrNull() ?: 1.0f)
    }

    private fun waitForFontScale(target: Float, timeoutMs: Long = 5_000L) {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (kotlin.math.abs(context.resources.configuration.fontScale - target) <= 0.15f) return
            Thread.sleep(50L)
        }
    }

    private fun unixSeconds(year: Int, month: Int, day: Int, hour: Int, minute: Int, tzId: String): Long {
        val cal = Calendar.getInstance(TimeZone.getTimeZone(tzId))
        cal.clear()
        cal.set(year, month - 1, day, hour, minute, 0)
        return cal.timeInMillis / 1000L
    }

    private fun seedTempSampleDb(context: Context, dayIso: String): File {
        val dir = File(context.cacheDir, "trends-test-${UUID.randomUUID()}")
        assertTrue(dir.mkdirs())
        tempArtifacts.add(dir)
        val dbFile = File(dir, "sample-trends.db")
        val seeded = RaavuSyncHost.engineClient.seedSampleDatabase(dbFile.absolutePath, dayIso)
        assertTrue("Expected seedSampleDatabase to succeed: $seeded", seeded is EngineResult.Success)
        return dbFile
    }

    private fun awaitInitialLoad(scenario: ActivityScenario<MainActivity>, timeoutSec: Long = 15L) {
        var latch: CountDownLatch? = null
        scenario.onActivity { latch = it.loadLatch }
        assertNotNull("Expected loadLatch", latch)
        assertTrue("MainActivity did not finish loading within ${timeoutSec}s", latch!!.await(timeoutSec, TimeUnit.SECONDS))
    }

    @Test
    fun trendsTabRendersLastWeekScoresRecoveryStressStepsWeekendAndCoverageAcross7And30Days() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val tempSeed = seedTempSampleDb(context, SAMPLE_DAY)
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        tempSeed.copyTo(syncDb, overwrite = true)

        // Seed live sync state with a full sync on Monday 2026-11-16 07:45 so Last week
        // (Mon 9 Nov - Sun 15 Nov) is settled in live mode and markWeekSeen persists seenWeekEnd!
        val fullSyncUnix = unixSeconds(2026, 11, 16, 7, 45, TIME_ZONE_CHICAGO)
        val stateFile = File(context.filesDir, "raavu-sync-state.json")
        val stateJson = JSONObject().apply {
            put("schemaVersion", 1)
            put("wakeMinute", 7 * 60 + 30)
            put("phoneHasData", true)
            put("zoneOpen", false)
            put(
                "syncLog",
                JSONObject().apply {
                    put("lastGoodSync", (fullSyncUnix - SWIFT_REF_EPOCH_OFFSET_SECONDS).toDouble())
                    put("lastFullSync", (fullSyncUnix - SWIFT_REF_EPOCH_OFFSET_SECONDS).toDouble())
                    put("stepsReadAt", (fullSyncUnix - SWIFT_REF_EPOCH_OFFSET_SECONDS).toDouble())
                    put("yesterdaysStepsReadAt", (fullSyncUnix - SWIFT_REF_EPOCH_OFFSET_SECONDS).toDouble())
                }
            )
        }
        stateFile.writeText(stateJson.toString())
        val reinit = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Expected live reconfigure on seeded ring-debug.db: $reinit", reinit is EngineResult.Success)

        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)

            // Switch to Trends tab and wait for snapshot to load (on 320x640, trends_scores sits
            // below Last week in the LazyColumn so we wait on lastTrendsSnapshot before scrolling).
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                var loaded = false
                scenario.onActivity { loaded = it.lastTrendsSnapshot?.hasData == true }
                loaded && composeRule.onAllNodesWithTag("trends_list").fetchSemanticsNodes().isNotEmpty()
            }

            // Capture snapshot to verify exact rendered values & counts.
            val snap7 = run {
                var s: local.example.raavu.engine.TrendsPageSnapshot? = null
                scenario.onActivity { s = it.lastTrendsSnapshot }
                s!!
            }
            assertEquals(7, snap7.rangeDays)
            assertEquals(7, snap7.dayLabels.size)
            assertEquals(SAMPLE_DAY, snap7.todayIso)
            assertNotNull("Expected settled Last week card on Monday 2026-11-16", snap7.weekReview)
            assertTrue("Expected settled weekReview", snap7.weekReview!!.settled)
            assertTrue("Expected enoughDays weekReview", snap7.weekReview!!.enoughDays)
            assertEquals("2026-11-15", snap7.weekReview!!.weekEnd)

            // Verify Last week card renders headline, expands "More about last week", and persists seenWeekEnd!
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_week_review")
            composeRule.onNodeWithTag("trends_week_review_card").assertIsDisplayed()
            composeRule.onNodeWithTag("week_review_headline").assertIsDisplayed()
            assertTrue(
                "Expected seenWeekEnd persisted to raavu-sync-state.json",
                run {
                    val stateFile = File(context.filesDir, "raavu-sync-state.json")
                    val deadline = System.currentTimeMillis() + 5_000L
                    var persisted = false
                    while (System.currentTimeMillis() < deadline && !persisted) {
                        if (stateFile.exists()) {
                            val json = JSONObject(stateFile.readText())
                            persisted = json.optString("seenWeekEnd") == "2026-11-15"
                        }
                        if (!persisted) Thread.sleep(50L)
                    }
                    persisted
                }
            )
            composeRule.onNodeWithTag("week_review_more_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("week_review_more_content").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("week_review_more_content").assertIsDisplayed()

            // Verify Scores card renders Readiness, Sleep, Activity + TalkBack descriptions.
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_scores")
            composeRule.onNodeWithTag("trends_scores_card").assertIsDisplayed()
            val readinessRow = snap7.scores!!.rows.first { it.explainerId == "readiness" }
            assertTrue("Readiness spokenSummary must be non-empty", readinessRow.spokenSummary.isNotBlank())
            composeRule.onNodeWithContentDescription("${readinessRow.spokenLabel}. ${readinessRow.spokenSummary}")
                .assertIsDisplayed()

            // Toggle to 30 days and verify count updates AND survives Activity rotation (recreate)!
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_range_picker")
            composeRule.onNodeWithTag("trends_range_30").performClick()
            composeRule.waitUntil(10_000L) {
                var days = 0
                var labels = 0
                scenario.onActivity {
                    days = it.lastTrendsSnapshot?.rangeDays ?: 0
                    labels = it.lastTrendsSnapshot?.dayLabels?.size ?: 0
                }
                days == 30 && labels == 30
            }

            // Open an explainer sheet (Readiness) and verify both 30-day range & explainer survive rotation.
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_scores")
            composeRule.onNodeWithContentDescription("About Readiness").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("explainer_sheet_title").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("explainer_sheet_title").assertTextContains("Readiness", substring = true)

            scenario.recreate()
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                var days = 0
                scenario.onActivity { days = it.lastTrendsSnapshot?.rangeDays ?: 0 }
                days == 30 && composeRule.onAllNodesWithTag("explainer_sheet_title").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Done").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("explainer_sheet_title").fetchSemanticsNodes().isEmpty()
            }

            // Scroll through Recovery, Stress & steps, Weekdays vs weekends, and Data coverage.
            val snap30 = run {
                var s: local.example.raavu.engine.TrendsPageSnapshot? = null
                scenario.onActivity { s = it.lastTrendsSnapshot }
                s!!
            }
            assertEquals(4, snap30.recovery.size)
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_recovery")
            composeRule.onNodeWithTag("trends_recovery_card").assertIsDisplayed()
            val rhrChart = snap30.recovery.first { it.explainerId == "resting-heart-rate" }
            assertTrue("RHR spokenSummary must be non-empty", rhrChart.spokenSummary.isNotBlank())
            composeRule.onNodeWithContentDescription("${rhrChart.spokenLabel}. ${rhrChart.spokenSummary}")
                .assertIsDisplayed()

            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_stress_steps")
            composeRule.onNodeWithTag("trends_stress_steps_card").assertIsDisplayed()

            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_weekend_sleep")
            composeRule.onNodeWithTag("trends_weekend_sleep_card").assertIsDisplayed()
            val weekend = snap30.weekendSleep!!
            val expectedWeekendDescs = listOf(
                "Bedtime. Weekdays ${weekend.weekdayBedtime}. Weekends ${weekend.weekendBedtime}.",
                "Wake time. Weekdays ${weekend.weekdayWake}. Weekends ${weekend.weekendWake}.",
                "${weekend.durationLabel}. Weekdays ${weekend.weekdayDuration}. Weekends ${weekend.weekendDuration}."
            )
            expectedWeekendDescs.forEachIndexed { idx, expectedDesc ->
                val rowNode = composeRule.onNodeWithTag("weekend_sleep_row_$idx").fetchSemanticsNode()
                val actualDesc = rowNode.config.getOrElse(SemanticsProperties.ContentDescription) { emptyList() }
                    .joinToString(" ")
                assertEquals(
                    "Round 2 Small #7: Weekend sleep row $idx must name Weekdays and Weekends for TalkBack",
                    expectedDesc,
                    actualDesc
                )
            }

            // Data coverage dot interaction: tap dot -> explanation appears; tap again -> default caption returns.
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_data_coverage")
            composeRule.onNodeWithTag("trends_data_coverage_card").assertIsDisplayed()
            val firstCell = snap30.dataCoverage!!.rows.first().cells.first()
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_footer")
            composeRule.onNodeWithTag("data_coverage_default_caption").assertIsDisplayed()
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_data_coverage")
            composeRule.onNodeWithTag("coverage_dot_${firstCell.id}").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("data_coverage_explanation").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_footer")
            composeRule.onNodeWithTag("data_coverage_explanation")
                .assertTextContains(firstCell.explanation, substring = false)
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_data_coverage")
            composeRule.onNodeWithTag("coverage_dot_${firstCell.id}").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("data_coverage_default_caption").fetchSemanticsNodes().isNotEmpty()
            }
        }
    }

    @Test
    fun trendsTabShowsEmptyAndNewerVersionStatesAndUpdatesOnMidnight() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext

        // Part A: Empty DB (no ring, no readings).
        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("trends_empty_state").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("trends_empty_state").assertIsDisplayed()
            composeRule.onNode(
                hasText("No trends yet. They fill in as the ring records more days.") and
                    hasAnyAncestor(hasTestTag("trends_empty_state"))
            ).assertIsDisplayed()
            assertTrue(
                "Empty Trends must show no scores card",
                composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isEmpty()
            )
        }

        // Part B: Newer schema version database.
        TodayTestOverrides.reset()
        val newerDir = File(context.cacheDir, "trends-newer-${UUID.randomUUID()}")
        assertTrue(newerDir.mkdirs())
        tempArtifacts.add(newerDir)
        val newerDb = File(newerDir, "newer.db")
        SQLiteDatabase.openOrCreateDatabase(newerDb, null).use { db ->
            db.execSQL("PRAGMA user_version = 99")
        }
        TodayTestOverrides.dbPathOverride = newerDb.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("trends_sync_problem_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNode(
                hasText("newer version of Raavu", substring = true) and
                    hasAnyAncestor(hasTestTag("trends_sync_problem_banner"))
            ).assertIsDisplayed()
            assertTrue(
                "newer_version must not duplicate the message in trends_empty_state",
                composeRule.onAllNodesWithTag("trends_empty_state").fetchSemanticsNodes().isEmpty()
            )
            assertTrue(
                "newer_version must show no scores card",
                composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isEmpty()
            )
        }

        // Part C: Midnight rollover reloads Trends to the new date.
        TodayTestOverrides.reset()
        val dbFile = seedTempSampleDb(context, "2026-11-17")
        val controlledNow = AtomicLong(unixSeconds(2026, 11, 16, 23, 55, TIME_ZONE_CHICAGO))
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { controlledNow.get() }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(10_000L) {
                var today = ""
                scenario.onActivity { today = it.lastTrendsSnapshot?.todayIso ?: "" }
                today == "2026-11-16"
            }

            controlledNow.set(unixSeconds(2026, 11, 17, 0, 5, TIME_ZONE_CHICAGO))
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = true) }
            composeRule.waitUntil(10_000L) {
                var today = ""
                scenario.onActivity { today = it.lastTrendsSnapshot?.todayIso ?: "" }
                today == "2026-11-17"
            }
        }
    }

    @Test
    fun ringTabRedesignedBatteryLoggingConfirmRotationAndWaitMessageClearing() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext

        // Part A: Empty DB with no ring -> empty battery sentence, Android-only footer, Sync disabled.
        TodayTestOverrides.autoSampleEnabled = false
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_battery_empty").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_status_label").assertTextContains("No ring chosen yet")
            composeRule.onNodeWithTag("ring_not_synced_label").assertTextContains("Not synced from this phone yet")
            composeRule.onNodeWithTag("ring_battery_empty")
                .assertTextContains("No battery readings yet. The ring's level is read at every sync.", substring = true)
            composeRule.onNodeWithTag("btn_sync").assertIsNotEnabled()
            composeRule.onNodeWithTag("btn_search").performScrollTo().assertTextContains("Choose my ring")
            composeRule.onNodeWithTag("ring_footer").performScrollTo().assertIsDisplayed()
            assertTrue(
                "Ring footer must never mention iPhone",
                composeRule.onAllNodesWithText("iPhone", substring = true, ignoreCase = true)
                    .fetchSemanticsNodes().isEmpty()
            )

            // Part B: Enable pretend ring, choose "R09 pretend (works)", verify battery card,
            // Last sync details, Sensor logging settings + Apply dialog, single-instance rotation
            // confirm dialog, and automatic wait-message clearing!
            val pretendOn = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
            assertTrue("Expected pretend mode on: $pretendOn", pretendOn is EngineResult.Success)
            RaavuSyncHost.engineClient.resetPretendRing()

            composeRule.onNodeWithTag("btn_search").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isFinding && st.candidates.size == 3
            }
            composeRule.onNodeWithTag("ring_tap_your_ring_note").performScrollTo().assertIsDisplayed()
            val worksId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("(works)") }.peripheralId
            composeRule.onNodeWithTag("ring_candidate_$worksId").performScrollTo().performClick()

            composeRule.waitUntil(20_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isFinding && !st.isSyncing && st.hasRing && st.lastSync != null && st.hasData &&
                    composeRule.onAllNodesWithTag("ring_battery_stats").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_status_label").performScrollTo().assertTextContains("R09 pretend (works)")
            composeRule.onNodeWithTag("ring_last_sync_label").performScrollTo().assertTextContains("Synced", substring = true)
            composeRule.onNodeWithTag("ring_battery_level").performScrollTo().assertTextContains("%", substring = true)
            composeRule.onNodeWithTag("ring_battery_drain").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("ring_battery_time_left").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("ring_battery_projection").performScrollTo().assertIsDisplayed()

            // Expand Last sync details -> Readings received is shown and not "–".
            composeRule.onNodeWithTag("ring_sync_details_toggle").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_readings_received_row").fetchSemanticsNodes().isNotEmpty()
            }
            val readingsRow = composeRule.onNodeWithTag("ring_readings_received_row").fetchSemanticsNode()
            val readingsText = readingsRow.config[SemanticsProperties.Text].joinToString(" ") { it.text }
            assertTrue("Expected non-dash readings count in Last sync details: $readingsText", !readingsText.endsWith("–"))

            // Expand Sensor logging settings -> pick 15 min & turn SpO2 off -> Apply confirmation -> writes to ring!
            composeRule.onNodeWithTag("ring_logging_settings_toggle").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("logging_interval_15").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("logging_interval_15").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                RaavuSyncHost.latestStatus?.loggingPrefs?.hrIntervalMinutes == 15
            }
            composeRule.onNodeWithTag("switch_logging_spo2").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                RaavuSyncHost.latestStatus?.loggingPrefs?.spo2Enabled == false &&
                    RaavuSyncHost.latestStatus?.loggingIsOn == false &&
                    composeRule.onAllNodesWithTag("btn_turn_on_logging").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("btn_turn_on_logging").performScrollTo()
                .assertTextContains("Apply logging settings to ring")
                .performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_logging_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_logging_confirm_apply").performClick()
            composeRule.waitUntil(20_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isSyncing && st.loggingIsOn == true &&
                    (st.loggingSummary?.contains("15") == true)
            }
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("btn_turn_on_logging").fetchSemanticsNodes().isEmpty()
            }

            // Single-instance "Use this ring?" confirmation dialog survives rotation (scenario.recreate)!
            composeRule.onNodeWithTag("btn_search").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isFinding && st.candidates.size == 3
            }
            val otherId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("stops once") }.peripheralId
            composeRule.onNodeWithTag("ring_candidate_$otherId").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }

            scenario.recreate()
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            assertEquals(
                "Confirmation dialog must have exactly 1 instance after rotation",
                1,
                composeRule.onAllNodesWithTag("ring_confirm_dialog").fetchSemanticsNodes().size
            )
            composeRule.onNodeWithTag("ring_confirm_negative").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_confirm_dialog").fetchSemanticsNodes().isEmpty() &&
                    RaavuSyncHost.latestStatus?.confirmingPeripheralId == null
            }

            // Blocking 6: Verify logging switches expose Role.Switch + ToggleableState + label on ONE node.
            for ((tag, expectedLabel) in listOf(
                "switch_logging_spo2" to "Blood oxygen (SpO2)",
                "switch_logging_stress" to "Daytime stress"
            )) {
                val node = composeRule.onNodeWithTag(tag).performScrollTo().fetchSemanticsNode()
                assertEquals(
                    "Switch row $tag must expose Role.Switch on the labelled row node",
                    Role.Switch,
                    node.config.getOrNull(SemanticsProperties.Role)
                )
                val toggleState = node.config.getOrNull(SemanticsProperties.ToggleableState)
                assertTrue(
                    "Switch row $tag must expose ToggleableState (got $toggleState)",
                    toggleState == ToggleableState.On || toggleState == ToggleableState.Off
                )
                val combinedText = node.config.getOrElse(SemanticsProperties.Text) { emptyList() }
                    .joinToString(" ") { it.text }
                assertTrue(
                    "Switch row $tag must include its visible label '$expectedLabel' (got '$combinedText')",
                    combinedText.contains(expectedLabel)
                )
                assertTrue(
                    "Switch row $tag must have no separate nested toggleable descendant",
                    node.children.none { child ->
                        child.config.contains(SemanticsProperties.ToggleableState)
                    }
                )
            }

            // Small S3: Forget ring asks confirmation once; Cancel keeps ring, Confirm forgets it.
            composeRule.onNodeWithTag("btn_forget").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_forget_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("Ring must remain chosen until Forget is confirmed", RaavuSyncHost.latestStatus?.hasRing == true)
            composeRule.onNodeWithTag("ring_forget_confirm_cancel").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_forget_confirm_dialog").fetchSemanticsNodes().isEmpty()
            }
            assertTrue("Cancelling Forget dialog must keep the chosen ring", RaavuSyncHost.latestStatus?.hasRing == true)

            // "Wait for the current sync..." clears automatically once the sync ends!
            RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = false)
            composeRule.onNodeWithTag("btn_sync").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) { RaavuSyncHost.latestStatus?.isSyncing == true }
            RaavuSyncHost.forgetRing()
            composeRule.waitUntil(5_000L) {
                RaavuSyncHost.latestStatus?.message?.contains("Wait for the current sync") == true
            }
            RaavuSyncHost.cancelSync()
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isSyncing && st.message == null
            }
            assertNull("Wait-for-sync message must clear automatically after sync ends", RaavuSyncHost.latestStatus?.message)

            // Confirming Forget ring removes the chosen ring cleanly.
            composeRule.onNodeWithTag("btn_forget").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_forget_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_forget_confirm_positive").performClick()
            composeRule.waitUntil(10_000L) {
                RaavuSyncHost.latestStatus?.hasRing == false
            }
        }

        // Part C: Low battery + rapid drain shows "Charge soon" capsule pill.
        TodayTestOverrides.reset()
        cleanupDefaultSyncFiles(context)
        val lowBatDb = seedTempSampleDb(context, SAMPLE_DAY)
        val nowSec = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        SQLiteDatabase.openDatabase(lowBatDb.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.execSQL("DELETE FROM battery_log")
            db.execSQL("INSERT INTO battery_log (ts, percent, charging, source) VALUES ('2026-11-15T20:30', 48, 0, 'test')")
            db.execSQL("INSERT INTO battery_log (ts, percent, charging, source) VALUES ('2026-11-16T02:30', 30, 0, 'test')")
            db.execSQL("INSERT INTO battery_log (ts, percent, charging, source) VALUES ('2026-11-16T08:20', 12, 0, 'test')")
        }
        TodayTestOverrides.dbPathOverride = lowBatDb.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { nowSec }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_battery_warn_pill").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_battery_warn_pill").performScrollTo().assertTextContains("Charge soon")
            composeRule.onNodeWithTag("ring_battery_level").performScrollTo().assertTextContains("12%", substring = true)
        }
    }

    @Test
    fun bluetoothPermissionPendingActionSurvivesActivityRotationAndDispatchesOnResult() {
        // Small S7: Verify SEARCH, SYNC, and TURN_ON_LOGGING survive rotation and dispatch on grant,
        // AND verify permission DENIED surfaces bluetoothNotAllowed without starting a sync.
        val pretendOn = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
        assertTrue("Expected pretend mode on: $pretendOn", pretendOn is EngineResult.Success)
        RaavuSyncHost.engineClient.resetPretendRing()

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)

            // 1. SEARCH survives rotation and dispatches on grant.
            scenario.onActivity { it.setPendingPermissionActionForTest("SEARCH") }
            scenario.recreate()
            awaitInitialLoad(scenario)
            scenario.onActivity { activity ->
                assertEquals("SEARCH", activity.pendingPermissionActionNameForTest())
                activity.dispatchBluetoothPermissionResultForTest(granted = true)
                assertEquals("NONE", activity.pendingPermissionActionNameForTest())
            }
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isFinding && st.searched && st.candidates.size == 3
            }

            // Pin the pretend "(works)" ring so SYNC and TURN_ON_LOGGING can run.
            val worksId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("(works)") }.peripheralId
            RaavuSyncHost.chooseRing(worksId, confirmed = false)
            composeRule.waitUntil(20_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isFinding && !st.isSyncing && st.hasRing && st.lastSync != null
            }

            // 2. SYNC survives rotation and dispatches a real NEW sync on grant (Round 2 Small #9).
            val revBeforeSync = RaavuSyncHost.latestStatus!!.revision
            val lastSyncBefore = RaavuSyncHost.latestStatus!!.lastSync!!.atUnixSeconds
            scenario.onActivity { it.setPendingPermissionActionForTest("SYNC") }
            scenario.recreate()
            awaitInitialLoad(scenario)
            scenario.onActivity { activity ->
                assertEquals("SYNC", activity.pendingPermissionActionNameForTest())
                activity.dispatchBluetoothPermissionResultForTest(granted = true)
                assertEquals("NONE", activity.pendingPermissionActionNameForTest())
            }
            composeRule.waitUntil(20_000L) {
                val st = RaavuSyncHost.latestStatus
                val ls = st?.lastSync
                st != null && st.revision > revBeforeSync && !st.isSyncing &&
                    ls != null && ls.atUnixSeconds > lastSyncBefore
            }

            // 3. TURN_ON_LOGGING (Apply) survives rotation and writes updated logging prefs on grant.
            RaavuSyncHost.setLoggingPreferences(hrIntervalMinutes = 10, spo2Enabled = false, stressEnabled = null)
            composeRule.waitUntil(5_000L) {
                RaavuSyncHost.latestStatus?.loggingPrefs?.hrIntervalMinutes == 10 &&
                    RaavuSyncHost.latestStatus?.loggingIsOn == false
            }
            scenario.onActivity { it.setPendingPermissionActionForTest("TURN_ON_LOGGING") }
            scenario.recreate()
            awaitInitialLoad(scenario)
            scenario.onActivity { activity ->
                assertEquals("TURN_ON_LOGGING", activity.pendingPermissionActionNameForTest())
                activity.dispatchBluetoothPermissionResultForTest(granted = true)
                assertEquals("NONE", activity.pendingPermissionActionNameForTest())
            }
            composeRule.waitUntil(20_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isSyncing && st.loggingIsOn == true &&
                    (st.loggingSummary?.contains("10 min") == true)
            }

            // 4. Permission DENIED with pretend mode OFF surfaces bluetoothNotAllowed cleanly
            //    without starting a sync or leaving pendingPermissionAction stuck.
            RaavuSyncHost.engineClient.setPretendRingMode(enabled = false, fastPace = false)
            composeRule.waitUntil(5_000L) { RaavuSyncHost.latestStatus?.pretendRingEnabled == false }

            for (action in listOf("SYNC", "TURN_ON_LOGGING")) {
                val revBeforeDeny = RaavuSyncHost.latestStatus!!.revision
                scenario.onActivity { it.setPendingPermissionActionForTest(action) }
                scenario.recreate()
                awaitInitialLoad(scenario)
                scenario.onActivity { activity ->
                    assertEquals(action, activity.pendingPermissionActionNameForTest())
                    activity.dispatchBluetoothPermissionResultForTest(granted = false)
                    assertEquals("NONE", activity.pendingPermissionActionNameForTest())
                }
                composeRule.waitUntil(10_000L) {
                    val st = RaavuSyncHost.latestStatus
                    st != null && st.revision > revBeforeDeny && !st.isSyncing &&
                        st.syncProblemCode == "bluetoothNotAllowed"
                }
            }
        }
    }

    @Test
    fun trendsAndRingAt200PercentTextScaleRenderCleanlyOnSmallScreen() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        val originalScale = readCurrentFontScale()
        runShellCommand("settings put system font_scale 2.0")
        waitForFontScale(2.0f)
        assertTrue(
            "Expected font_scale >= 1.85, got ${context.resources.configuration.fontScale}",
            context.resources.configuration.fontScale >= 1.85f
        )
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                awaitInitialLoad(scenario)

                // Verify all three bottom bar tabs (Today, Trends, Ring) fit cleanly on 320x640 at 200%.
                for (tabTag in listOf("tab_today", "tab_trends", "tab_ring")) {
                    val labelTag = "${tabTag}_label"
                    val labelNode = composeRule.onNodeWithTag(labelTag, useUnmergedTree = true).fetchSemanticsNode()
                    val tabNode = composeRule.onNodeWithTag(tabTag).fetchSemanticsNode()
                    val layouts = mutableListOf<androidx.compose.ui.text.TextLayoutResult>()
                    val action = labelNode.config[SemanticsActions.GetTextLayoutResult].action
                    assertTrue("Expected text layout for $labelTag", action?.invoke(layouts) == true && layouts.isNotEmpty())
                    val layout = layouts.first()
                    assertEquals("Bottom bar label $labelTag must stay on one line at 200%", 1, layout.lineCount)
                    assertFalse("Bottom bar label $labelTag must not overflow at 200%", layout.didOverflowWidth)
                    assertFalse("Bottom bar label $labelTag must not ellipsize at 200%", layout.isLineEllipsized(0))
                    assertTrue(
                        "Bottom bar label $labelTag must stay inside its tab",
                        labelNode.boundsInRoot.left >= tabNode.boundsInRoot.left - 1f &&
                            labelNode.boundsInRoot.right <= tabNode.boundsInRoot.right + 1f
                    )
                }

                // Trends at 200%.
                composeRule.onNodeWithTag("tab_trends").performClick()
                composeRule.waitUntil(15_000L) {
                    var loaded = false
                    scenario.onActivity { loaded = it.lastTrendsSnapshot?.hasData == true }
                    loaded && composeRule.onAllNodesWithTag("trends_list").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_range_picker")
                composeRule.onNodeWithTag("trends_range_7").assertIsDisplayed()
                composeRule.onNodeWithTag("trends_range_30").assertIsDisplayed()
                composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_scores")
                composeRule.onNodeWithTag("trends_scores_card").assertIsDisplayed()

                // Ring at 200% (uses stacked adaptive battery rows).
                composeRule.onNodeWithTag("tab_ring").performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("ring_status_card").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("ring_battery_stats").performScrollTo().assertIsDisplayed()
                composeRule.onNodeWithTag("btn_sync").performScrollTo().assertIsDisplayed()
                composeRule.onNodeWithTag("ring_settings_card").performScrollTo().assertIsDisplayed()
            }
        } finally {
            restoreFontScale(originalScale)
        }
    }

    @Test
    fun overnightSavedStateRestorationResetsEarlierDayNightNumbersAndMorningFold() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, "2026-11-17")
        val controlledNow = AtomicLong(unixSeconds(2026, 11, 16, 1, 0, TIME_ZONE_CHICAGO))
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { controlledNow.get() }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_night_page").fetchSemanticsNodes().isNotEmpty()
            }
            // Tap "Show today's numbers" so nightNumbersDay becomes "2026-11-16".
            composeRule.onNodeWithTag("today_list").performScrollToKey("night_page")
            composeRule.onNodeWithTag("show_numbers_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                var day: String? = null
                scenario.onActivity { day = it.currentNightNumbersDay }
                day == "2026-11-16"
            }

            // Pick an earlier day (2026-11-15) so requestedDayIso is non-null when saved.
            composeRule.onNodeWithTag("day_picker_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("day_choice_2026-11-15").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_choice_2026-11-15").performClick()
            composeRule.waitUntil(10_000L) {
                var selected = ""
                scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                selected == "2026-11-15"
            }

            // Advance the clock overnight to 2026-11-17 08:30 and recreate Activity:
            // onSaveInstanceState saves STATE_SAVED_TODAY from todaySnapshotState ("2026-11-16"),
            // while onCreate sees wallTodayOnCreate ("2026-11-17") and resets earlier-day & folds.
            controlledNow.set(unixSeconds(2026, 11, 17, 8, 30, TIME_ZONE_CHICAGO))
            scenario.recreate()
            awaitInitialLoad(scenario)

            composeRule.waitUntil(10_000L) {
                var today = ""
                var selected = ""
                var nightDay: String? = "stale"
                var morningOpen = true
                scenario.onActivity {
                    today = it.lastTodaySnapshot?.todayIso ?: ""
                    selected = it.lastTodaySnapshot?.selectedIso ?: ""
                    nightDay = it.currentNightNumbersDay
                    morningOpen = it.isMorningOpen
                }
                today == "2026-11-17" && selected == "2026-11-17" && nightDay == null && !morningOpen
            }
        }
    }

    @Test
    fun ringLastSyncedTextUpdatesAcrossDayZoneAnd12HourWithoutNewSync() {
        // Blocking 5: Ring's "Synced ..." line must follow clock, time zone, 12/24h setting, and
        // locale via RingBatteryBuilder without waiting for a new SyncStatus.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val tempSeed = seedTempSampleDb(context, SAMPLE_DAY)
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        tempSeed.copyTo(syncDb, overwrite = true)

        val syncAtUnix = unixSeconds(2026, 11, 16, 21, 5, TIME_ZONE_CHICAGO)
        val stateFile = File(context.filesDir, "raavu-sync-state.json")
        val stateJson = JSONObject().apply {
            put("schemaVersion", 1)
            put("wakeMinute", 7 * 60 + 30)
            put("phoneHasData", true)
            put("zoneOpen", false)
            put("ringName", "R09 Test")
            put("phoneBindingTag", "test-ring-sync-header")
            put(
                "pinnedRing",
                JSONObject().apply {
                    put("peripheralID", UUID.randomUUID().toString())
                }
            )
            put(
                "lastSync",
                JSONObject().apply {
                    put("atUnixSeconds", syncAtUnix.toDouble())
                    put("battery", 80)
                    put("batteryAtUnixSeconds", syncAtUnix.toDouble())
                    put("rows", 42)
                }
            )
        }
        stateFile.writeText(stateJson.toString())
        val reinit = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Expected reconfigure: $reinit", reinit is EngineResult.Success)

        val controlledNow = AtomicLong(unixSeconds(2026, 11, 16, 21, 30, TIME_ZONE_CHICAGO))
        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.use24HourClockOverride = false
        TodayTestOverrides.localeIdOverride = "en-US"
        TodayTestOverrides.clockUnixSecondsProvider = { controlledNow.get() }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_last_sync_label").fetchSemanticsNodes().isNotEmpty()
            }
            // Same evening, 12-hour clock: must match 9:05 PM (not stale 24-hour 21:05!).
            composeRule.onNodeWithTag("ring_last_sync_label")
                .assertTextContains("Synced 9:05\u00A0PM", substring = false)

            // Next morning with NO new SyncStatus -> updates to "Synced yesterday 9:05 PM".
            controlledNow.set(unixSeconds(2026, 11, 17, 8, 30, TIME_ZONE_CHICAGO))
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = true) }
            composeRule.waitUntil(10_000L) {
                val node = composeRule.onAllNodesWithTag("ring_last_sync_label").fetchSemanticsNodes().firstOrNull()
                val text = node?.config?.getOrElse(SemanticsProperties.Text) { emptyList() }?.joinToString("") ?: ""
                text == "Synced yesterday 9:05\u00A0PM"
            }

            // Switch time zone to America/New_York (+1 hour) with NO new SyncStatus -> "Synced 10:05 PM".
            controlledNow.set(unixSeconds(2026, 11, 16, 21, 30, TIME_ZONE_CHICAGO))
            TodayTestOverrides.timeZoneIdOverride = "America/New_York"
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = true) }
            composeRule.waitUntil(10_000L) {
                val node = composeRule.onAllNodesWithTag("ring_last_sync_label").fetchSemanticsNodes().firstOrNull()
                val text = node?.config?.getOrElse(SemanticsProperties.Text) { emptyList() }?.joinToString("") ?: ""
                text == "Synced 10:05\u00A0PM"
            }
        }
    }

    @Test
    fun dataCoverageDotsHaveAccessibleHeightZeroOverlapAndFullCardWidthAndRangePickerStaysWhen7dHasNoTrends() {
        // Blocking 6 (Data coverage touch geometry) + Small S1 (no_trends_in_range keeps 7/30 picker)
        // + Small S8 (en-US vs en-GB locale formatting on Today and Trends).
        val context = InstrumentationRegistry.getInstrumentation().targetContext

        // Part A: Full 30-day DB -> check Data coverage dot bounds & TalkBack descriptions, plus US locale.
        val sampleDb = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = sampleDb.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.localeIdOverride = "en-US"
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            scenario.onActivity { activity ->
                assertTrue(
                    "en-US Today selectedLongDay must use month-day order: ${activity.lastTodaySnapshot?.selectedLongDay}",
                    activity.lastTodaySnapshot?.selectedLongDay?.contains("Nov 16") == true
                )
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                var loaded = false
                scenario.onActivity { loaded = it.lastTrendsSnapshot?.hasData == true }
                loaded && composeRule.onAllNodesWithTag("trends_list").fetchSemanticsNodes().isNotEmpty()
            }
            val snap = run {
                var s: local.example.raavu.engine.TrendsPageSnapshot? = null
                scenario.onActivity { s = it.lastTrendsSnapshot }
                s!!
            }
            assertEquals("en-US Trends day label must be 'Nov 16'", "Nov 16", snap.dayLabels.last())

            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_data_coverage")
            val firstRow = snap.dataCoverage!!.rows.first()
            assertEquals(7, firstRow.cells.size)
            val dotBounds = firstRow.cells.map { cell ->
                val node = composeRule.onNodeWithTag("coverage_dot_${cell.id}").fetchSemanticsNode()
                val desc = node.config.getOrElse(SemanticsProperties.ContentDescription) { emptyList() }.joinToString(" ")
                assertEquals(cell.accessibilityLabel, desc)
                composeRule.onNodeWithTag("coverage_dot_${cell.id}").getUnclippedBoundsInRoot()
            }
            for (i in dotBounds.indices) {
                val b = dotBounds[i]
                val heightDp = b.bottom - b.top
                val widthDp = b.right - b.left
                assertTrue("Coverage dot $i height ($heightDp) must be >= 48.dp", heightDp >= 47.5.dp)
                assertTrue("Coverage dot $i width ($widthDp) must share full card width (>= 34.dp)", widthDp >= 34.dp)
                if (i > 0) {
                    assertTrue(
                        "Coverage dot ${i - 1} (${dotBounds[i - 1].right}) must not overlap dot $i (${b.left})",
                        dotBounds[i - 1].right <= b.left + 0.5.dp
                    )
                }
            }
        }

        // Part B: Small S8 en-GB locale renders "16 Nov".
        TodayTestOverrides.localeIdOverride = "en-GB"
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            scenario.onActivity { activity ->
                assertTrue(
                    "en-GB Today selectedLongDay must use day-month order: ${activity.lastTodaySnapshot?.selectedLongDay}",
                    activity.lastTodaySnapshot?.selectedLongDay?.contains("16 Nov") == true
                )
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                var last = ""
                scenario.onActivity { last = it.lastTrendsSnapshot?.dayLabels?.lastOrNull() ?: "" }
                last == "16 Nov"
            }
        }

        // Part B2: Round 2 Blocking 3 — German (de-DE) and Egyptian Arabic (ar-EG-u-nu-arab)
        // tags pass through TodayTestOverrides.currentLocaleId() -> EnglishRegionLocale -> Swift
        // AndroidWording.resolveLocale -> Android ICU, producing English weekday/month names,
        // regional day-before-month ordering (unlike en-US "Nov 16"), and ASCII digits only.
        for ((foreignTag, expectedTrendsLast, expectedWeekRange) in listOf(
            Triple("de-DE", "16. Nov", "9. Nov–15. Nov"),
            Triple("ar-EG-u-nu-arab", "16 Nov", "9 Nov–15 Nov")
        )) {
            TodayTestOverrides.localeIdOverride = foreignTag
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                awaitInitialLoad(scenario)
                scenario.onActivity { activity ->
                    val longDay = activity.lastTodaySnapshot?.selectedLongDay ?: ""
                    assertTrue(
                        "Foreign locale $foreignTag Today longDay must use English Mon + day-before-month 16 Nov, got: $longDay",
                        longDay.contains("Mon") && longDay.indexOf("16") in 0 until longDay.indexOf("Nov")
                    )
                    assertTrue(
                        "Foreign locale $foreignTag Today longDay must contain no foreign letters or Arabic-Indic digits: $longDay",
                        longDay.all { it.code < 128 || it == '\u00A0' || it == '·' || it == '–' }
                    )
                }
                composeRule.onNodeWithTag("tab_trends").performClick()
                composeRule.waitUntil(15_000L) {
                    var loaded = false
                    scenario.onActivity { loaded = it.lastTrendsSnapshot?.hasData == true }
                    loaded
                }
                scenario.onActivity { activity ->
                    val tSnap = activity.lastTrendsSnapshot!!
                    assertEquals(
                        "Foreign locale $foreignTag Trends dayLabel must match English+region format",
                        expectedTrendsLast,
                        tSnap.dayLabels.lastOrNull()
                    )
                    assertEquals(
                        "Foreign locale $foreignTag weekRange must match English+region format",
                        expectedWeekRange,
                        tSnap.weekReview?.rangeLabel
                    )
                }
            }
        }

        // Part C: Small S1 + Round 2 Small #5 & #6 — 7 recent stress-only days + 2 older step days
        // keeps 7/30 range picker on 7d, says older readings exist in 30 days, and hides the
        // chart-info footer tip until charts are visible on 30 days!
        TodayTestOverrides.reset()
        val partialDb = seedTempSampleDb(context, SAMPLE_DAY)
        SQLiteDatabase.openDatabase(partialDb.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            // Clear everything except older steps (2026-11-04..05) and recent stress-only (2026-11-10..16).
            db.execSQL("DELETE FROM sleep_sessions")
            db.execSQL("DELETE FROM sleep_stages")
            db.execSQL("DELETE FROM battery_log")
            db.execSQL(
                "DELETE FROM samples WHERE NOT ((kind = 'steps' AND ts >= '2026-11-04T00:00' AND ts < '2026-11-06T00:00') OR (kind = 'stress' AND ts >= '2026-11-10T00:00'))"
            )
        }
        TodayTestOverrides.dbPathOverride = partialDb.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 14, 0, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                var emptyState: String? = null
                scenario.onActivity { emptyState = it.lastTrendsSnapshot?.emptyState }
                emptyState == "no_trends_in_range" &&
                    composeRule.onAllNodesWithTag("trends_list").fetchSemanticsNodes().isNotEmpty()
            }
            // Range picker MUST remain visible on "no_trends_in_range" alongside the older-readings message!
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_empty")
            composeRule.onNodeWithTag("trends_empty_state").assertIsDisplayed()
            composeRule.onNode(
                hasText("No trend numbers in the last 7 days with data. Switch to 30 days to see older readings.") and
                    hasAnyAncestor(hasTestTag("trends_empty_state"))
            ).assertIsDisplayed()
            // Round 2 Small #5: No chart-info tip when there are no charts on screen.
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_footer")
            composeRule.onNodeWithText("For general wellness only. Not a medical device.").assertIsDisplayed()
            assertTrue(
                "Empty 7d Trends must not show 'Tap the info button next to a chart'",
                composeRule.onAllNodesWithText("Tap the info button next to a chart", substring = true)
                    .fetchSemanticsNodes().isEmpty()
            )
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_range_picker")
            composeRule.onNodeWithTag("trends_range_picker").assertIsDisplayed()
            composeRule.onNodeWithTag("trends_range_30").performClick()
            composeRule.waitUntil(15_000L) {
                var hasData = false
                scenario.onActivity { hasData = it.lastTrendsSnapshot?.hasData == true }
                hasData && composeRule.onAllNodesWithTag("trends_empty_state").fetchSemanticsNodes().isEmpty()
            }
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_stress_steps")
            composeRule.onNodeWithTag("trends_stress_steps_card").assertIsDisplayed()
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_footer")
            composeRule.onNodeWithText("Tap the info button next to a chart", substring = true).assertIsDisplayed()
        }
    }

    @Test
    fun trendsReloadsAfterSyncAndRingKeepsBatteryEvenWhenFirstTodayReadFailed() {
        // Round 2 Small #2 & #4 + Round 3 Small #5: When Today's first read fails
        // (`initialPageLoaded == false`), switching to Trends and completing a sync still reloads
        // Trends AFTER the sync has ended with a changed value (42% -> 76%), AND Ring displays
        // the updated 76% battery from Trends/lastGoodRingBattery.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val syncDb = SampleDataSupport.syncDatabaseFile(context)

        val reinit = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Expected reconfigure: $reinit", reinit is EngineResult.Success)
        val pretendOn = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
        assertTrue("Expected pretend mode on: $pretendOn", pretendOn is EngineResult.Success)
        RaavuSyncHost.engineClient.resetPretendRing()
        RaavuSyncHost.startSearch()
        val searchDeadline = System.currentTimeMillis() + 20_000L
        while (System.currentTimeMillis() < searchDeadline &&
            (RaavuSyncHost.latestStatus?.isFinding != false || (RaavuSyncHost.latestStatus?.candidates?.size ?: 0) < 3)
        ) {
            Thread.sleep(30L)
        }
        val worksId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("(works)") }.peripheralId
        RaavuSyncHost.chooseRing(worksId, confirmed = false)
        val firstSyncDeadline = System.currentTimeMillis() + 20_000L
        while (System.currentTimeMillis() < firstSyncDeadline) {
            val st = RaavuSyncHost.latestStatus
            // Wait for the chained first sync to actually finish (not the intermediate readySnap
            // emitted right before firstSync starts, where hasRing==true && !isSyncing && lastSync==null).
            if (st != null && st.hasRing && !st.isSyncing && !st.isFinding && st.lastSync != null && st.hasData) {
                break
            }
            Thread.sleep(30L)
        }
        val afterFirstSync = RaavuSyncHost.latestStatus
        assertTrue(
            "Expected initial pretend first sync to finish with readings before seeding 42% battery, got $afterFirstSync",
            afterFirstSync != null && afterFirstSync.hasRing && !afterFirstSync.isSyncing &&
                afterFirstSync.lastSync != null && afterFirstSync.hasData
        )

        // Replace battery_log with a single older 42% reading (1 hour ago in device timezone) and
        // reopen the store so Trends initially loads 42% while the next sync writes the pretend
        // ring's 76% reading.
        val oneHourAgoMs = System.currentTimeMillis() - 3_600_000L
        val oneHourAgoSec = (oneHourAgoMs / 1000L).toDouble()
        val oneHourAgoCal = GregorianCalendar(TimeZone.getDefault(), Locale.US).apply {
            timeInMillis = oneHourAgoMs
        }
        val oneHourAgoTs = String.format(
            Locale.US,
            "%04d-%02d-%02dT%02d:%02d",
            oneHourAgoCal.get(Calendar.YEAR),
            oneHourAgoCal.get(Calendar.MONTH) + 1,
            oneHourAgoCal.get(Calendar.DAY_OF_MONTH),
            oneHourAgoCal.get(Calendar.HOUR_OF_DAY),
            oneHourAgoCal.get(Calendar.MINUTE)
        )
        SQLiteDatabase.openDatabase(syncDb.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.execSQL("DELETE FROM battery_log")
            db.execSQL("INSERT INTO battery_log (ts, percent, charging, source) VALUES ('$oneHourAgoTs', 42, 0, 'test')")
        }
        val stateFile = File(context.filesDir, "raavu-sync-state.json")
        if (stateFile.exists()) {
            val stateObj = JSONObject(stateFile.readText())
            stateObj.remove("batterySinceISO")
            stateObj.optJSONObject("lastSync")?.apply {
                put("atUnixSeconds", oneHourAgoSec)
                put("battery", 42)
                put("batteryAtUnixSeconds", oneHourAgoSec)
            }
            stateFile.writeText(stateObj.toString())
        }
        val reopen = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Expected reopen after seeding 42% battery: $reopen", reopen is EngineResult.Success)
        val pretendOnAgain = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
        assertTrue("Expected pretend mode re-enabled: $pretendOnAgain", pretendOnAgain is EngineResult.Success)

        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.failTodayPageOnce = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_load_error").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity { activity ->
                assertFalse("First Today read failed, so initialPageLoaded must be false", activity.isInitialPageLoaded)
                assertTrue("Sync host succeeded, so isSyncInitialized must be true", activity.isSyncInitialized)
            }

            // Open Trends -> loads cleanly with initial 42% battery even though Today failed.
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                var snap: local.example.raavu.engine.TrendsPageSnapshot? = null
                scenario.onActivity { snap = it.lastTrendsSnapshot }
                snap != null && snap!!.hasData && snap!!.ringBattery?.levelValue == "42" && !snap!!.showUpdating
            }

            // Run a pretend sync while Today is still failed (`initialPageLoaded == false`):
            // Wait until the sync has actually ENDED, then verify Trends reloads AFTER completion
            // with the changed 76% battery value (cannot pass on a sync-start reload of 42%).
            val lastSyncBefore = RaavuSyncHost.latestStatus!!.lastSync!!.atUnixSeconds
            RaavuSyncHost.startSync()
            composeRule.waitUntil(20_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isSyncing &&
                    (st.lastSync?.atUnixSeconds ?: 0.0) > lastSyncBefore
            }
            composeRule.waitUntil(15_000L) {
                var snap: local.example.raavu.engine.TrendsPageSnapshot? = null
                scenario.onActivity { snap = it.lastTrendsSnapshot }
                snap != null &&
                    !snap!!.showUpdating &&
                    snap!!.ringBattery?.levelValue == "76"
            }
            scenario.onActivity { activity ->
                assertFalse("Sync reload of Trends must not bypass Today's failed-start state", activity.isInitialPageLoaded)
            }

            // Open Ring -> Ring displays the updated 76% battery from Trends/lastGoodRingBattery!
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_battery_stats").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_battery_level").performScrollTo().assertTextContains("76", substring = true)
            assertTrue(
                "Ring must not show empty battery text when Trends/lastGoodRingBattery has readings",
                composeRule.onAllNodesWithTag("ring_battery_empty").fetchSemanticsNodes().isEmpty()
            )
        }
    }
}
