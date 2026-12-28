package local.example.raavu

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.os.ParcelFileDescriptor
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToKey
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.compose.ui.test.swipeRight
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.PhoneIdentityStatus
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
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.Calendar
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/**
 * End-to-end Android 16 emulator UI tests for Part 3a (Today screen):
 * all 4 moments, earlier day switching (picker, swipe, TalkBack), fold persistence across restart,
 * score points & metric explainer sheets, all 6 empty/error states, configuration change/rotation,
 * 200% text scale, corrected sleep times, and midnight rollover + time-zone change.
 */
@RunWith(AndroidJUnit4::class)
class TodayScreenEmulatorTest {
    companion object {
        private const val SAMPLE_DAY = "2026-11-16"
        private const val TIME_ZONE_CHICAGO = "America/Chicago"
        private const val TIME_ZONE_KOLKATA = "Asia/Kolkata"
        private const val SWIFT_REF_EPOCH_OFFSET_SECONDS = 978_307_200L
    }

    @get:Rule
    val composeRule = createEmptyComposeRule()

    private val tempArtifacts = mutableListOf<File>()

    @Before
    fun setUp() {
        TodayTestOverrides.reset()
        runShellCommand("wm dismiss-keyguard")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupDefaultSyncFiles(context)
    }

    @After
    fun tearDown() {
        TodayTestOverrides.reset()
        runShellCommand("settings put system font_scale 1.0")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupDefaultSyncFiles(context)
        tempArtifacts.forEach { it.deleteRecursively() }
        tempArtifacts.clear()
    }

    private fun cleanupDefaultSyncFiles(context: Context) {
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        listOf(
            syncDb,
            File("${syncDb.absolutePath}-wal"),
            File("${syncDb.absolutePath}-shm"),
            File(context.filesDir, "raavu-sync-state.json"),
            File(context.filesDir, "sleep-times.json")
        ).forEach { it.delete() }
        RaavuSyncHost.resetAndReconfigure(context)
        RaavuSyncHost.engineClient.setPretendRingMode(enabled = false, fastPace = false)
        RaavuSyncHost.engineClient.resetPretendRing()
    }

