package local.example.raavu

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.graphics.Color as AndroidColor
import android.os.ParcelFileDescriptor
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToKey
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.compose.ui.test.swipeLeft
import androidx.compose.ui.test.swipeRight
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.PhoneIdentityStatus
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.SyncStatus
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
import org.junit.Assert.assertNull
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
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * End-to-end Android 16 emulator UI tests for Part 3a (Today screen):
 * all 4 moments, earlier day switching (picker, swipe, double-swipe, TalkBack), fold persistence
 * across restart, score points & metric explainer sheets (including survival across rotation),
 * all 6 empty/error states + empty day in populated history, ordinary tick vs tab return moment
 * refresh, overnight restart, Good night in light mode (status bar + footer + swipe/day nav),
 * 200% text scale (including Today/Ring bottom bar labels), TalkBack labels, corrected sleep times,
 * and midnight rollover + time-zone change.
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
     * Avoids starting a test when fewer than [minSecondsLeft] seconds remain before Android's
     * wall-clock :00 minute boundary (or in the first 2 seconds while the :00 tick is settling).
     * While startup ticks are now guarded in `MainActivity.onClockOrZoneChanged`, a real wall-clock
     * `:00` `Intent.ACTION_TIME_TICK` after initial load intentionally triggers `enqueueTodayReload()`
     * to refresh "Synced …" times, which can add an expected extra reload during post-startup
     * generation-counting assertions (e.g. `liveSyncStageAdvancesInTodayHeaderWithoutExtraDatabaseReads`).
     * `ordinaryMinuteTickHoldsMomentWhileReturningFromRingRefreshesMoment` still tests the tick
     * directly via `onClockOrZoneChanged(false)`.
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
        restoreFontScale(initialFontScale)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupDefaultSyncFiles(context)
        tempArtifacts.forEach { it.deleteRecursively() }
        tempArtifacts.clear()
    }

    private fun readCurrentFontScale(): String? {
        val raw = runShellCommand("settings get system font_scale").trim()
        return raw.takeIf { it.isNotEmpty() && it != "null" }
    }

    private fun restoreFontScale(original: String?) {
        if (original != null) {
            runShellCommand("settings put system font_scale $original")
        } else {
            runShellCommand("settings delete system font_scale")
        }
        val expected = original?.toFloatOrNull() ?: 1.0f
        waitForFontScale(expected)
    }

    private fun waitForFontScale(target: Float, timeoutMs: Long = 5_000L) {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (kotlin.math.abs(context.resources.configuration.fontScale - target) < 0.15f) {
                return
            }
            Thread.sleep(30L)
        }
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

        // 1. Morning (08:30): "Good morning", hero visible, Last night auto-open with NO "Show less" (Point 11).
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
            assertTrue(
                "Point 11: Last night must NOT show 'Show less' while Morning holds it open",
                composeRule.onAllNodesWithTag("fold_less_night").fetchSemanticsNodes().isEmpty()
            )
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            assertTrue(
                "Readiness should start folded in Morning",
                composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty()
            )
        }

        // 2. Day (14:00): "This afternoon", Steps so far + DayRibbon key + active hours first, hero folded as "This morning".
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 14, 0, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_steps_now_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_picker_button").performScrollTo().assertTextContains("This afternoon", substring = true)
            composeRule.onNodeWithTag("today_steps_now_card").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("hours with movement", substring = true).performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_hero")
            composeRule.onNodeWithTag("morning_scores_folded").performScrollTo().assertIsDisplayed().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
        }

        // 3. Evening (19:30): "This evening", Your day (matching YourDayCard with Activity in progress ellipsis), Tonight, Battery.
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 19, 30, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_your_day_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_picker_button").performScrollTo().assertTextContains("This evening", substring = true)
            composeRule.onNodeWithTag("today_your_day_card").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("Activity, in progress").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_lightsOut")
            composeRule.onNodeWithTag("today_tonight_card").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_battery")
            composeRule.onNodeWithTag("today_battery_row").performScrollTo().assertIsDisplayed()
        }

        // 4. Night (01:00): dim "Good night" page with footer -> tap "Show today's numbers" -> tap "Back to Good night".
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 1, 0, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_night_page").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Good night").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("night_footer")
            composeRule.onNodeWithTag("night_footer").assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())

            composeRule.onNodeWithTag("today_list").performScrollToKey("night_page")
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
    fun ordinaryMinuteTickHoldsMomentWhileReturningFromRingRefreshesMoment() {
        // Point 4 (C3): open at 10:59 (Morning), advance to 11:01 -> ordinary tick keeps Morning;
        // switching to Ring tab and returning to Today refreshes moment to Day ("This afternoon").
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val controlledNow = AtomicLong(unixSeconds(2026, 11, 16, 10, 59, TIME_ZONE_CHICAGO))
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { controlledNow.get() }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("day_picker_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("Good morning", substring = true)

            // Advance clock across 11:00 boundary and fire an ordinary minute tick (forceRefreshMoment = false).
            controlledNow.set(unixSeconds(2026, 11, 16, 11, 1, TIME_ZONE_CHICAGO))
            val prevGen = run {
                var g = 0L
                scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                g
            }
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = false) }
            composeRule.waitUntil(10_000L) {
                var g = 0L
                scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                g > prevGen
            }
            scenario.onActivity {
                assertEquals("Ordinary minute tick must keep held Morning moment", "morning", it.lastTodaySnapshot?.moment)
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("Good morning", substring = true)

            // Point 4: Pull to refresh must ALSO keep the held Morning moment (must NOT shift to Day under the reader's finger!).
            val genBeforePull = run {
                var g = 0L
                scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                g
            }
            scenario.onActivity { it.triggerPullToRefreshForTest() }
            composeRule.waitUntil(10_000L) {
                var g = 0L
                scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                g > genBeforePull
            }
            scenario.onActivity {
                assertEquals("Point 4: Pull to refresh must keep held Morning moment", "morning", it.lastTodaySnapshot?.moment)
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("Good morning", substring = true)

            // Leave Today for Ring tab, then return to Today -> moment re-reads as Day ("This afternoon")!
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(10_000L) {
                var m = ""
                scenario.onActivity { m = it.lastTodaySnapshot?.moment ?: "" }
                m == "day"
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("This afternoon", substring = true)
        }
    }

    @Test
    fun overnightRestartOpensNewTodayAndClosesNightAndMorningStates() {
        // Point 3: "Today" is saved as today (not a fixed date). Recreating on the next day opens
        // on the new day with night numbers and morning scores closed, while rotating on the same day
        // preserves them.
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
            // Reveal numbers on 2026-11-16 night, then unfold "This morning".
            composeRule.onNodeWithTag("show_numbers_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("back_to_night_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_2026-11-16_hero")
            composeRule.onNodeWithTag("morning_scores_folded").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }

            // Same-day recreate (rotation) preserves revealed numbers and opened morning scores.
            scenario.recreate()
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("back_to_night_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_2026-11-16_hero")
            composeRule.onNodeWithTag("today_hero_card").assertIsDisplayed()

            // Overnight recreate (clock now 2026-11-17 01:00): opens on 2026-11-17 with BOTH
            // nightNumbersDay AND morningOpen reset (Addition E: fails if either reset is removed!).
            controlledNow.set(unixSeconds(2026, 11, 17, 1, 0, TIME_ZONE_CHICAGO))
            scenario.recreate()
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                var today = ""
                var sel = ""
                scenario.onActivity {
                    today = it.lastTodaySnapshot?.todayIso ?: ""
                    sel = it.lastTodaySnapshot?.selectedIso ?: ""
                }
                today == "2026-11-17" && sel == "2026-11-17"
            }
            scenario.onActivity {
                assertEquals("Addition E: nightNumbersDay must reset to null on overnight restart", null, it.currentNightNumbersDay)
                assertFalse("Addition E: morningOpen must reset to false on overnight restart", it.isMorningOpen)
            }
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_night_page").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Good night").assertIsDisplayed()

            // Reveal numbers on the new day -> "This morning" MUST start folded (fails if morningOpen wasn't reset!).
            composeRule.onNodeWithTag("show_numbers_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("back_to_night_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_2026-11-17_hero")
            composeRule.onNodeWithTag("morning_scores_folded").performScrollTo().assertIsDisplayed()
            assertTrue(
                "Addition E: Morning scores must stay folded after overnight restart until tapped",
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty()
            )
        }
    }

    @Test
    fun dayPickerSwipeFastDoubleSwipeTodayJumpAndTalkBackNavigateEarlierDays() {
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

            // 1. Point 2 (C4) & Point 19: Even with a 450 ms load delay (simulating a slower device),
            // while the first day switch is in flight the old day's cards are hidden from TalkBack
            // (`today_hero_card` absent from semantics) and touches on them are blocked, while the
            // header stays reachable and a second rapid right swipe still lands 2 days back on
            // 2026-11-14 without accidentally opening any sheet!
            TodayTestOverrides.loadDelayMs = 450L
            try {
                composeRule.onNodeWithTag("today_screen").performTouchInput {
                    swipeRight(startX = width * 0.25f, endX = width * 0.85f)
                }
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty()
                }
                composeRule.onNodeWithTag("day_picker_button").assertIsDisplayed()
                composeRule.onNodeWithTag("today_screen").performTouchInput {
                    swipeRight(startX = width * 0.25f, endX = width * 0.85f)
                }
                composeRule.waitUntil(15_000L) {
                    var selected = ""
                    scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                    selected == "2026-11-14"
                }
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
                }
                assertTrue(
                    "Horizontal day swipe must not accidentally trigger metric explainer sheet",
                    composeRule.onAllNodesWithTag("metric_explainer_sheet").fetchSemanticsNodes().isEmpty()
                )
                assertTrue(
                    "Horizontal day swipe must not accidentally trigger score points sheet",
                    composeRule.onAllNodesWithTag("score_points_sheet").fetchSemanticsNodes().isEmpty()
                )
            } finally {
                TodayTestOverrides.loadDelayMs = 0L
            }

            // 2. Swipe left -> moves forward to 2026-11-15 ("Yesterday").
            composeRule.onNodeWithTag("today_screen").performTouchInput {
                swipeLeft(startX = width * 0.85f, endX = width * 0.25f)
            }
            composeRule.waitUntil(15_000L) {
                var selected = ""
                scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                selected == "2026-11-15"
            }
            composeRule.onNodeWithTag("day_picker_button").assertTextContains("Yesterday", substring = true)
            composeRule.onNodeWithTag("jump_today_button").assertIsDisplayed()

            // 2b. Point 1 (reverse swipe through pending Today): With Yesterday (2026-11-15) on screen
            // and a 450 ms load delay, ask for Today (2026-11-16) via Today button and immediately
            // swipe right before Today arrives -> MUST stay on 2026-11-15, NOT skip to 2026-11-14!
            TodayTestOverrides.loadDelayMs = 450L
            try {
                val genBeforeReverse = run {
                    var g = 0L
                    scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                    g
                }
                composeRule.onNodeWithTag("jump_today_button").performClick()
                composeRule.onNodeWithTag("today_screen").performTouchInput {
                    swipeRight(startX = width * 0.25f, endX = width * 0.85f)
                }
                composeRule.waitUntil(15_000L) {
                    var g = 0L
                    scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                    g > genBeforeReverse
                }
                scenario.onActivity {
                    assertEquals(
                        "Point 1: Swiping back while Today is loading must land on Yesterday (2026-11-15), not skip to 2026-11-14",
                        "2026-11-15",
                        it.lastTodaySnapshot?.selectedIso
                    )
                }
            } finally {
                TodayTestOverrides.loadDelayMs = 0L
            }

            // 3. TalkBack custom action "Previous day" on day_picker_button moves to 2026-11-14.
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

            // 4. Open Day Picker sheet and pick Yesterday (2026-11-15).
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
    fun goodNightInLightModeSetsLightStatusIconsAndKeepsFooterAndDayNavigation() {
        // Points 13 & 20: Good night while phone is in light mode uses light status bar icons
        // (`isAppearanceLightStatusBars == false`), keeps footer visible, and lets user swipe/pick
        // an earlier day without revealing numbers first.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.forceDarkTheme = false
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 1, 0, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_night_page").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.waitForIdle()

            // Point 20: Status bar icons must be light (not dark) on the dark Good night page!
            composeRule.waitUntil(5_000L) {
                val lightIcons = AtomicBoolean(true)
                scenario.onActivity { activity ->
                    val controller = WindowCompat.getInsetsController(activity.window, activity.window.decorView)
                    lightIcons.set(controller.isAppearanceLightStatusBars)
                }
                !lightIcons.get()
            }

            // Point 13: Footer and day navigation are present on Good night.
            composeRule.onNodeWithTag("night_day_picker_button").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("night_footer")
            composeRule.onNodeWithTag("night_footer").assertIsDisplayed()

            // Swiping right from Good night navigates cleanly to Yesterday (2026-11-15) and restores dark status icons!
            composeRule.onNodeWithTag("today_screen").performTouchInput {
                swipeRight(startX = width * 0.25f, endX = width * 0.85f)
            }
            composeRule.waitUntil(15_000L) {
                var sel = ""
                scenario.onActivity { sel = it.lastTodaySnapshot?.selectedIso ?: "" }
                sel == "2026-11-15"
            }
            composeRule.waitUntil(5_000L) {
                val lightIcons = AtomicBoolean(false)
                scenario.onActivity { activity ->
                    val controller = WindowCompat.getInsetsController(activity.window, activity.window.decorView)
                    lightIcons.set(controller.isAppearanceLightStatusBars)
                }
                lightIcons.get()
            }
        }
    }

    @Test
    fun foldUnfoldPersistsAcrossActivityRestart() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        // Session 1:
        // (a) Point 2: Start a delayed reload, tap Readiness open while the read is waiting/in flight,
        //     let the read land (verifying generation advanced), and assert Readiness stays OPEN!
        // (b) Addition A: Tap Sleep open and IMMEDIATELY close Activity #1 WITHOUT waiting for the
        //     state file on disk -> FoldPersistence must survive onDestroy() and save it!
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_list").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            assertTrue(composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty())

            TodayTestOverrides.loadDelayMs = 450L
            try {
                val genBefore = run {
                    var g = 0L
                    scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                    g
                }
                scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = false) }
                composeRule.onNodeWithTag("today_slot_Readiness").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isNotEmpty()
                }
                // Wait for the waiting read to land -> must NOT discard the read AND must NOT undo Readiness!
                composeRule.waitUntil(15_000L) {
                    var g = 0L
                    scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                    g > genBefore
                }
                composeRule.onNodeWithTag("fold_less_Readiness").performScrollTo().assertIsDisplayed()
                composeRule.onNodeWithText("How Readiness works").performScrollTo().assertIsDisplayed()
            } finally {
                TodayTestOverrides.loadDelayMs = 0L
            }

            // Addition A: Tap Sleep open and close Activity IMMEDIATELY without polling the file first!
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Sleep")
            composeRule.onNodeWithTag("today_slot_Sleep").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("fold_less_Sleep").fetchSemanticsNodes().isNotEmpty()
            }
        }

        // Session 2 (fresh Activity launch immediately after Session 1 closed):
        // Both Readiness and Sleep MUST be open (Addition A: FoldPersistence survived onDestroy!).
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_list").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            composeRule.onNodeWithTag("fold_less_Readiness").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Sleep")
            composeRule.onNodeWithTag("fold_less_Sleep").performScrollTo().assertIsDisplayed()

            val stateFile = File(context.filesDir, "raavu-sync-state.json")
            assertTrue("Expected raavu-sync-state.json written on fold toggle", stateFile.isFile)
            val persistedOpen = JSONObject(stateFile.readText()).optString("openCards")
            assertTrue("Expected Readiness persisted in openCards, got: '$persistedOpen'", persistedOpen.contains("Readiness"))
            assertTrue("Expected Sleep persisted in openCards without pre-close wait, got: '$persistedOpen'", persistedOpen.contains("Sleep"))

            // Addition A (rotation): Tap "Show less" on Readiness and IMMEDIATELY recreate() without waiting for disk!
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            composeRule.onNodeWithTag("fold_less_Readiness").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty()
            }
            scenario.recreate()
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_list").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            assertTrue(
                "Addition A: Fold tapped right before recreate() must stay folded after rotation",
                composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty()
            )
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Sleep")
            composeRule.onNodeWithTag("fold_less_Sleep").performScrollTo().assertIsDisplayed()
        }
        val stateFile = File(context.filesDir, "raavu-sync-state.json")
        val persistedAfterFold = JSONObject(stateFile.readText()).optString("openCards")
        assertFalse("Expected Readiness removed from openCards after folding", persistedAfterFold.contains("Readiness"))
    }

    @Test
    fun scorePointsSheetAndMetricExplainerSheetOpenSurviveRotationAndOnlyHeroOffersPoints() {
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

            // 1. Score points sheet ("Why this score?"): shows Total + footer, survives rotation!
            composeRule.onNodeWithTag("why_this_score_button").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("score_points_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Total").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("of 100 points", substring = true).performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("For general wellness only. Not a medical device.", substring = true)
                .performScrollTo()
                .assertIsDisplayed()

            // Recreate (rotation) -> score points sheet stays open!
            scenario.recreate()
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("score_points_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Done").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("score_points_sheet").fetchSemanticsNodes().isEmpty()
            }

            // 2. Point 21: Detail cards (e.g. Sleep) do NOT show "Why this score?".
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Sleep")
            composeRule.onNodeWithTag("today_slot_Sleep").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("fold_less_Sleep").fetchSemanticsNodes().isNotEmpty()
            }
            assertEquals(
                "Only the top Hero card may show 'Why this score?' (not detail cards)",
                0,
                composeRule.onAllNodes(
                    hasText("Why this score?") and hasAnyAncestor(hasTestTag("today_slot_Sleep"))
                ).fetchSemanticsNodes().size
            )

            // 3. Metric explainer sheet (tap Readiness hero score).
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_hero")
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("metric_explainer_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("What it is").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("Done").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("metric_explainer_sheet").fetchSemanticsNodes().isEmpty()
            }
        }
    }

    @Test
    fun talkBackLabelsAndActionsMatchAccessibilityRules() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 14, 0, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_steps_now_card").fetchSemanticsNodes().isNotEmpty()
            }

            // Point 24: Day header announces full date ("Mon, 16 Nov" / "Mon, Nov 16"), not just "This afternoon".
            val headerDesc = composeRule.onNodeWithTag("day_picker_button")
                .fetchSemanticsNode().config[SemanticsProperties.ContentDescription].joinToString(" ")
            assertTrue(
                "Expected full date in Day header TalkBack label, got: '$headerDesc'",
                headerDesc.contains("Mon") && headerDesc.contains("Nov") && headerDesc.contains("16") &&
                    !headerDesc.contains("This afternoon")
            )

            // Point 24: Folded morning row says that it is folded.
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_hero")
            val foldedDesc = composeRule.onNodeWithTag("morning_scores_folded")
                .fetchSemanticsNode().config[SemanticsProperties.ContentDescription].joinToString(" ")
            assertTrue("Expected 'folded' in folded morning TalkBack label, got: '$foldedDesc'", foldedDesc.contains("folded"))

            // Open morning hero -> Readiness button names ONLY Readiness (Sleep & Activity not repeated).
            composeRule.onNodeWithTag("morning_scores_folded").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("hero_score_Readiness").fetchSemanticsNodes().isNotEmpty()
            }
            val readinessDesc = composeRule.onNodeWithTag("hero_score_Readiness")
                .fetchSemanticsNode().config[SemanticsProperties.ContentDescription].joinToString(" ")
            assertTrue("Readiness button must name Readiness: '$readinessDesc'", readinessDesc.contains("Readiness"))
            assertFalse("Readiness button must NOT repeat Sleep: '$readinessDesc'", readinessDesc.contains("Sleep"))
            assertFalse("Readiness button must NOT repeat Activity: '$readinessDesc'", readinessDesc.contains("Activity"))
        }

        // Point 15 (C9): On a 1-day calibrating DB (empty comparisonLines), Readiness has NO dead long-press action!
        val oneNightDb = seedTempSampleDb(context, SAMPLE_DAY)
        SQLiteDatabase.openDatabase(oneNightDb.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.execSQL("DELETE FROM samples WHERE ts < '2026-11-16T00:00'")
            db.execSQL("DELETE FROM sleep_stages WHERE session NOT IN (SELECT start FROM sleep_sessions WHERE wake_day = '2026-11-16')")
            db.execSQL("DELETE FROM sleep_sessions WHERE wake_day != '2026-11-16'")
        }
        TodayTestOverrides.dbPathOverride = oneNightDb.absolutePath
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("hero_score_Readiness").fetchSemanticsNodes().isNotEmpty()
            }
            val readinessNode = composeRule.onNodeWithTag("hero_score_Readiness").fetchSemanticsNode()
            assertFalse(
                "Point 15: Must NOT register a dead OnLongClick when comparisonLines is empty",
                SemanticsActions.OnLongClick in readinessNode.config
            )
        }
    }

    @Test
    fun allEmptyErrorStatesAndEmptyDayInPopulatedHistoryRenderWithoutCrashing() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        // 1. no_ring: shows first-setup message, footer, and "Set up my ring" button that switches to Ring tab.
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("empty_action_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Your scores show here once you have set up a ring.").assertIsDisplayed()
            composeRule.onNodeWithText("For general wellness only. Not a medical device.", substring = true)
                .performScrollTo()
                .assertIsDisplayed()
            composeRule.onNodeWithTag("empty_action_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
            }
        }

        // 2. no_data_yet: ring is saved, DB is empty, not syncing -> empty card + footer with no action button.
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
            composeRule.onNodeWithText("For general wellness only. Not a medical device.", substring = true)
                .performScrollTo()
                .assertIsDisplayed()
        }

        // 3. first_sync_running: pretend ring syncing on empty DB preserves "Keep it close to the phone." + footer.
        // Launch MainActivity while ring-debug.db is still empty so Activity launch overhead does not
        // consume the ~1.4s window before PretendRingLink's first sync writes early steps on a slow CI emulator.
        cleanupDefaultSyncFiles(context)
        val pretendFast = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
        assertTrue("Expected pretend ring mode on: $pretendFast", pretendFast is EngineResult.Success)
        RaavuSyncHost.engineClient.resetPretendRing()
        RaavuSyncHost.startSearch()
        val searchDeadline = System.currentTimeMillis() + 20_000L
        while (System.currentTimeMillis() < searchDeadline &&
            (RaavuSyncHost.latestStatus?.isFinding != false || (RaavuSyncHost.latestStatus?.candidates?.size ?: 0) < 3)
        ) {
            Thread.sleep(30L)
        }
        val worksId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("(works)") }.peripheralId
        // Switch to normal slow pace before choosing so first_sync_running stays visible while syncing.
        val pretendSlow = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = false)
        assertTrue("Expected slow pretend pace: $pretendSlow", pretendSlow is EngineResult.Success)
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                awaitInitialLoad(scenario)
                composeRule.waitUntil(10_000L) {
                    var state: String? = null
                    scenario.onActivity { state = it.lastTodaySnapshot?.emptyState }
                    state == "no_ring"
                }

                RaavuSyncHost.chooseRing(worksId, confirmed = false)
                var firstSyncSnap: local.example.raavu.engine.TodayPageSnapshot? = null
                composeRule.waitUntil(15_000L) {
                    scenario.onActivity {
                        val s = it.lastTodaySnapshot
                        if (s != null && s.emptyState == "first_sync_running") {
                            firstSyncSnap = s
                        }
                    }
                    firstSyncSnap != null
                }
                val snap = firstSyncSnap!!
                assertEquals("first_sync_running", snap.emptyState)
                assertTrue("Expected spinning indicator during first sync", snap.emptySpinning)
                assertTrue(
                    "Expected 'Keep it close to the phone.' during first sync",
                    snap.emptyMessage?.contains("Keep it close to the phone.") == true
                )
            }
        } finally {
            RaavuSyncHost.cancelSync()
            val stopDeadline = System.currentTimeMillis() + 10_000L
            while (System.currentTimeMillis() < stopDeadline && RaavuSyncHost.latestStatus?.isSyncing == true) {
                Thread.sleep(30L)
            }
            cleanupDefaultSyncFiles(context)
        }

        // 4. Empty day in populated history (DB ends 2026-11-16, clock is 2026-11-17 09:00): no invented scores!
        val popDb = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = popDb.absolutePath
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 17, 9, 0, TIME_ZONE_CHICAGO) }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity {
                val snap = it.lastTodaySnapshot!!
                assertEquals("2026-11-17", snap.selectedIso)
                assertFalse("Empty day in populated history must have hasData=false", snap.hasData)
                assertEquals(null, snap.scoreCards["Readiness"]?.score)
                assertEquals(null, snap.scoreCards["Sleep"]?.score)
            }
        }

        // 5. calibrating: 1-night DB renders hero with "Calibrating" badge and vitals calibrating notice.
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }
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

        // 6. newer_version: PRAGMA user_version = 99 shows newer-version banner + footer with NO spinner.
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

        // 7. cannot_open_data: unreadable directory path shows notice without crashing.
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
    fun twoHundredPercentTextScaleRendersTodayEveningAndBottomBarLabelsWithoutTruncation() {
        // Points 15 & 24: verify Morning, Evening, ScorePointsSheet title + Done, and bottom bar
        // labels "Today" and "Ring" are not cut off or ellipsized at 200% text scale, restoring
        // the original system font_scale afterwards.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val syncUnix = unixSeconds(2026, 11, 16, 7, 42, TIME_ZONE_CHICAGO)
        val stepsReadUnix = unixSeconds(2026, 11, 16, 13, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = syncUnix, stepsReadUnix = stepsReadUnix)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        val originalScale = readCurrentFontScale()
        runShellCommand("settings put system font_scale 2.0")
        waitForFontScale(2.0f)
        assertTrue(
            "Expected emulator font_scale to reach 2.0 before launch, got ${context.resources.configuration.fontScale}",
            context.resources.configuration.fontScale >= 1.85f
        )
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                awaitInitialLoad(scenario)
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("day_picker_button").performScrollTo().assertIsDisplayed()
                composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo().assertIsDisplayed()
                composeRule.onNodeWithTag("hero_score_Sleep").performScrollTo().assertIsDisplayed()

                // Verify bottom bar labels "Today", "Trends", and "Ring" are NOT cut off or overflowing at 200%!
                for (tabTag in listOf("tab_today", "tab_trends", "tab_ring")) {
                    val labelTag = "${tabTag}_label"
                    val labelNode = composeRule.onNodeWithTag(labelTag, useUnmergedTree = true).fetchSemanticsNode()
                    val tabNode = composeRule.onNodeWithTag(tabTag).fetchSemanticsNode()
                    val layouts = mutableListOf<androidx.compose.ui.text.TextLayoutResult>()
                    val action = labelNode.config[SemanticsActions.GetTextLayoutResult].action
                    assertTrue("Expected text layout for $labelTag", action?.invoke(layouts) == true && layouts.isNotEmpty())
                    val layout = layouts.first()
                    assertEquals("Bottom bar label $labelTag must stay on one line at 200%", 1, layout.lineCount)
                    assertFalse(
                        "Bottom bar label $labelTag must not overflow horizontally at 200% (size=${layout.size}, lineRight=${layout.getLineRight(0)}, bounds=${labelNode.boundsInRoot})",
                        layout.didOverflowWidth
                    )
                    assertFalse("Bottom bar label $labelTag must not be ellipsized at 200%", layout.isLineEllipsized(0))
                    assertTrue(
                        "Bottom bar label $labelTag bounds (${labelNode.boundsInRoot}) must sit inside tab (${tabNode.boundsInRoot})",
                        labelNode.boundsInRoot.left >= tabNode.boundsInRoot.left - 1f &&
                            labelNode.boundsInRoot.right <= tabNode.boundsInRoot.right + 1f
                    )
                }

                // Verify ScorePointsSheet title + Done button fit at 200%.
                composeRule.onNodeWithTag("why_this_score_button").performScrollTo().performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("score_points_sheet").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithText("Readiness 99").assertIsDisplayed()
                composeRule.onNodeWithText("Done").assertIsDisplayed().performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("score_points_sheet").fetchSemanticsNodes().isEmpty()
                }

                composeRule.onNodeWithTag("tab_ring").performClick()
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("btn_sync").performScrollTo().assertIsDisplayed()
            }

            // Also verify Evening at 200% text scale renders cleanly.
            TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 19, 30, TIME_ZONE_CHICAGO) }
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                awaitInitialLoad(scenario)
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("today_your_day_card").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("today_your_day_card").performScrollTo().assertIsDisplayed()
            }
        } finally {
            restoreFontScale(originalScale)
        }
    }

    @Test
    fun correctedSleepTimesUpdateScoreAndShowReadOnlyNoticeOnEmulator() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)

        val uncorrectedRes = RaavuSyncHost.engineClient.dayScores(dbFile.absolutePath, SAMPLE_DAY, TIME_ZONE_CHICAGO)
        assertTrue(uncorrectedRes is EngineResult.Success)
        val uncorrectedSleep = (uncorrectedRes as EngineResult.Success).data.sleep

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

            // 1. Point 9: With an earlier day (2026-11-15) open on 2026-11-16 23:55 in America/Chicago,
            //    advancing past midnight to 2026-11-17 00:05 MUST move to the new Today (2026-11-17)!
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

            // 1b. Addition F (Honolulu sequence): Open 2026-11-16 explicitly in Chicago after midnight
            //     (2026-11-17 00:05 Chicago), then switch to Pacific/Honolulu where 2026-11-16 IS today,
            //     then cross the next midnight in Honolulu -> MUST move to 2026-11-17!
            composeRule.onNodeWithTag("today_screen").performTouchInput {
                swipeRight(startX = width * 0.25f, endX = width * 0.85f)
            }
            composeRule.waitUntil(10_000L) {
                var selected = ""
                scenario.onActivity { selected = it.lastTodaySnapshot?.selectedIso ?: "" }
                selected == "2026-11-16"
            }
            // Same UTC instant (2026-11-17 06:05 UTC) is 2026-11-16 20:05 in Pacific/Honolulu -> 2026-11-16 is Today!
            TodayTestOverrides.timeZoneIdOverride = "Pacific/Honolulu"
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = true) }
            composeRule.waitUntil(10_000L) {
                var today = ""
                var selected = ""
                scenario.onActivity {
                    today = it.lastTodaySnapshot?.todayIso ?: ""
                    selected = it.lastTodaySnapshot?.selectedIso ?: ""
                }
                today == "2026-11-16" && selected == "2026-11-16"
            }
            // Advance past Honolulu midnight (2026-11-17 00:05 Pacific/Honolulu) -> MUST roll to 2026-11-17!
            controlledNow.set(unixSeconds(2026, 11, 17, 0, 5, "Pacific/Honolulu"))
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

    @Test
    fun firstStartFailureShowsPlainWordsAndPullRetriesFullStartup() {
        // Point 10: When the very first start fails before initialization, Today shows plain words
        // (no raw technical error), and pulling to refresh retries the full startup so Today loads
        // and sets `initialLoadDone == true` (allowing later syncs and reloads to refresh Today).
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }
        TodayTestOverrides.failTempDirOnce = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_load_error").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Couldn't read your ring data just now. Pull down to try again.")
                .assertIsDisplayed()
            assertTrue(
                "Point 10: Raw error detail must NOT be shown under first-read error message",
                composeRule.onAllNodesWithText("Simulated", substring = true).fetchSemanticsNodes().isEmpty()
            )
            assertTrue(
                "Point 10: Raw error code must NOT be shown under first-read error message",
                composeRule.onAllNodesWithText("temp_dir_failed", substring = true).fetchSemanticsNodes().isEmpty()
            )
            scenario.onActivity {
                assertFalse("initialLoadDone must stay false after failed startup", it.isInitialLoadDone)
            }

            // Pull to refresh retries full startup cleanly!
            scenario.onActivity { it.triggerPullToRefreshForTest() }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity {
                assertTrue("Point 10: Full startup retry must set initialLoadDone = true", it.isInitialLoadDone)
                assertEquals(SAMPLE_DAY, it.lastTodaySnapshot?.selectedIso)
            }

            // Verify subsequent reloads work after recovery.
            val genAfterRecovery = run {
                var g = 0L
                scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                g
            }
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = false) }
            composeRule.waitUntil(10_000L) {
                var g = 0L
                scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: 0L }
                g > genAfterRecovery
            }
        }
    }

    @Test
    fun liveSyncStageAdvancesInTodayHeaderWithoutExtraDatabaseReads() {
        // Point 3: Once Today has data, live sync stages advance in Today's header subtitle from
        // live SyncStatus without issuing a new database read for every stage tick.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val tempSeed = seedTempSampleDb(context, SAMPLE_DAY)
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        tempSeed.copyTo(syncDb, overwrite = true)
        val reinit = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Expected reconfigure on seeded ring-debug.db: $reinit", reinit is EngineResult.Success)
        assertTrue("Expected hasData=true on seeded ring-debug.db", (reinit as EngineResult.Success).data.hasData)

        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 14, 0, TIME_ZONE_CHICAGO) }

        val pretendFast = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
        assertTrue("Expected pretend mode on: $pretendFast", pretendFast is EngineResult.Success)
        RaavuSyncHost.engineClient.resetPretendRing()
        RaavuSyncHost.startSearch()
        val searchDeadline = System.currentTimeMillis() + 20_000L
        while (System.currentTimeMillis() < searchDeadline &&
            (RaavuSyncHost.latestStatus?.isFinding != false || (RaavuSyncHost.latestStatus?.candidates?.size ?: 0) < 3)
        ) {
            Thread.sleep(30L)
        }
        val worksId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("(works)") }.peripheralId

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("day_picker_button").fetchSemanticsNodes().isNotEmpty()
            }
            try {
                val genBeforeSync = run {
                    var g = -1L
                    scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: -1L }
                    g
                }
                RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = false)
                RaavuSyncHost.chooseRing(worksId, confirmed = false)

                // Wait until the sync-start read (`isSyncing == true`) is actually applied on the
                // page, then group strictly by `dataGeneration` (sampling only once that
                // `dataGeneration`'s entry read is on the page) and assert ZERO extra DB reads
                // across EVERY sample in every observed `dataGeneration` bucket, with >= 3 distinct
                // live stages in one constant `dataGeneration` bucket.
                composeRule.waitUntil(15_000L) {
                    var ready = false
                    scenario.onActivity { activity ->
                        val st = activity.lastSyncStatus
                        val g = activity.lastTodaySnapshot?.snapshotGeneration ?: -1L
                        ready = st != null &&
                            st.isSyncing &&
                            activity.lastAppliedIsSyncing &&
                            activity.lastAppliedDataGeneration == st.dataGeneration &&
                            g > genBeforeSync
                    }
                    val nodes = composeRule.onAllNodesWithTag("day_header_subtitle").fetchSemanticsNodes()
                    val text = nodes.firstOrNull()?.config?.getOrElse(SemanticsProperties.Text) { emptyList() }
                        ?.joinToString("") ?: ""
                    ready && (text.contains("Checking") || text.contains("Reading"))
                }
                val observedByDataGen = LinkedHashMap<Int, MutableList<Pair<String, Long>>>()
                val deadline = System.currentTimeMillis() + 25_000L
                var matchedBucket: List<Pair<String, Long>>? = null
                while (System.currentTimeMillis() < deadline && matchedBucket == null) {
                    val nodes = composeRule.onAllNodesWithTag("day_header_subtitle").fetchSemanticsNodes()
                    val text = nodes.firstOrNull()?.config?.getOrElse(SemanticsProperties.Text) { emptyList() }
                        ?.joinToString("") ?: ""
                    if (text.contains("Checking") || text.contains("Reading")) {
                        var snapGen = -1L
                        var dataGen = -1
                        var entryReadOnPage = false
                        scenario.onActivity { activity ->
                            val st = activity.lastSyncStatus
                            if (st != null && st.isSyncing && activity.lastAppliedIsSyncing) {
                                dataGen = st.dataGeneration
                                snapGen = activity.lastTodaySnapshot?.snapshotGeneration ?: -1L
                                entryReadOnPage = (activity.lastAppliedDataGeneration == dataGen) && snapGen > genBeforeSync
                            }
                        }
                        if (entryReadOnPage && dataGen >= 0) {
                            val list = observedByDataGen.getOrPut(dataGen) { mutableListOf() }
                            if (list.none { it.first == text }) {
                                list.add(text to snapGen)
                            }
                            if (list.size >= 3) {
                                matchedBucket = list
                            }
                        }
                    }
                    Thread.sleep(60L)
                }
                assertNotNull(
                    "Expected Today header to advance across at least 3 distinct live sync stages at constant dataGeneration once the start-of-sync read is on the page, observed: $observedByDataGen",
                    matchedBucket
                )
                for ((dataGen, samples) in observedByDataGen) {
                    val uniqueSnapGens = samples.map { it.second }.distinct()
                    assertEquals(
                        "Live sync stage ticks at constant dataGeneration=$dataGen must trigger ZERO extra DB reads (observed=$samples)",
                        1,
                        uniqueSnapGens.size
                    )
                }
            } finally {
                RaavuSyncHost.cancelSync()
                val stopDeadline = System.currentTimeMillis() + 10_000L
                while (System.currentTimeMillis() < stopDeadline && RaavuSyncHost.latestStatus?.isSyncing == true) {
                    Thread.sleep(30L)
                }
            }
        }
    }

    @Test
    fun ringTabDisabledCancelButtonLooksVisiblyDimmedInLightMode() {
        // Point 11: In the Ring tab when idle, Cancel is disabled and its label must be dimmed
        // (not rendered at full inkPrimary strength like enabled OutlinedButtons).
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val syncUnix = unixSeconds(2026, 11, 16, 7, 42, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = syncUnix, stepsReadUnix = syncUnix, hasRing = true, phoneHasData = true)

        TodayTestOverrides.forceDarkTheme = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("btn_cancel").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("btn_cancel").performScrollTo().assertIsNotEnabled()
            composeRule.onNodeWithTag("btn_forget").performScrollTo().assertIsDisplayed()

            fun minInteriorLuminance(tag: String): Float {
                val bmp = composeRule.onNodeWithTag(tag).captureToImage().asAndroidBitmap()
                var minLuma = 1.0f
                val xStart = (bmp.width * 0.15f).toInt()
                val xEnd = (bmp.width * 0.85f).toInt()
                val yStart = (bmp.height * 0.25f).toInt()
                val yEnd = (bmp.height * 0.75f).toInt()
                for (y in yStart until yEnd) {
                    for (x in xStart until xEnd) {
                        val px = bmp.getPixel(x, y)
                        val r = AndroidColor.red(px) / 255f
                        val g = AndroidColor.green(px) / 255f
                        val b = AndroidColor.blue(px) / 255f
                        val luma = 0.2126f * r + 0.7152f * g + 0.0722f * b
                        if (luma < minLuma) minLuma = luma
                    }
                }
                return minLuma
            }

            val forgetMinLuma = minInteriorLuminance("btn_forget")
            val cancelMinLuma = minInteriorLuminance("btn_cancel")
            assertTrue(
                "Enabled Forget button text should render at full dark ink strength (minLuma=$forgetMinLuma)",
                forgetMinLuma < 0.25f
            )
            assertTrue(
                "Point 11: Disabled Cancel button text must look visibly dimmed, not full strength (cancelMinLuma=$cancelMinLuma, forgetMinLuma=$forgetMinLuma)",
                cancelMinLuma > 0.45f
            )
        }
    }

    @Test
    fun halfFailedStartWithReadableHistoryRetriesSyncInitOnPullAndEnablesSearchAndSync() {
        // Round 3 Point 1: Sync host fails once (`state_store_error`) while ring history is readable ->
        // Today still shows the readable page, Ring shows the error with Search & Sync disabled.
        // Once the corrupt state file is replaced with a valid state (saved ring), pulling on Today
        // retries sync init, keeps the readable page on screen, clears the error, and makes BOTH
        // Search and Sync enabled and working on the Ring tab!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val stateFile = File(context.filesDir, "raavu-sync-state.json")
        stateFile.writeText("{not valid json")
        val failedInit = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Expected corrupt state file to fail sync host init: $failedInit", failedInit is EngineResult.Failure)

        val tempSeed = seedTempSampleDb(context, SAMPLE_DAY)
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        listOf(
            syncDb,
            File("${syncDb.absolutePath}-wal"),
            File("${syncDb.absolutePath}-shm")
        ).forEach { it.delete() }
        tempSeed.copyTo(syncDb, overwrite = true)

        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            // Readable Today page IS displayed despite sync host failing!
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo().assertTextContains("99", substring = true)
            scenario.onActivity {
                assertTrue("Readable history page must have loaded", it.isInitialPageLoaded)
                assertFalse("Sync host init failed, so isSyncInitialized must be false", it.isSyncInitialized)
                assertEquals("state_store_error", it.lastSyncInitError?.code)
            }

            // Ring tab currently shows the error and has Search & Sync disabled.
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_sync_message").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("btn_search").assertIsNotEnabled()
            composeRule.onNodeWithTag("btn_sync").assertIsNotEnabled()

            // Return to Today, fix the state file (with a saved ring), and pull to refresh!
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            val seededSyncUnix = minOf(
                unixSeconds(2026, 11, 16, 7, 42, TIME_ZONE_CHICAGO),
                System.currentTimeMillis() / 1000L - 3600L
            )
            val identity = AndroidKeyStoreIdentity()
            val bindingTag = (identity.status() as PhoneIdentityStatus.Available).bindingTag
            val validState = JSONObject().apply {
                put("schemaVersion", 1)
                put("wakeMinute", 7 * 60 + 30)
                put("phoneHasData", true)
                put("phoneBindingTag", bindingTag)
                put("ringName", "R09 pretend (works)")
                put("pinnedRing", JSONObject().put("peripheralID", UUID.randomUUID().toString()))
                put("zoneOpen", false)
                put(
                    "lastSync",
                    JSONObject().apply {
                        put("atUnixSeconds", seededSyncUnix.toDouble())
                        put("battery", 78)
                        put("batteryAtUnixSeconds", seededSyncUnix.toDouble())
                        put("rows", 120)
                    }
                )
            }
            stateFile.writeText(validState.toString())

            // Pull to refresh retries the failed sync init while keeping the readable Today page!
            scenario.onActivity { it.triggerPullToRefreshForTest() }
            composeRule.waitUntil(10_000L) {
                var recovered = false
                scenario.onActivity {
                    recovered = it.isSyncInitialized && it.lastSyncInitError == null && it.lastSyncStatus?.hasRing == true
                }
                recovered
            }
            composeRule.onNodeWithTag("today_hero_card").assertIsDisplayed()

            val preSyncStatus = RaavuSyncHost.latestStatus!!
            val preSyncGeneration = preSyncStatus.dataGeneration
            assertEquals(120, preSyncStatus.lastSync?.rows)
            assertEquals(seededSyncUnix.toDouble(), preSyncStatus.lastSync?.atUnixSeconds ?: -1.0, 0.001)

            // Switch to Ring tab: init error is gone, and BOTH Search and Sync are enabled!
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_sync_message").fetchSemanticsNodes().isEmpty()
            }
            composeRule.onNodeWithTag("btn_sync").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("btn_search").performScrollTo().assertIsDisplayed()
            val syncEnabled = composeRule.onNodeWithTag("btn_sync").fetchSemanticsNode().config.let {
                SemanticsProperties.Disabled !in it
            }
            val searchEnabled = composeRule.onNodeWithTag("btn_search").fetchSemanticsNode().config.let {
                SemanticsProperties.Disabled !in it
            }
            assertTrue("Round 3 Point 1: Sync button must be enabled after pull recovers sync init", syncEnabled)
            assertTrue("Round 3 Point 1: Search button must be enabled after pull recovers sync init", searchEnabled)

            // Prove Search, Choose + Confirm transfer, and a follow-up Sync button transfer all
            // actually complete against the pretend ring (strictly newer lastSync & generation).
            fun isNodeEnabled(tag: String): Boolean {
                val nodes = composeRule.onAllNodesWithTag(tag).fetchSemanticsNodes()
                return nodes.isNotEmpty() && SemanticsProperties.Disabled !in nodes.first().config
            }

            val pretendOn = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
            assertTrue("Expected pretend mode enabled after recovery: $pretendOn", pretendOn is EngineResult.Success)
            composeRule.waitUntil(10_000L) {
                var readyForSearch = false
                scenario.onActivity {
                    val st = it.lastSyncStatus
                    readyForSearch = st != null && st.pretendRingEnabled && !st.isFinding && !st.isSyncing
                }
                readyForSearch && isNodeEnabled("btn_search")
            }
            composeRule.onNodeWithTag("btn_search").performScrollTo().assertIsEnabled().performClick()
            composeRule.waitUntil(15_000L) {
                var searchDone = false
                scenario.onActivity {
                    val st = it.lastSyncStatus
                    searchDone = st != null && st.candidates.size == 3 && !st.isFinding && !st.isSyncing
                }
                searchDone
            }
            val worksId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("(works)") }.peripheralId
            composeRule.waitUntil(5_000L) {
                isNodeEnabled("ring_candidate_$worksId")
            }
            composeRule.onNodeWithTag("ring_candidate_$worksId").performScrollTo().assertIsEnabled().performClick()
            composeRule.waitUntil(5_000L) {
                var confirmingOnActivity = false
                scenario.onActivity { confirmingOnActivity = it.lastSyncStatus?.confirmingPeripheralId == worksId }
                confirmingOnActivity && isNodeEnabled("ring_confirm_positive")
            }
            composeRule.onNodeWithTag("ring_confirm_positive").assertIsEnabled().performClick()
            // Wait until the confirm sync has completed AND MainActivity + Compose UI have received
            // the idle state (confirm dialog gone and btn_sync re-enabled before tapping Sync).
            composeRule.waitUntil(25_000L) {
                var uiDone = false
                scenario.onActivity {
                    val st = it.lastSyncStatus
                    val ls = st?.lastSync
                    uiDone = st != null &&
                        !st.isFinding &&
                        !st.isSyncing &&
                        st.confirmingPeripheralId == null &&
                        st.hasRing &&
                        st.pretendRingEnabled &&
                        st.syncProblemCode == null &&
                        st.dataGeneration > preSyncGeneration &&
                        ls != null &&
                        ls.atUnixSeconds > seededSyncUnix.toDouble()
                }
                uiDone &&
                    composeRule.onAllNodesWithTag("ring_confirm_dialog").fetchSemanticsNodes().isEmpty() &&
                    isNodeEnabled("btn_sync")
            }
            val afterConfirm = run {
                var st: SyncStatus? = null
                scenario.onActivity { st = it.lastSyncStatus }
                st!!
            }
            assertTrue(
                "Confirm sync must record a newer lastSync time than seeded $seededSyncUnix",
                (afterConfirm.lastSync?.atUnixSeconds ?: 0.0) > seededSyncUnix.toDouble()
            )
            assertTrue(
                "Confirm sync must advance dataGeneration past $preSyncGeneration",
                afterConfirm.dataGeneration > preSyncGeneration
            )
            assertTrue(
                "Confirm sync must write fresh rows beyond seeded 120 (got ${afterConfirm.lastSync?.rows})",
                (afterConfirm.lastSync?.rows ?: 0) > 120
            )

            // Also tap Sync directly (once btn_sync itself is enabled), verify a brand-new sync
            // actually starts after the tap, and wait for it to finish with a newer lastSync time.
            val afterConfirmAt = afterConfirm.lastSync!!.atUnixSeconds
            val revBeforeSecondSync = afterConfirm.revision
            val sawSecondSyncStart = AtomicBoolean(false)
            val secondSyncListener: (SyncStatus) -> Unit = { st ->
                if (st.revision > revBeforeSecondSync && st.isSyncing) {
                    sawSecondSyncStart.set(true)
                }
            }
            RaavuSyncHost.addListener(secondSyncListener)
            try {
                composeRule.onNodeWithTag("btn_sync").performScrollTo().assertIsEnabled().performClick()
                composeRule.waitUntil(10_000L) {
                    sawSecondSyncStart.get()
                }
                composeRule.waitUntil(25_000L) {
                    val st = RaavuSyncHost.latestStatus
                    val ls = st?.lastSync
                    st != null &&
                        !st.isFinding &&
                        !st.isSyncing &&
                        st.hasRing &&
                        st.syncProblemCode == null &&
                        st.revision > revBeforeSecondSync &&
                        ls != null &&
                        ls.atUnixSeconds > afterConfirmAt
                }
            } finally {
                RaavuSyncHost.removeListener(secondSyncListener)
            }
            assertTrue("Tapping Sync must start a new sync after recovery", sawSecondSyncStart.get())
        }
    }

    @Test
    fun minuteTickBeforeInitialStartupCompletesLeavesScoresAndDayConsistent() {
        // Part 3b first commit (Order 1): A minute tick arriving between runInitialStartup's
        // todayPage read and its UI callback must NOT supersede startup, clear lastScores at
        // loadLatch, or replace the sample day with the real wall clock date.
        val beforeUiLatch = CountDownLatch(1)
        val releaseUiLatch = CountDownLatch(1)
        TodayTestOverrides.autoSampleEnabled = true
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.onStartupBeforeUiCallback = {
            beforeUiLatch.countDown()
            releaseUiLatch.await(10, TimeUnit.SECONDS)
        }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            try {
                assertTrue(
                    "Expected startup worker to reach pre-UI-callback hook",
                    beforeUiLatch.await(15, TimeUnit.SECONDS)
                )
                // Inject an ordinary minute tick right in the gap before startup's UI callback runs.
                scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = false) }
            } finally {
                releaseUiLatch.countDown()
            }

            awaitInitialLoad(scenario)

            // Immediately at loadLatch, scores, snapshot, and startup flags MUST already be present!
            scenario.onActivity { activity ->
                val scores = activity.lastScores
                assertNotNull("Scores must not be absent at loadLatch after mid-startup tick", scores)
                assertEquals(97, scores?.sleep)
                assertEquals(99, scores?.readiness)
                assertEquals(92, scores?.activity)
                assertEquals(SAMPLE_DAY, activity.lastTodaySnapshot?.todayIso)
                assertEquals(SAMPLE_DAY, activity.lastTodaySnapshot?.selectedIso)
                assertTrue("isInitialPageLoaded must be true", activity.isInitialPageLoaded)
                assertTrue("isSyncInitialized must be true", activity.isSyncInitialized)
            }

            // Give any stray queued reload time to land and verify the sample day was NOT clobbered.
            Thread.sleep(600L)
            composeRule.waitForIdle()
            scenario.onActivity { activity ->
                assertEquals(
                    "Mid-startup tick must not replace sample day with real wall-clock date",
                    SAMPLE_DAY,
                    activity.lastTodaySnapshot?.selectedIso
                )
                assertEquals(SAMPLE_DAY, activity.lastTodaySnapshot?.todayIso)
            }
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo().assertTextContains("99", substring = true)
        }
    }

    @Test
    fun midnightBroadcastBeforeFirstStartupCallbackResetsRestoredEarlierDayToNewToday() {
        // Part 3b first commit (Order 1b — Codex Round 3) + Round 2 Small #9:
        // With an earlier day restored at 23:59:59 and the first startup result still queued,
        // a midnight date broadcast before the UI callback lands must reset selection to the
        // new Today AND hold the new day's sleep need minutes (never the pre-midnight day's).
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, "2026-11-17")
        // Keep nights from 2026-11-04 onward: SleepBalance looks at earlier nights (7..<35 days back),
        // so 2026-11-15 has only 5 earlier nights (Nov 04..08 -> default 480 min need) while
        // 2026-11-17 has 7 earlier nights (Nov 04..10 -> personal median need != 480 min).
        SQLiteDatabase.openDatabase(dbFile.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.execSQL("DELETE FROM sleep_sessions WHERE wake_day < '2026-11-04'")
            db.execSQL("DELETE FROM sleep_stages WHERE session < '2026-11-03T18:00:00'")
        }
        val preMidnightSec = unixSeconds(2026, 11, 16, 23, 59, TIME_ZONE_CHICAGO) + 59L
        val postMidnightSec = unixSeconds(2026, 11, 17, 0, 0, TIME_ZONE_CHICAGO) + 5L
        val preSnap = (
            RaavuSyncHost.engineClient.todayPage(
                storageDir = context.filesDir.absolutePath,
                dbPath = dbFile.absolutePath,
                dayIso = "2026-11-15",
                timeZoneId = TIME_ZONE_CHICAGO,
                nowUnixSeconds = preMidnightSec,
                momentNowUnixSeconds = preMidnightSec
            ) as EngineResult.Success
        ).data
        val postSnap = (
            RaavuSyncHost.engineClient.todayPage(
                storageDir = context.filesDir.absolutePath,
                dbPath = dbFile.absolutePath,
                dayIso = "2026-11-17",
                timeZoneId = TIME_ZONE_CHICAGO,
                nowUnixSeconds = postMidnightSec,
                momentNowUnixSeconds = postMidnightSec
            ) as EngineResult.Success
        ).data
        val expectedNeed15 = preSnap.momentSleepNeedMinutes
        val expectedNeed17 = postSnap.momentSleepNeedMinutes
        assertNotNull("Expected non-null sleep need on 2026-11-17", expectedNeed17)
        assertTrue(
            "Expected distinct sleep need minutes between 2026-11-15 ($expectedNeed15) and 2026-11-17 ($expectedNeed17)",
            expectedNeed15 != expectedNeed17
        )

        val controlledNow = AtomicLong(preMidnightSec)
        val beforeUiLatch = CountDownLatch(1)
        val releaseUiLatch = CountDownLatch(1)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.initialDayOverride = "2026-11-15"
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { controlledNow.get() }
        TodayTestOverrides.onStartupBeforeUiCallback = {
            beforeUiLatch.countDown()
            releaseUiLatch.await(10, TimeUnit.SECONDS)
        }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            try {
                assertTrue(
                    "Expected startup worker to reach pre-UI-callback hook",
                    beforeUiLatch.await(15, TimeUnit.SECONDS)
                )
                controlledNow.set(postMidnightSec)
                scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = true) }
            } finally {
                releaseUiLatch.countDown()
            }

            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                var today = ""
                var selected = ""
                var isToday = false
                var heldDay: String? = null
                var heldMinutes: Int? = null
                scenario.onActivity {
                    today = it.lastTodaySnapshot?.todayIso ?: ""
                    selected = it.lastTodaySnapshot?.selectedIso ?: ""
                    isToday = it.lastTodaySnapshot?.isToday == true
                    heldDay = it.currentHeldNeedDayIso
                    heldMinutes = it.currentHeldNeedMinutes
                }
                today == "2026-11-17" &&
                    selected == "2026-11-17" &&
                    isToday &&
                    heldDay == "2026-11-17" &&
                    heldMinutes == expectedNeed17
            }
        }
    }

    @Test
    fun minuteTickAfterFailedStartDoesNotBypassStartupOrSuppressLaterSyncUpdates() {
        // Part 3b first commit (Order 2): After a failed start (either TMPDIR failure or initial
        // todayPage failure), an ordinary minute tick must NOT silently read/show a page bypassing
        // startup or leave todaySnapshotState out of step with initialPageLoaded.
        val context = InstrumentationRegistry.getInstrumentation().targetContext

        // Part A: Failed TMPDIR startup (both syncInitialized and initialPageLoaded are false).
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }
        TodayTestOverrides.failTempDirOnce = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_load_error").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity { it.onClockOrZoneChanged(forceRefreshMoment = false) }
            Thread.sleep(600L)
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("today_load_error").assertIsDisplayed()
            scenario.onActivity { activity ->
                assertNull("Minute tick after failed TMPDIR start must not populate Today snapshot", activity.lastTodaySnapshot)
                assertFalse("initialPageLoaded must remain false before retry", activity.isInitialPageLoaded)
                assertFalse("isInitialLoadDone must remain false before retry", activity.isInitialLoadDone)
            }

            // Pull to refresh properly retries full startup and brings both flags into step.
            scenario.onActivity { it.triggerPullToRefreshForTest() }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity { activity ->
                assertTrue("Pull retry must set initialPageLoaded = true", activity.isInitialPageLoaded)
                assertTrue("Pull retry must set syncInitialized = true", activity.isSyncInitialized)
            }
        }

        // Part B: Failed initial todayPage while sync host succeeded (syncInitialized=true,
        // initialPageLoaded=false). A minute tick must not install an out-of-step page, and after
        // pull recovery a live pretend sync MUST advance Today's snapshotGeneration.
        TodayTestOverrides.reset()
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        listOf(
            syncDb,
            File("${syncDb.absolutePath}-wal"),
            File("${syncDb.absolutePath}-shm"),
            File(context.filesDir, "raavu-sync-state.json")
        ).forEach { it.delete() }
        dbFile.copyTo(syncDb, overwrite = true)
        val reinit = RaavuSyncHost.resetAndReconfigure(context)
        assertTrue("Expected reconfigure on seeded ring-debug.db: $reinit", reinit is EngineResult.Success)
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
            // Wait for the chained first sync to finish (not the intermediate readySnap emitted
            // right before firstSync starts, where hasRing==true && !isSyncing && lastSync==null).
            if (st != null && st.hasRing && !st.isSyncing && !st.isFinding && st.lastSync != null && st.hasData) {
                break
            }
            Thread.sleep(30L)
        }
        val afterFirstSync = RaavuSyncHost.latestStatus
        assertTrue(
            "Expected initial pretend first sync to finish with readings, got $afterFirstSync",
            afterFirstSync != null && afterFirstSync.hasRing && !afterFirstSync.isSyncing &&
                afterFirstSync.lastSync != null && afterFirstSync.hasData
        )

        TodayTestOverrides.autoSampleEnabled = false
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }
        TodayTestOverrides.failTodayPageOnce = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_load_error").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity { activity ->
                assertTrue("Sync host succeeded, so isSyncInitialized must be true", activity.isSyncInitialized)
                assertFalse("First todayPage failed, so isInitialPageLoaded must be false", activity.isInitialPageLoaded)
                activity.onClockOrZoneChanged(forceRefreshMoment = false)
            }
            Thread.sleep(600L)
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("today_load_error").assertIsDisplayed()
            scenario.onActivity { activity ->
                assertNull("Minute tick after failed todayPage must not silently populate snapshot", activity.lastTodaySnapshot)
                assertFalse("initialPageLoaded must stay false before retry", activity.isInitialPageLoaded)
            }

            // Pull recovers full startup; subsequent sync MUST advance Today's snapshotGeneration!
            scenario.onActivity { it.triggerPullToRefreshForTest() }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            val genAfterRecover = run {
                var g = -1L
                scenario.onActivity {
                    assertTrue(it.isInitialPageLoaded)
                    assertTrue(it.isSyncInitialized)
                    g = it.lastTodaySnapshot?.snapshotGeneration ?: -1L
                }
                g
            }
            assertTrue("Expected positive snapshotGeneration after recovery", genAfterRecover > 0L)

            val revBefore = RaavuSyncHost.latestStatus!!.revision
            RaavuSyncHost.startSync()
            composeRule.waitUntil(20_000L) {
                val st = RaavuSyncHost.latestStatus
                var g = -1L
                scenario.onActivity { g = it.lastTodaySnapshot?.snapshotGeneration ?: -1L }
                st != null && st.revision > revBefore && !st.isSyncing && g > genAfterRecover
            }
        }
    }

    @Test
    fun calibratingBannerLongPressSleepAndActivityAnd200PercentScoreRingAndSheetBounds() {
        // Round 2 follow-ups:
        // 1) Calibration banner displays on a short (<3 nights) history.
        // 2) Long-press on Sleep and Activity opens their comparison dialogs.
        // 3) At 200% fontScale on a narrow 320x640 screen, score text fits inside score_ring_box
        //    and points_sheet_title fits without overlapping Done.
        val context = InstrumentationRegistry.getInstrumentation().targetContext

        // 1. Calibrating DB (keep only last 2 days of sample history so Readiness is calibrating).
        val calDb = seedTempSampleDb(context, SAMPLE_DAY)
        SQLiteDatabase.openDatabase(calDb.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.execSQL("DELETE FROM sleep_sessions WHERE wake_day < '2026-11-15'")
            db.execSQL("DELETE FROM sleep_stages WHERE session < '2026-11-14T18:00:00'")
            db.execSQL("DELETE FROM samples WHERE ts < '2026-11-14T18:00:00'")
        }
        TodayTestOverrides.dbPathOverride = calDb.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("hero_calibrating_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("hero_calibrating_banner").performScrollTo().assertIsDisplayed()
        }

        // 2 & 3. Full sample DB at 200% fontScale: long-press Sleep & Activity, measure ring & sheet title bounds.
        val fullDb = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.reset()
        TodayTestOverrides.dbPathOverride = fullDb.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        val originalScale = readCurrentFontScale()
        runShellCommand("settings put system font_scale 2.0")
        waitForFontScale(2.0f)
        assertTrue(
            "Expected emulator font_scale >= 1.85 before launch, got ${context.resources.configuration.fontScale}",
            context.resources.configuration.fontScale >= 1.85f
        )
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                awaitInitialLoad(scenario)
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("hero_score_Readiness").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo()

                // Verify score ring text bounds fit cleanly inside the ring box at 200% fontScale.
                val ringBoxes = composeRule.onAllNodesWithTag("score_ring_box", useUnmergedTree = true).fetchSemanticsNodes()
                val ringTexts = composeRule.onAllNodesWithTag("score_ring_text", useUnmergedTree = true).fetchSemanticsNodes()
                assertTrue("Expected score ring boxes at 200%", ringBoxes.isNotEmpty())
                assertTrue("Expected score ring texts at 200%", ringTexts.isNotEmpty())
                val boxRect = ringBoxes.first().boundsInRoot
                val txtRect = ringTexts.first().boundsInRoot
                assertTrue(
                    "Score ring text ($txtRect) must fit horizontally inside ring box ($boxRect) at 200%",
                    txtRect.left >= boxRect.left && txtRect.right <= boxRect.right
                )
                assertTrue(
                    "Score ring text ($txtRect) must fit vertically inside ring box ($boxRect) at 200%",
                    txtRect.top >= boxRect.top && txtRect.bottom <= boxRect.bottom
                )

                // Open points sheet at 200% and verify title bounds do not overlap Done button.
                composeRule.onNodeWithTag("why_this_score_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("points_sheet_title").fetchSemanticsNodes().isNotEmpty()
                }
                val titleBounds = composeRule.onNodeWithTag("points_sheet_title").getUnclippedBoundsInRoot()
                val doneBounds = composeRule.onNodeWithText("Done").getUnclippedBoundsInRoot()
                assertTrue(
                    "Points sheet title ($titleBounds) must stay to the left of Done ($doneBounds) at 200%",
                    titleBounds.right <= doneBounds.left + 1.dp
                )
                composeRule.onNodeWithText("Done").performClick()
                composeRule.waitForIdle()

                // Long-press Sleep and Activity to open their comparison dialogs.
                composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_hero")
                composeRule.onNodeWithTag("hero_score_Sleep").performScrollTo().performTouchInput { longClick() }
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithText("About Sleep").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithText("Close").performClick()
                composeRule.waitForIdle()

                composeRule.onNodeWithTag("hero_score_Activity").performScrollTo().performTouchInput { longClick() }
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithText("About Activity").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithText("Close").performClick()
                composeRule.waitForIdle()
            }
        } finally {
            restoreFontScale(originalScale)
        }
    }

    @Test
    fun everyTodayInfoButtonOpensExpectedExplainerAndSleepStagesShowsNoYoursLine() {
        // Blocking 3: Every info button on Today opens its matching explainer with the right
        // "Yours" line — and "About Sleep stages" in Last night MUST show NO "Yours" line.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.alwaysOpenCards = true
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitInitialLoad(scenario)
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            val snap = run {
                var s: local.example.raavu.engine.TodayPageSnapshot? = null
                scenario.onActivity { s = it.lastTodaySnapshot }
                s!!
            }

            fun verifyOpenSheet(expectedTitle: String, expectedYoursLine: String?) {
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("explainer_sheet_title").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("explainer_sheet_title")
                    .assertTextContains(expectedTitle, substring = false)
                if (expectedYoursLine != null) {
                    composeRule.onNodeWithText("Yours").assertIsDisplayed()
                    composeRule.onNode(
                        hasText(expectedYoursLine, substring = false) and
                            hasAnyAncestor(hasTestTag("metric_explainer_sheet"))
                    ).assertIsDisplayed()
                } else {
                    assertTrue(
                        "Explainer '$expectedTitle' must NOT display a 'Yours' line",
                        composeRule.onAllNodesWithText("Yours").fetchSemanticsNodes().isEmpty()
                    )
                }
                composeRule.onNodeWithText("Done").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("metric_explainer_sheet").fetchSemanticsNodes().isEmpty()
                }
            }

            fun clickInTodayList(slotKey: String, matcher: androidx.compose.ui.test.SemanticsMatcher) {
                composeRule.onNodeWithTag("today_list").performScrollToKey(slotKey)
                composeRule.waitForIdle()
                var lastListBounds: androidx.compose.ui.geometry.Rect? = null
                var lastUnclipped: String = "none"
                repeat(20) {
                    val listBounds = composeRule.onNodeWithTag("today_list").fetchSemanticsNode().boundsInRoot
                    lastListBounds = listBounds
                    val nodes = composeRule.onAllNodes(matcher).fetchSemanticsNodes()
                    val node = nodes.firstOrNull()
                    if (node == null) {
                        composeRule.onNodeWithTag("today_list").performScrollToKey(slotKey)
                        composeRule.waitForIdle()
                    } else {
                        val pos = node.positionInRoot
                        val sz = node.size
                        val top = pos.y
                        val bottom = pos.y + sz.height
                        lastUnclipped = "pos=$pos size=$sz bounds=${node.boundsInRoot}"
                        if (sz.width > 0 && sz.height > 0 && top >= listBounds.top + 4f && bottom <= listBounds.bottom - 4f) {
                            composeRule.onNode(matcher).performClick()
                            return
                        }
                        val moveUp = bottom > listBounds.bottom - 4f
                        composeRule.onNodeWithTag("today_list").performTouchInput {
                            val step = (height * 0.35f).coerceAtLeast(80f)
                            val startY = if (moveUp) centerY + step / 2f else centerY - step / 2f
                            val endY = if (moveUp) centerY - step / 2f else centerY + step / 2f
                            down(androidx.compose.ui.geometry.Offset(centerX, startY))
                            val chunks = 10
                            for (k in 1..chunks) {
                                val y = startY + (endY - startY) * (k.toFloat() / chunks.toFloat())
                                moveTo(androidx.compose.ui.geometry.Offset(centerX, y), delayMillis = 16L)
                            }
                            advanceEventTime(200L)
                            up()
                        }
                        composeRule.waitForIdle()
                    }
                }
                throw AssertionError(
                    "Could not scroll matcher into visible today_list viewport ($slotKey): listBounds=$lastListBounds, node=$lastUnclipped"
                )
            }

            // 1. Last night: "About Sleep stages" -> NO "Yours" line!
            clickInTodayList("slot_${SAMPLE_DAY}_night", androidx.compose.ui.test.hasContentDescription("About Sleep stages"))
            verifyOpenSheet(
                expectedTitle = snap.explainers[snap.lastNight!!.hypnogram!!.explainerId]!!.title,
                expectedYoursLine = null
            )

            // 2. Last night: "About Resting heart rate" -> shows overnightHR.valueText as "Yours".
            clickInTodayList("slot_${SAMPLE_DAY}_night", androidx.compose.ui.test.hasContentDescription("About Resting heart rate"))
            verifyOpenSheet(
                expectedTitle = snap.explainers[snap.lastNight!!.overnightHR.explainerId]!!.title,
                expectedYoursLine = snap.lastNight!!.overnightHR.valueText
            )

            // 3. Activity: "About Steps, distance and calories" -> NO "Yours" line.
            clickInTodayList("slot_${SAMPLE_DAY}_activity", androidx.compose.ui.test.hasContentDescription("About Steps, distance and calories"))
            verifyOpenSheet(
                expectedTitle = snap.explainers[snap.activity!!.hourlyChart!!.explainerId]!!.title,
                expectedYoursLine = null
            )

            // 4. Through the day: every series info button -> NO "Yours" line.
            for (series in snap.throughTheDay!!.series) {
                clickInTodayList("slot_${SAMPLE_DAY}_day", androidx.compose.ui.test.hasContentDescription("About ${series.title}"))
                verifyOpenSheet(
                    expectedTitle = snap.explainers[series.explainerId]!!.title,
                    expectedYoursLine = null
                )
            }

            // 5. Vitals: first vital row -> shows its spoken line as "Yours".
            val firstVital = snap.vitals!!.rows.first()
            clickInTodayList(
                "slot_${SAMPLE_DAY}_vitals",
                androidx.compose.ui.test.hasContentDescription("${firstVital.spoken} ${firstVital.why} Opens a card that explains it.")
            )
            verifyOpenSheet(
                expectedTitle = snap.explainers[firstVital.explainerId]!!.title,
                expectedYoursLine = firstVital.spoken
            )

            // 6. Hero Readiness score -> shows explainerCurrent as "Yours".
            val readinessHero = snap.hero!!.scores.first { it.title == "Readiness" }
            clickInTodayList("slot_${SAMPLE_DAY}_hero", hasTestTag("hero_score_Readiness"))
            verifyOpenSheet(
                expectedTitle = snap.explainers[readinessHero.explainerId]!!.title,
                expectedYoursLine = readinessHero.explainerCurrent
            )
        }
    }
}