    private fun runShellCommand(command: String): String {
        val pfd = InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)
        return ParcelFileDescriptor.AutoCloseInputStream(pfd).bufferedReader().use { it.readText() }
    }

    private fun unixSeconds(year: Int, month: Int, day: Int, hour: Int, minute: Int, tzId: String): Long {
        val cal = Calendar.getInstance(TimeZone.getTimeZone(tzId))
        cal.set(year, month - 1, day, hour, minute, 0)
        cal.set(Calendar.MILLISECOND, 0)
        return cal.timeInMillis / 1000L
    }

    private fun seedTempSampleDb(context: Context, throughDay: String = SAMPLE_DAY): File {
        val dir = File(context.filesDir, "today-ui-test-${UUID.randomUUID()}").apply { mkdirs() }
        tempArtifacts.add(dir)
        val dbFile = File(dir, "sample-today-ui.db")
        val res = RaavuSyncHost.engineClient.seedSampleDatabase(dbFile.absolutePath, throughDay)
        assertTrue("Failed to seed synthetic sample DB: $res", res is EngineResult.Success)
        return dbFile
    }

    private fun writeSyncedStateFile(
        context: Context,
        syncUnix: Long,
        stepsReadUnix: Long,
        wakeMinute: Int = 7 * 60 + 30,
        hasRing: Boolean = true,
        phoneHasData: Boolean = true,
        openCards: String = ""
    ) {
        val identity = AndroidKeyStoreIdentity()
        val bindingTag = (identity.status() as PhoneIdentityStatus.Available).bindingTag
        val stateObj = JSONObject().apply {
            put("schemaVersion", 1)
            put("wakeMinute", wakeMinute)
            put("phoneHasData", phoneHasData)
            put("openCards", openCards)
            if (hasRing) {
                put("phoneBindingTag", bindingTag)
                put("ringName", "R09 pretend (works)")
                put("pinnedRing", JSONObject().put("peripheralID", UUID.randomUUID().toString()))
                put("zoneOpen", false)
            }
            if (phoneHasData) {
                put(
                    "lastSync",
                    JSONObject().apply {
                        put("atUnixSeconds", syncUnix.toDouble())
                        put("battery", 78)
                        put("batteryAtUnixSeconds", syncUnix.toDouble())
                        put("rows", 120)
                    }
                )
                put(
                    "syncLog",
                    JSONObject().apply {
                        put("lastGoodSync", (syncUnix - SWIFT_REF_EPOCH_OFFSET_SECONDS).toDouble())
                        put("lastFullSync", (syncUnix - SWIFT_REF_EPOCH_OFFSET_SECONDS).toDouble())
                        put("stepsReadAt", (stepsReadUnix - SWIFT_REF_EPOCH_OFFSET_SECONDS).toDouble())
                        put("yesterdaysStepsReadAt", (syncUnix - SWIFT_REF_EPOCH_OFFSET_SECONDS).toDouble())
                    }
                )
            }
        }
        File(context.filesDir, "raavu-sync-state.json").writeText(stateObj.toString())
        val reinit = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Expected state reconfigure to succeed: $reinit", reinit is EngineResult.Success)
    }

    private fun awaitInitialLoad(scenario: ActivityScenario<MainActivity>) {
        var latch: CountDownLatch? = null
        scenario.onActivity { latch = it.loadLatch }
        assertNotNull("Expected loadLatch", latch)
        assertTrue("MainActivity did not finish initial load within 15s", latch!!.await(15, TimeUnit.SECONDS))
    }

    @Test
    fun allFourMomentsRenderExpectedCardsAndNightToggleWorks() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val syncUnix = unixSeconds(2026, 11, 16, 7, 42, TIME_ZONE_CHICAGO)
        val stepsReadUnix = unixSeconds(2026, 11, 16, 13, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = syncUnix, stepsReadUnix = stepsReadUnix)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.use24HourClockOverride = true
        TodayTestOverrides.useImperialUnitsOverride = false

        // 1. Morning (08:30): "Good morning", hero visible, Last night auto-open, Readiness folded.
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_picker_button").performScrollTo().assertTextContains("Good morning", substring = true)
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo().assertTextContains("99", substring = true)
            composeRule.onNodeWithTag("hero_score_Sleep").performScrollTo().assertTextContains("97", substring = true)
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
            composeRule.onNodeWithText("Sleep stages").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("fold_less_night").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            assertTrue(
                "Readiness should start folded in Morning",
                composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty()
            )
        }

        // 2. Day (14:00): "This afternoon", Steps so far + DayRibbon first, hero folded as "This morning".
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 14, 0, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_steps_now_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_picker_button").performScrollTo().assertTextContains("This afternoon", substring = true)
            composeRule.onNodeWithTag("today_steps_now_card").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_hero")
            composeRule.onNodeWithTag("morning_scores_folded").performScrollTo().assertIsDisplayed().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
        }

        // 3. Evening (19:30): "This evening", Your day, Tonight, Ring battery, hero folded.
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 19, 30, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_your_day_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_picker_button").performScrollTo().assertTextContains("This evening", substring = true)
            composeRule.onNodeWithTag("today_your_day_card").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_lightsOut")
            composeRule.onNodeWithTag("today_tonight_card").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_battery")
            composeRule.onNodeWithTag("today_battery_row").performScrollTo().assertIsDisplayed()
        }

        // 4. Night (01:00): dim "Good night" page -> tap "Show today's numbers" -> tap "Back to Good night".
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 1, 0, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_night_page").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Good night").performScrollTo().assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())

            composeRule.onNodeWithTag("show_numbers_button").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("back_to_night_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_yourDay")
            composeRule.onNodeWithTag("today_your_day_card").performScrollTo().assertIsDisplayed()

            composeRule.onNodeWithTag("today_list").performScrollToKey("back_to_night")
            composeRule.onNodeWithTag("back_to_night_button").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_night_page").fetchSemanticsNodes().isNotEmpty()
            }
        }
    }

    @Test
    fun dayPickerSwipeTodayJumpAndTalkBackCustomActionNavigateEarlierDays() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("day_picker_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("Good morning", substring = true)
            assertTrue(composeRule.onAllNodesWithTag("jump_today_button").fetchSemanticsNodes().isEmpty())

            // 1. Open Day Picker sheet and pick Yesterday (2026-11-15).
            composeRule.onNodeWithTag("day_picker_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("day_choice_2026-11-15").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_choice_2026-11-15").performClick()
            composeRule.waitUntil(5_000L) {
                var selected = ""
                scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                selected == "2026-11-15"
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("Yesterday", substring = true)
            composeRule.onNodeWithTag("jump_today_button").assertIsDisplayed()

            // 2. Swipe right -> moves back one earlier day (2026-11-14).
            composeRule.onNodeWithTag("today_screen").performTouchInput {
                swipeRight(startX = width * 0.25f, endX = width * 0.85f)
            }
            composeRule.waitUntil(15_000L) {
                var selected = ""
                scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                selected == "2026-11-14"
            }

            // 3. Swipe left -> moves forward back to 2026-11-15.
            composeRule.onNodeWithTag("today_screen").performTouchInput {
                swipeLeft(startX = width * 0.85f, endX = width * 0.25f)
            }
            composeRule.waitUntil(15_000L) {
                var selected = ""
                scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                selected == "2026-11-15"
            }

            // 4. TalkBack custom action "Previous day" on day_picker_button moves to 2026-11-14.
            val headerNode = composeRule.onNodeWithTag("day_picker_button").fetchSemanticsNode()
            val customActions = headerNode.config[SemanticsActions.CustomActions]
            val prevAction = customActions.firstOrNull { it.label == "Previous day" }
            assertNotNull("Expected TalkBack 'Previous day' custom action", prevAction)
            assertNotNull("Expected TalkBack 'Next day' custom action", customActions.firstOrNull { it.label == "Next day" })
            composeRule.runOnUiThread {
                assertTrue(prevAction!!.action.invoke())
            }
            composeRule.waitUntil(5_000L) {
                var selected = ""
                scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                selected == "2026-11-14"
            }

            // 5. Tap "Today" jump button -> returns to 2026-11-16 ("Good morning").
            composeRule.onNodeWithTag("jump_today_button").performClick()
            composeRule.waitUntil(5_000L) {
                var selected = ""
                scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                selected == SAMPLE_DAY
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("Good morning", substring = true)
            assertTrue(composeRule.onAllNodesWithTag("jump_today_button").fetchSemanticsNodes().isEmpty())
        }
    }

    @Test
    fun foldUnfoldPersistsAcrossActivityRestart() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        // Session 1: Readiness starts folded -> tap to unfold -> verify open + persisted on disk.
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_list").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            assertTrue(composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty())

            composeRule.onNodeWithTag("today_slot_Readiness").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("How Readiness works").performScrollTo().assertIsDisplayed()
        }

        val stateFile = File(context.filesDir, "raavu-sync-state.json")
        assertTrue("Expected raavu-sync-state.json written on fold toggle", stateFile.isFile)
        val persistedOpen = JSONObject(stateFile.readText()).optString("openCards")
        assertTrue("Expected Readiness persisted in openCards, got: '$persistedOpen'", persistedOpen.contains("Readiness"))

        // Session 2 (fresh Activity launch): Readiness is STILL open; tap "Show less" to fold again.
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_list").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            composeRule.onNodeWithTag("fold_less_Readiness").performScrollTo().assertIsDisplayed()

            composeRule.onNodeWithTag("fold_less_Readiness").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty()
            }
        }
        val persistedAfterFold = JSONObject(stateFile.readText()).optString("openCards")
        assertFalse("Expected Readiness removed from openCards after folding", persistedAfterFold.contains("Readiness"))
    }

    @Test
    fun scorePointsSheetAndMetricExplainerSheetOpenAndDismissCleanly() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }

            // 1. Score points sheet ("Why this score?").
            composeRule.onNodeWithTag("why_this_score_button").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("score_points_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("of 100 points", substring = true).performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("Done").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("score_points_sheet").fetchSemanticsNodes().isEmpty()
            }

            // 2. Metric explainer sheet (tap Readiness hero score).
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_hero")
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("metric_explainer_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("What it is").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("For general wellness only. Not a medical device.", substring = true)
                .performScrollTo()
                .assertIsDisplayed()
            composeRule.onNodeWithText("Done").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("metric_explainer_sheet").fetchSemanticsNodes().isEmpty()
            }
        }
    }

    @Test
    fun allSixEmptyAndErrorStatesRenderWithoutCrashing() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        // 1. no_ring: shows first-setup message and "Set up my ring" button that switches to Ring tab.
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("empty_action_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Your scores show here once you have set up a ring.").assertIsDisplayed()
            composeRule.onNodeWithTag("empty_action_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
            }
        }

        // 2. no_data_yet: ring is saved, DB is empty, not syncing -> empty card with no action button.
        val syncUnix = unixSeconds(2026, 11, 16, 7, 42, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = syncUnix, stepsReadUnix = syncUnix, hasRing = true, phoneHasData = false)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_empty_state").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity {
                assertEquals("no_data_yet", it.lastTodaySnapshot?.emptyState)
                assertFalse(it.lastTodaySnapshot?.emptySpinning ?: true)
            }
            assertTrue(composeRule.onAllNodesWithTag("empty_action_button").fetchSemanticsNodes().isEmpty())
        }

        // 3. first_sync_running: pretend ring syncing on empty DB shows spinning empty state.
        cleanupDefaultSyncFiles(context)
        val pretendOn = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = false)
        assertTrue("Expected pretend ring mode on: $pretendOn", pretendOn is EngineResult.Success)
        RaavuSyncHost.engineClient.resetPretendRing()
        RaavuSyncHost.startSearch()
        val searchDeadline = System.currentTimeMillis() + 10_000L
        while (System.currentTimeMillis() < searchDeadline &&
            (RaavuSyncHost.latestStatus?.isFinding != false || (RaavuSyncHost.latestStatus?.candidates?.size ?: 0) < 3)
        ) {
            Thread.sleep(30L)
        }
        val worksId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("(works)") }.peripheralId
        RaavuSyncHost.chooseRing(worksId, confirmed = false)
        try {
            val syncingDeadline = System.currentTimeMillis() + 10_000L
            while (System.currentTimeMillis() < syncingDeadline && RaavuSyncHost.latestStatus?.isSyncing != true) {
                Thread.sleep(30L)
            }
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                awaitInitialLoad(scenario)
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("today_empty_state").fetchSemanticsNodes().isNotEmpty() ||
                        composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
                }
                scenario.onActivity {
                    val snap = it.lastTodaySnapshot
                    assertNotNull("Expected snapshot during first sync", snap)
                    if (snap!!.emptyState != null) {
                        assertEquals("first_sync_running", snap.emptyState)
                        assertTrue("Expected spinning indicator during first sync", snap.emptySpinning)
                    }
                }
            }
        } finally {
            RaavuSyncHost.cancelSync()
            val stopDeadline = System.currentTimeMillis() + 10_000L
            while (System.currentTimeMillis() < stopDeadline && RaavuSyncHost.latestStatus?.isSyncing == true) {
                Thread.sleep(30L)
            }
            cleanupDefaultSyncFiles(context)
        }

        // 4. calibrating: 1-night DB renders hero with "Calibrating" badge and vitals calibrating notice.
        val calibratingDb = seedTempSampleDb(context, SAMPLE_DAY)
        SQLiteDatabase.openDatabase(calibratingDb.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.execSQL("DELETE FROM samples WHERE ts < '2026-11-16T00:00'")
            db.execSQL("DELETE FROM sleep_stages WHERE session NOT IN (SELECT start FROM sleep_sessions WHERE wake_day = '2026-11-16')")
            db.execSQL("DELETE FROM sleep_sessions WHERE wake_day != '2026-11-16'")
        }
        TodayTestOverrides.dbPathOverride = calibratingDb.absolutePath
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity {
                assertTrue("Expected calibrating hero short notice", !it.lastTodaySnapshot?.hero?.calibratingShort.isNullOrBlank())
            }
            composeRule.onNodeWithText("Calibrating", substring = true).performScrollTo().assertIsDisplayed()
        }

        // 5. newer_version: PRAGMA user_version = 99 shows newer-version banner with NO spinner.
        val newerDir = File(context.filesDir, "newer-db-${UUID.randomUUID()}").apply { mkdirs() }
        tempArtifacts.add(newerDir)
        val newerDb = File(newerDir, "ring-newer.db")
        SQLiteDatabase.openOrCreateDatabase(newerDb, null).use { db ->
            db.execSQL("PRAGMA user_version = 99")
        }
        TodayTestOverrides.dbPathOverride = newerDb.absolutePath
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithText("newer version of Raavu", substring = true).fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("newer version of Raavu", substring = true).assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("today_empty_state").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("today_loading_skeleton").fetchSemanticsNodes().isEmpty())
        }

        // 6. cannot_open_data: unreadable directory path shows notice without crashing.
        val unreadableDir = File(context.filesDir, "unreadable-db-dir-${UUID.randomUUID()}").apply { mkdirs() }
        tempArtifacts.add(unreadableDir)
        TodayTestOverrides.dbPathOverride = unreadableDir.absolutePath
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_empty_state").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Couldn't read your ring data", substring = true).assertIsDisplayed()
        }
    }

    @Test
    fun configurationChangePreservesSelectedDayAndTab() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("day_picker_button").fetchSemanticsNodes().isNotEmpty()
            }

            // Pick Yesterday (2026-11-15) and recreate activity (simulates rotation/config change).
            composeRule.onNodeWithTag("day_picker_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("day_choice_2026-11-15").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_choice_2026-11-15").performClick()
            composeRule.waitUntil(5_000L) {
                var sel = ""
                scenario.onActivity { sel = it.lastTodaySnapshot?.selectedIso ?: "" }
                sel == "2026-11-15"
            }

            scenario.recreate()
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("day_picker_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("Yesterday", substring = true)

            // Switch to Ring tab and recreate again -> Ring tab stays selected.
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.recreate()
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_tab_screen").assertIsDisplayed()
        }
    }

    @Test
    fun twoHundredPercentTextScaleRendersTodayAndRingWithoutCrash() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        runShellCommand("settings put system font_scale 2.0")
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                awaitInitialLoad(scenario)
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("day_picker_button").performScrollTo().assertIsDisplayed()
                composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo().assertIsDisplayed()
                composeRule.onNodeWithTag("hero_score_Sleep").performScrollTo().assertIsDisplayed()
                composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
                composeRule.onNodeWithText("Last night").performScrollTo().assertIsDisplayed()

                composeRule.onNodeWithTag("tab_ring").performClick()
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("btn_search").performScrollTo().assertIsDisplayed()
            }
        } finally {
            runShellCommand("settings put system font_scale 1.0")
        }
    }

    @Test
    fun correctedSleepTimesUpdateScoreAndShowReadOnlyNoticeOnEmulator() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)

        val uncorrectedRes = RaavuSyncHost.engineClient.dayScores(dbFile.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO)
        assertTrue(uncorrectedRes is EngineResult.Success)
        val uncorrectedSleep = (uncorrectedRes as EngineResult.Success).data.sleep

        // Write sleep-times.json beside the DB trimming ~2 hours off the start of 2026-11-16's sleep.
        val sleepTimesFile = File(dbFile.parentFile, "sleep-times.json")
        sleepTimesFile.writeText(
            """{"kind":"raavu-sleep-times","schema":1,"nights":{"$SAMPLE_DAY":{"start":"2026-11-16T01:30"}}}"""
        )

        val correctedRes = RaavuSyncHost.engineClient.dayScores(dbFile.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO)
        assertTrue(correctedRes is EngineResult.Success)
        val correctedSleep = (correctedRes as EngineResult.Success).data.sleep
        assertNotNull("Expected non-null corrected Sleep score", correctedSleep)
        assertNotEquals("Expected corrected sleep times to change Sleep score", uncorrectedSleep, correctedSleep)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("hero_score_Sleep").performScrollTo()
                .assertTextContains(correctedSleep.toString(), substring = true)

            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
            composeRule.onNodeWithTag("corrected_sleep_notice")
                .performScrollTo()
                .assertIsDisplayed()
                .assertTextContains("You corrected these times", substring = true)
        }
    }

    @Test
    fun midnightRolloverAndTimeZoneChangeUpdateTodayAndMoment() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, "2026-11-17")

        val controlledNow = AtomicLong(unixSeconds(2026, 11, 16, 23, 55, TIME_ZONE_CHICAGO))
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { controlledNow.get() }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                var today = ""
                scenario.onActivity { today = it.lastTodaySnapshot?.todayIso ?: "" }
                today == "2026-11-16"
            }

            // 1. Advance past midnight in America/Chicago (23:55 -> 00:05) -> today rolls to 2026-11-17.
            controlledNow.set(unixSeconds(2026, 11, 17, 0, 5, TIME_ZONE_CHICAGO))
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = true) }
            composeRule.waitUntil(10_000L) {
                var today = ""
                var selected = ""
                scenario.onActivity {
                    today = it.lastTodaySnapshot?.todayIso ?: ""
                    selected = it.lastTodaySnapshot?.selectedIso ?: ""
                }
                today == "2026-11-17" && selected == "2026-11-17"
            }

            // 2. Time-zone jump at 2026-11-16 23:30 UTC:
            //    America/Chicago = 2026-11-16 17:30 (Day moment) -> Asia/Kolkata = 2026-11-17 05:00 (Night moment).
            controlledNow.set(unixSeconds(2026, 11, 16, 23, 30, "UTC"))
            TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = true) }
            composeRule.waitUntil(10_000L) {
                var snapDay = ""
                var snapMoment = ""
                scenario.onActivity {
                    snapDay = it.lastTodaySnapshot?.todayIso ?: ""
                    snapMoment = it.lastTodaySnapshot?.moment ?: ""
                }
                snapDay == "2026-11-16" && snapMoment == "day"
            }

            TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_KOLKATA
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = true) }
            composeRule.waitUntil(10_000L) {
                var snapDay = ""
                var snapMoment = ""
                scenario.onActivity {
                    snapDay = it.lastTodaySnapshot?.todayIso ?: ""
                    snapMoment = it.lastTodaySnapshot?.moment ?: ""
                }
                snapDay == "2026-11-17" && snapMoment == "night"
            }
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("today_night_page").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Good night").assertIsDisplayed()
        }
    }
}
