package local.example.raavu

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.os.ParcelFileDescriptor
import android.view.WindowManager
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertContentDescriptionContains
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasContentDescription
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
import androidx.compose.ui.test.swipeDown
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import local.example.raavu.ble.AndroidKeyStoreIdentity
import local.example.raavu.ble.PhoneIdentityStatus
import local.example.raavu.backup.BackupAndRestoreHost
import local.example.raavu.ble.RaavuSyncHost
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.SampleDataSupport
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.engine.resetPretendRing
import local.example.raavu.engine.seedSampleDatabase
import local.example.raavu.engine.setPretendRingMode
import local.example.raavu.ui.FoldPersistence
import local.example.raavu.ui.SettingsPersistence
import local.example.raavu.ui.SleepTimesPersistence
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

/**
 * End-to-end Android 16 emulator UI tests for Part 4a (Setup and settings):
 * - First-launch Setup without a ring (Question -> Example morning -> 4-page Feature tour with
 *   mid-tour Activity recreation resuming on exact page -> empty Today with "See an example
 *   morning" sheet and zero immediate "New in Raavu" popup).
 * - First-launch Setup with pretend ring (Question -> Ring ready -> Search -> Candidates +
 *   "See the exact settings" disclosure -> saved + first sync -> Tour -> Today with real synced
 *   readings; subsequent cold start skips Setup).
 * - Upgrade with existing ring/data shows "New in Raavu" once, records seen features only when
 *   visible and uncovered, and stays suppressed under Privacy mode.
 * - Settings page opened from Ring tab: exact section order (Mornings, Display, About), version
 *   "0.7.5 (1)", "What Raavu can do" 4-page list, live updates and persistence across Activity
 *   recreation for every setting (Wake-up time, Your sleep need, Units, Look, Compact dashboard,
 *   Fold cards on Today, Same order all day, Hide stress, Hide calorie estimates).
 * - Corrupt (`damaged`) and newer-version `raavu-settings.json` warnings, untouched damaged file
 *   until save (creating `.damaged` backup), and read-only protection for newer schema files.
 * - Privacy mode (Promise P2): immediate `FLAG_SECURE` on Window AND Frame-1 `FLAG_SECURE` on cold
 *   restart, PrivacyCover on Today and Trends, zero readings/charts, dismissal of open sheets,
 *   no `markWeekSeen` while covered, clean restoration when turned off.
 * - Sleep times correction on Today > Last night: stage-boundary choices, Save updates Today and
 *   Trends and writes iPhone-compatible `sleep-times.json`, "Use the ring's times" restores
 *   original ring times and scores.
 * - Score revision notice on real (non-sample) DB change: banner appears on Today, tap opens
 *   "Why this score changed" sheet with "Stored only on this phone.", and changing the app build
 *   resets baseline without a false notice.
 * - 200% font scale readability across Setup, Settings, and Sleep times sheet on 320x640.
 */
@RunWith(AndroidJUnit4::class)
class SetupAndSettingsEmulatorTest {
    companion object {
        private const val SAMPLE_DAY = "2026-11-16"
        private const val TIME_ZONE_CHICAGO = "America/Chicago"
    }

    @get:Rule
    val composeRule = createEmptyComposeRule()

    private val tempArtifacts = mutableListOf<File>()
    private var initialFontScale: String? = null

    @Before
    fun setUp() {
        TodayTestOverrides.reset()
        SettingsPersistence.resetForTest()
        SleepTimesPersistence.resetForTest()
        BackupAndRestoreHost.resetForTest()
        initialFontScale = readCurrentFontScale()
        runShellCommand("wm dismiss-keyguard")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        cleanupAllFiles(context)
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
        cleanupAllFiles(context)
        tempArtifacts.forEach { it.deleteRecursively() }
        tempArtifacts.clear()
    }

    private fun cleanupAllFiles(context: Context) {
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        listOf(
            syncDb,
            File("${syncDb.absolutePath}-wal"),
            File("${syncDb.absolutePath}-shm"),
            File(context.filesDir, "raavu-sync-state.json"),
            File(context.filesDir, "raavu-settings.json"),
            File(context.filesDir, "raavu-privacy-on"),
            File(context.filesDir, "sleep-times.json"),
            File(context.filesDir, "score-revision.json")
        ).forEach { it.deleteRecursively() }
        context.filesDir.listFiles { _, name ->
            name.startsWith("raavu-settings.json.damaged") ||
                name.startsWith("raavu-settings.json.previous")
        }?.forEach { it.deleteRecursively() }
        RaavuSyncHost.resetAndReconfigure(context)
        RaavuSyncHost.engineClient.setPretendRingMode(enabled = false, fastPace = false)
        RaavuSyncHost.engineClient.resetPretendRing()
        SettingsPersistence.resetForTest()
        SleepTimesPersistence.resetForTest()
        BackupAndRestoreHost.resetForTest()
    }

    private fun markSetupCompleteAndFeaturesSeen(context: Context) {
        val r1 = RaavuSyncHost.engineClient.updateSettings(
            context.filesDir.absolutePath,
            """{"action":"finish_setup"}"""
        )
        assertTrue("Expected finish_setup to succeed: $r1", r1 is EngineResult.Success)
        val r2 = RaavuSyncHost.engineClient.updateSettings(
            context.filesDir.absolutePath,
            """{"action":"note_features_seen"}"""
        )
        assertTrue("Expected note_features_seen to succeed: $r2", r2 is EngineResult.Success)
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
            if (kotlin.math.abs(context.resources.configuration.fontScale - target) < 0.15f) {
                return
            }
            Thread.sleep(30L)
        }
    }

    private fun unixSeconds(year: Int, month: Int, day: Int, hour: Int, minute: Int, tzId: String): Long {
        val cal = Calendar.getInstance(TimeZone.getTimeZone(tzId))
        cal.set(year, month - 1, day, hour, minute, 0)
        cal.set(Calendar.MILLISECOND, 0)
        return cal.timeInMillis / 1000L
    }

    private fun seedTempSampleDb(context: Context, throughDay: String = SAMPLE_DAY): File {
        val dir = File(context.filesDir, "setup-settings-test-${UUID.randomUUID()}").apply { mkdirs() }
        tempArtifacts.add(dir)
        val dbFile = File(dir, "sample-setup-test.db")
        val res = RaavuSyncHost.engineClient.seedSampleDatabase(dbFile.absolutePath, throughDay)
        assertTrue("Failed to seed synthetic sample DB: $res", res is EngineResult.Success)
        return dbFile
    }

    private fun writeSyncedStateFile(
        context: Context,
        syncUnix: Long,
        stepsReadUnix: Long,
        hasRing: Boolean = true,
        phoneHasData: Boolean = true
    ) {
        val identity = AndroidKeyStoreIdentity()
        val bindingTag = (identity.status() as PhoneIdentityStatus.Available).bindingTag
        val stateObj = JSONObject().apply {
            put("schemaVersion", 1)
            put("wakeMinute", 7 * 60 + 30)
            put("phoneHasData", phoneHasData)
            put("openCards", "")
            if (hasRing) {
                put("phoneBindingTag", bindingTag)
                put("ring", JSONObject().apply {
                    put("peripheralId", "00:FF:00:FF:FF:00")
                    put("displayName", "R09 synthetic")
                    put("advertisedName", "R09 synthetic")
                    put("model", "R09")
                    put("firmware", "3.00.06")
                    put("hardware", "R09_V1")
                    put("savedAtUnixSeconds", syncUnix - 3600L)
                })
                put("syncLog", JSONObject().apply {
                    put("lastFullSyncUnixSeconds", syncUnix)
                    put("lastStepsReadUnixSeconds", stepsReadUnix)
                    put("clockSentUnixSeconds", syncUnix)
                    put("loggingIsOn", true)
                })
            }
        }
        File(context.filesDir, "raavu-sync-state.json").writeText(stateObj.toString())
        RaavuSyncHost.resetAndReconfigure(context)
    }

    @Test
    fun freshInstallSetupWithoutRingExampleTourResumesAcrossRestartAndLandsOnEmptyToday() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO) }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            // 1. Setup Question screen
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("brand_mark").assertIsDisplayed()
            composeRule.onNodeWithText("Do you have a ring?").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("Raavu is made for the Colmi R09.", substring = true)
                .performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithText("For general wellness only. Not a medical device.", substring = true)
                .performScrollTo().assertIsDisplayed()

            // 2. Tap "Not yet, show me the app" -> Example Morning
            composeRule.onNodeWithTag("setup_no_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_example_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("example_morning_title").assertTextContains("An example morning")
            composeRule.onNodeWithTag("example_morning_made_up_label").assertTextContains("These numbers are made up.")
            composeRule.onNodeWithTag("example_score_Readiness").performScrollTo()
                .assertContentDescriptionContains("Example: Readiness 86, Good", substring = true)
            composeRule.onNodeWithTag("example_score_Sleep").performScrollTo()
                .assertContentDescriptionContains("Example: Sleep 78, Fair", substring = true)
            composeRule.onNodeWithTag("example_score_Activity").performScrollTo()
                .assertContentDescriptionContains("Example: Activity 9, In progress", substring = true)

            // 3. Continue -> 4-page Feature tour
            composeRule.onNodeWithTag("setup_example_continue").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_tour_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_position").assertTextContains("1 of 4", substring = true)
            composeRule.onNodeWithTag("setup_tour_page_title").assertTextContains("Every morning")

            // Advance to page 2, then recreate Activity and verify exact tour page persistence.
            composeRule.onNodeWithTag("setup_tour_next_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithText("2 of 4", substring = true).fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_page_title").assertTextContains("Trends and sleep")

            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_tour_screen").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithText("2 of 4", substring = true).fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_page_title").assertTextContains("Trends and sleep")

            // Page 3 & Page 4
            composeRule.onNodeWithTag("setup_tour_next_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithText("3 of 4", substring = true).fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_page_title").assertTextContains("Make Today yours")

            composeRule.onNodeWithTag("setup_tour_next_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithText("4 of 4", substring = true).fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_page_title").assertTextContains("Your data and your ring")
            composeRule.onAllNodesWithText("Your backups", substring = true).onFirst().assertExists()

            // Left-out features must not appear on the tour.
            assertTrue(composeRule.onAllNodesWithText("Dream diary", substring = true).fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithText("Starlings", substring = true).fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithText("Apple Watch", substring = true).fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithText("Ask Raavu", substring = true).fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithText("Health Connect", substring = true).fetchSemanticsNodes().isEmpty())

            // 4. Open Raavu without a ring -> lands on empty Today (no_ring) with NO FeatureNews sheet
            composeRule.onNodeWithTag("setup_tour_open_without_ring_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_screen").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("empty_secondary_action_button").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "New in Raavu sheet must not open right after finishing the tour",
                composeRule.onAllNodesWithTag("feature_news_sheet").fetchSemanticsNodes().isEmpty()
            )
            composeRule.onNodeWithTag("empty_secondary_action_button")
                .performScrollTo()
                .assertTextContains("See an example morning")
                .performClick()

            // Modal Example Morning sheet opens on Today even without a ring
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("example_morning_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("example_morning_made_up_label").assertTextContains("These numbers are made up.")
            composeRule.onNodeWithTag("example_morning_done_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("example_morning_sheet").fetchSemanticsNodes().isEmpty()
            }
        }
    }

    @Test
    fun freshInstallSetupWithPretendRingFindsSavesSyncsAndOpensTabsWithRealData() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        // Pin clock to 08:30 AM on today's date so Today always renders Morning (today_hero_card)
        // regardless of what wall-clock hour CI runs at while matching PretendRing's live date.
        val morningTodayUnix = Calendar.getInstance(TimeZone.getTimeZone(TIME_ZONE_CHICAGO)).apply {
            set(Calendar.HOUR_OF_DAY, 8)
            set(Calendar.MINUTE, 30)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis / 1000L
        TodayTestOverrides.clockUnixSecondsProvider = { morningTodayUnix }
        val pretendOn = RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
        assertTrue("Expected pretend mode on: $pretendOn", pretendOn is EngineResult.Success)
        RaavuSyncHost.engineClient.resetPretendRing()

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_yes_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_ring_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_ring_title").assertTextContains("Get your ring ready")

            // Search for pretend rings
            composeRule.onNodeWithTag("setup_search_button").performClick()
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isFinding && st.candidates.size == 3 &&
                    composeRule.onAllNodesWithTag("setup_candidates_card").fetchSemanticsNodes().isNotEmpty()
            }

            // Expand "See the exact settings" disclosure
            composeRule.onNodeWithTag("setup_exact_changes_toggle").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithText("heart rate every 30 minutes", substring = true)
                    .fetchSemanticsNodes().isNotEmpty()
            }

            // Pick working pretend ring -> saves ring and runs first sync
            val worksId = RaavuSyncHost.latestStatus!!.candidates.first { it.displayName.contains("(works)") }.peripheralId
            composeRule.onNodeWithTag("setup_candidate_$worksId").performScrollTo().performClick()

            composeRule.waitUntil(25_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && !st.isFinding && !st.isSyncing && st.hasRing && st.hasData &&
                    composeRule.onAllNodesWithTag("setup_saved_card").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("setup_continue_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_ring_title").performScrollTo()
                .assertTextContains("Your ring is ready")

            // Go to Tour -> Skip -> lands on Today with real synced data
            composeRule.onNodeWithTag("setup_continue_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_tour_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_skip_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }

            // Cold restart skips Setup for a user who already has a ring and data
            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("feature_news_sheet").fetchSemanticsNodes().isEmpty())
        }
    }

    @Test
    fun upgradeWithExistingRingShowsNewInRaavuSheetOnceAndSkipsWhenPrivacyCovered() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        val tmpSample = seedTempSampleDb(context, SAMPLE_DAY)
        tmpSample.copyTo(syncDb, overwrite = true)

        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        // Ensure NO raavu-settings.json exists yet (upgrade from 0.7.4 -> 0.7.5)
        File(context.filesDir, "raavu-settings.json").delete()

        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        // Part A: Uncovered upgrade -> skips Setup, opens "New in Raavu" once, and persists seen features.
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("feature_news_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("New in Raavu").assertIsDisplayed()

            // Wait for note_features_seen to write seenFeatures to raavu-settings.json.
            composeRule.waitUntil(10_000L) {
                val f = File(context.filesDir, "raavu-settings.json")
                f.isFile && f.readText().contains("seenFeatures") &&
                    JSONObject(f.readText()).optJSONArray("seenFeatures")?.length()?.let { it >= 9 } == true
            }

            // Round 1 Point 20: Rotating the phone while "New in Raavu" is open MUST keep the sheet
            // open even though seenFeatures was already persisted to disk!
            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("feature_news_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("New in Raavu").assertIsDisplayed()

            // Dismiss with "Done", then recreate -> sheet must NOT appear again.
            composeRule.onNodeWithTag("feature_news_done_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("feature_news_sheet").fetchSemanticsNodes().isEmpty()
            }
            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "New in Raavu sheet must not repeat once dismissed and seen",
                composeRule.onAllNodesWithTag("feature_news_sheet").fetchSemanticsNodes().isEmpty()
            )
        }

        // Part B: Privacy mode ON with unseen features -> PrivacyCover shown, sheet NOT shown, seenFeatures stays empty!
        File(context.filesDir, "raavu-settings.json").writeText(
            """{"kind":"raavu-android-settings","schema":1,"startedWithRing":true,"privacyMode":true,"seenFeatures":[]}"""
        )
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "New in Raavu must not open while covered by Privacy mode",
                composeRule.onAllNodesWithTag("feature_news_sheet").fetchSemanticsNodes().isEmpty()
            )
            val savedSeen = JSONObject(File(context.filesDir, "raavu-settings.json").readText())
                .optJSONArray("seenFeatures")
            assertEquals("Unseen features must not be marked seen under Privacy mode", 0, savedSeen?.length() ?: 0)
        }
    }

    @Test
    fun settingsScreenOrderPersistenceAndLiveUpdatesAcrossTodayAndTrends() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true
        TodayTestOverrides.useImperialUnitsOverride = false

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }

            // Open Ring tab -> Settings
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Verify section order (Mornings < Display < Your backups < Delete all my data < About)
            // and confirm left-out sections (App lock) remain absent.
            val morningsTop = composeRule.onNodeWithText("MORNINGS").getUnclippedBoundsInRoot().top
            val displayTop = composeRule.onNodeWithText("DISPLAY").getUnclippedBoundsInRoot().top
            assertTrue("Expected Mornings above Display ($morningsTop vs $displayTop)", morningsTop < displayTop)

            composeRule.onNodeWithTag("settings_backups_card").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("setting_delete_all").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("setting_version").performScrollTo()
                .assertTextContains("0.7.5 (1)", substring = true)
            assertTrue(composeRule.onAllNodesWithText("App lock", substring = true).fetchSemanticsNodes().isEmpty())

            // Open "What Raavu can do" feature list and go back
            composeRule.onNodeWithTag("setting_what_raavu_can_do").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("feature_list_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("EVERY MORNING").assertIsDisplayed()
            composeRule.onNodeWithTag("feature_list_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Round 3 Point 7: Opening Wake-up time MUST scroll straight to the chosen time
            // (default 07:30 = 450, which is off-screen at scroll 0) without needing performScrollTo!
            composeRule.onNodeWithTag("setting_wake_time").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                try {
                    composeRule.onNodeWithTag("option_450").assertIsDisplayed()
                    true
                } catch (_: AssertionError) {
                    false
                }
            }
            composeRule.onNodeWithTag("option_450").assertIsDisplayed()
            composeRule.onNodeWithTag("option_480").performScrollTo().performClick()

            composeRule.onNodeWithTag("setting_sleep_need").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("option_480").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("option_480").performScrollTo().performClick()

            // Change Units -> Imperial, Look -> Plain
            composeRule.onNodeWithTag("setting_units").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("option_imperial").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("option_imperial").performClick()

            composeRule.onNodeWithTag("setting_look").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("option_plain").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("option_plain").performClick()

            // Toggle Compact dashboard ON, Fold cards OFF, Same order ON, Hide stress ON, Hide calories ON
            composeRule.onNodeWithTag("setting_compact_dashboard").performScrollTo().performClick()
            composeRule.onNodeWithTag("setting_fold_cards").performScrollTo().performClick()
            composeRule.onNodeWithTag("setting_same_order").performScrollTo().performClick()
            composeRule.onNodeWithTag("setting_hide_stress").performScrollTo().performClick()
            composeRule.onNodeWithTag("setting_hide_calories").performScrollTo().performClick()

            // Wait for every change to finish persisting to SettingsSnapshot
            composeRule.waitUntil(15_000L) {
                var ok = false
                scenario.onActivity { act ->
                    val s = act.lastSettingsSnapshot
                    ok = s != null &&
                        s.wakeMinute == 480 &&
                        s.ownSleepNeedMinutes == 480 &&
                        s.effectiveUnits == "imperial" &&
                        s.effectiveLook == "plain" &&
                        s.compactDashboard &&
                        !s.foldCards &&
                        s.sameOrderAllDay &&
                        s.hideStress &&
                        s.hideCalories
                }
                ok
            }

            // Recreate Activity -> Settings screen persists every single value across restart!
            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity { act ->
                val s = act.lastSettingsSnapshot
                assertNotNull(s)
                assertEquals(480, s!!.wakeMinute)
                assertEquals(480, s.ownSleepNeedMinutes)
                assertEquals("imperial", s.effectiveUnits)
                assertEquals("plain", s.effectiveLook)
                assertTrue(s.compactDashboard)
                assertFalse(s.foldCards)
                assertTrue(s.sameOrderAllDay)
                assertTrue(s.hideStress)
                assertTrue(s.hideCalories)
            }

            // Round 3 Point 7: Reopening Wake-up time after recreation opens directly at 08:00 (480)!
            composeRule.onNodeWithTag("setting_wake_time").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                try {
                    composeRule.onNodeWithTag("option_480").assertIsDisplayed()
                    true
                } catch (_: AssertionError) {
                    false
                }
            }
            composeRule.onNodeWithTag("option_480").assertIsDisplayed()
            composeRule.onNodeWithText("Cancel").performClick()

            // Return to Today -> verify Today reflects all settings immediately!
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(15_000L) {
                var ok = false
                scenario.onActivity { act ->
                    val snap = act.lastTodaySnapshot
                    ok = snap != null &&
                        snap.compactDashboard &&
                        snap.slots.all { !it.foldable && it.isOpen } &&
                        snap.moment == null &&
                        snap.throughTheDay?.series?.none { it.title.contains("Stress", ignoreCase = true) } == true &&
                        snap.activity?.detailsLine?.contains("mi") == true &&
                        snap.activity?.detailsLine?.contains("kcal") == false &&
                        snap.vitals?.rows?.any { it.unitText.contains("°F") } == true &&
                        snap.hero?.ambientMood == null
                }
                ok
            }

            // Switch to Trends -> verify Hide stress omits stress chart and titles card "Steps" + imperial units!
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                var ok = false
                scenario.onActivity { act ->
                    val snap = act.lastTrendsSnapshot
                    ok = snap != null &&
                        snap.stress == null &&
                        snap.stressAndStepsTitle == "Steps" &&
                        snap.recovery.any { it.defaultValueText?.contains("°F") == true }
                }
                ok
            }
        }
    }

    @Test
    fun settingsDamagedAndNewerVersionFilesKeepReadingsCoveredAndOfferConfirmedRecovery() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        val settingsFile = File(context.filesDir, "raavu-settings.json")
        val damagedBackup = File(context.filesDir, "raavu-settings.json.damaged")
        val previousBackup = File(context.filesDir, "raavu-settings.json.previous")

        // Part A (Point 1): One bad field ("look":"oops") with privacyMode:true MUST keep FLAG_SECURE
        // on Frame 1, cover Today, preserve other valid settings (compactDashboard, hideStress), and
        // offer "Open Settings" on the cover.
        val oneBadFieldText = """{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"compactDashboard":true,"hideStress":true,"startedWithRing":true,"look":"oops"}"""
        settingsFile.writeText(oneBadFieldText)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("One bad field with privacyMode:true must arm FLAG_SECURE on Frame 1", hasSecure)
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_open_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("Readings must stay covered", composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
            assertTrue(
                "New in Raavu must not auto-open and overwrite a damaged settings file",
                composeRule.onAllNodesWithTag("feature_news_sheet").fetchSemanticsNodes().isEmpty()
            )
            // Direct recovery path from the Privacy cover straight into Settings
            composeRule.onNodeWithTag("privacy_cover_open_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_problem_banner").fetchSemanticsNodes().isNotEmpty()
            }
            assertEquals("Damaged file must remain untouched until user acts", oneBadFieldText, settingsFile.readText())
            scenario.onActivity { act ->
                val s = act.lastSettingsSnapshot!!
                assertTrue("Valid compactDashboard must survive one bad field", s.compactDashboard)
                assertTrue("Valid hideStress must survive one bad field", s.hideStress)
                assertTrue("privacyMode:true must survive one bad field", s.privacyMode)
            }
            // Turning Privacy mode OFF preserves compactDashboard & hideStress and backs up .damaged
            composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                damagedBackup.isFile && settingsFile.readText().contains("\"privacyMode\":false")
            }
            assertEquals("Damaged copy must preserve original bytes", oneBadFieldText, damagedBackup.readText())
            val savedJson = JSONObject(settingsFile.readText())
            assertTrue(savedJson.getBoolean("compactDashboard"))
            assertTrue(savedJson.getBoolean("hideStress"))
        }

        // Part B (Points 1 & 3): Malformed JSON -> fail-closed FLAG_SECURE + cover + switches disabled
        // until user confirms "Start with fresh settings", keeping .damaged copy beside the new file.
        damagedBackup.delete()
        val brokenText = "{corrupt settings json"
        settingsFile.writeText(brokenText)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Corrupt settings file must fail closed with FLAG_SECURE on Frame 1", hasSecure)
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_open_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("privacy_cover_open_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setting_compact_dashboard").performScrollTo().assertIsNotEnabled()
            assertEquals("Corrupt file must stay untouched before confirmation", brokenText, settingsFile.readText())

            composeRule.onNodeWithTag("reset_settings_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("confirm_reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            // Point 24: "Start with fresh settings?" must tell the user Privacy mode goes off.
            composeRule.onNodeWithText("Privacy mode will be off, so your readings show again.", substring = true)
                .assertIsDisplayed()
            composeRule.onNodeWithTag("confirm_reset_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                damagedBackup.isFile &&
                    composeRule.onAllNodesWithTag("settings_problem_banner").fetchSemanticsNodes().isEmpty()
            }
            assertEquals(brokenText, damagedBackup.readText())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertFalse("Fresh settings reset clears FLAG_SECURE", hasSecure)
            }
        }

        // Part C (Points 1 & 3): Newer schema version with privacyMode:true MUST keep FLAG_SECURE ON,
        // keep switches disabled, leave file untouched, and recover cleanly via confirmed reset (.previous)!
        damagedBackup.delete()
        previousBackup.delete()
        val newerText = """{"kind":"raavu-android-settings","schema":99,"privacyMode":true,"compactDashboard":true}"""
        settingsFile.writeText(newerText)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Newer schema file with privacyMode:true MUST keep FLAG_SECURE armed on Frame 1", hasSecure)
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_open_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("Today must stay covered for schema 99 privacyMode:true", composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
            composeRule.onNodeWithTag("privacy_cover_open_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_problem_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setting_compact_dashboard").performScrollTo().assertIsNotEnabled()
            assertEquals("Newer-version settings file must remain untouched before reset", newerText, settingsFile.readText())

            composeRule.onNodeWithTag("reset_settings_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("confirm_reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            // Point 24: "Start with fresh settings?" must tell the user Privacy mode goes off.
            composeRule.onNodeWithText("Privacy mode will be off, so your readings show again.", substring = true)
                .assertIsDisplayed()
            composeRule.onNodeWithTag("confirm_reset_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                previousBackup.isFile &&
                    composeRule.onAllNodesWithTag("settings_problem_banner").fetchSemanticsNodes().isEmpty()
            }
            assertEquals("Previous newer-schema file must be preserved beside fresh settings", newerText, previousBackup.readText())
            composeRule.onNodeWithTag("setting_compact_dashboard").performScrollTo().assertIsEnabled()
        }

        // Part D (Point 3): Setup Question page with unreadable directory entry shows the problem banner,
        // disables Yes/No, recovers via confirmed "Start with fresh settings", AND surfaces an error
        // banner if the old file cannot be moved!
        cleanupAllFiles(context)
        TodayTestOverrides.dbPathOverride = null
        val unreadableEntry = File(context.filesDir, "raavu-settings.json")
        assertTrue(unreadableEntry.mkdir())
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_settings_problem_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_yes_button").assertIsNotEnabled()
            composeRule.onNodeWithTag("setup_no_button").assertIsNotEnabled()
            composeRule.onNodeWithTag("reset_settings_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("confirm_reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("confirm_reset_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_settings_problem_banner").fetchSemanticsNodes().isEmpty() &&
                    File(context.filesDir, "raavu-settings.json.previous").isDirectory
            }
            composeRule.onNodeWithTag("setup_yes_button").assertIsEnabled()
            composeRule.onNodeWithTag("setup_no_button").assertIsEnabled()
        }

        // Unmovable old file (99 backup copies occupied) -> tapping Start fresh shows visible error banner!
        cleanupAllFiles(context)
        settingsFile.writeText(newerText)
        for (n in 1..99) {
            val suffix = if (n == 1) ".previous" else ".previous-$n"
            File(context.filesDir, "raavu-settings.json$suffix").writeText("x")
        }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_settings_problem_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("reset_settings_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("confirm_reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("confirm_reset_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
            }
            assertEquals("Original newer file stays untouched when move fails", newerText, settingsFile.readText())
        }
    }

    @Test
    fun privacyToggleBehindSlowReadSurvivesImmediateRotationWithFrameOneFlagSecure() {
        // Round 1 Point 2: Turning the phone immediately after toggling Privacy mode ON (behind a
        // slow read and slow settings write) must NOT lose the privacy change or expose scores!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Queue a slow Today read ahead of the Privacy write on the old Activity's worker AND
            // delay the settings write itself, then toggle Privacy mode ON and IMMEDIATELY recreate!
            TodayTestOverrides.loadDelayMs = 1500L
            TodayTestOverrides.settingsWriteDelayMs = 600L
            try {
                scenario.onActivity { act -> act.onClockOrZoneChanged(false) }
                composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
                scenario.recreate()

                // New Activity MUST have FLAG_SECURE armed synchronously on Frame 1 even while disk
                // still catches up, and must wait for the pending write before reading settings/Today!
                scenario.onActivity { act ->
                    val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                    assertTrue("Recreated Activity MUST arm FLAG_SECURE on Frame 1 during in-flight Privacy write", hasSecure)
                }
            } finally {
                TodayTestOverrides.loadDelayMs = 0L
                TodayTestOverrides.settingsWriteDelayMs = 0L
            }

            composeRule.waitUntil(15_000L) {
                var persisted = false
                scenario.onActivity { act ->
                    persisted = act.lastSettingsSnapshot?.privacyMode == true &&
                        (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                }
                persisted && File(context.filesDir, "raavu-settings.json").readText().contains("\"privacyMode\":true")
            }

            // Return to Today -> cover MUST be up and hero scores MUST NOT appear!
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
        }
    }

    @Test
    fun privacyModeSetsFlagSecureOnFrameOneCoversTodayAndTrendsAndSkipsMarkWeekSeen() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertFalse("FLAG_SECURE must start off when Privacy mode is off", hasSecure)
            }

            // Enable Privacy mode in Ring -> Settings
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()

            // FLAG_SECURE must be active immediately on Window
            composeRule.waitUntil(10_000L) {
                var secure = false
                scenario.onActivity { act ->
                    secure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0 &&
                        act.lastSettingsSnapshot?.privacyMode == true
                }
                secure
            }

            // Back to Today -> PrivacyCover displayed, zero scores/hero cards
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Readings hidden").assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())

            // Switch to Trends -> PrivacyCover displayed, zero charts, and seenWeekEnd stays unset!
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("trends_week_review_card").fetchSemanticsNodes().isEmpty())
            val stateAfterTrends = JSONObject(File(context.filesDir, "raavu-sync-state.json").readText())
            assertTrue(
                "Trends under Privacy mode must not call markWeekSeen",
                !stateAfterTrends.has("seenWeekEnd") || stateAfterTrends.isNull("seenWeekEnd")
            )

            // Cold restart (recreate) -> FLAG_SECURE is set on Frame 1 before setContent and cover stays up!
            scenario.recreate()
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("FLAG_SECURE must be set synchronously on Frame 1 when Privacy mode is on", hasSecure)
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }

            // Turn Privacy mode OFF -> FLAG_SECURE cleared, Today shows hero scores again!
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                var cleared = false
                scenario.onActivity { act ->
                    cleared = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) == 0 &&
                        act.lastSettingsSnapshot?.privacyMode == false
                }
                cleared
            }

            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
        }
    }

    @Test
    fun sleepTimesCorrectionUpdatesTodayAndUseRingsTimesRestoresOriginal() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }

            var originalAsleepText = ""
            var originalSleepScore: Int? = null
            scenario.onActivity { act ->
                val snap = act.lastTodaySnapshot!!
                originalAsleepText = snap.lastNight?.asleepText ?: ""
                originalSleepScore = snap.hero?.scores?.firstOrNull { it.title == "Sleep" }?.score
                assertNull("Expected uncorrected night initially", snap.lastNight?.correctedLine)
            }
            assertTrue("Expected non-empty original asleep text", originalAsleepText.isNotEmpty())
            assertNotNull("Expected original Sleep score", originalSleepScore)

            // Open Last night -> tap "Correct the sleep times"
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
            if (composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isEmpty()) {
                composeRule.onNodeWithTag("today_slot_night").performClick()
            }
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("correct_sleep_times_button").performScrollTo().performClick()

            // Sheet opens with Fell asleep / Woke up pickers; Save disabled until changed
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("sleep_times_fell_asleep_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("sleep_times_save_button").assertIsNotEnabled()

            // Pick a later Fell asleep time (index 2 or 1)
            composeRule.onNodeWithTag("sleep_times_fell_asleep_row").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("sleep_time_option_start_1").fetchSemanticsNodes().isNotEmpty()
            }
            val pickTag = if (composeRule.onAllNodesWithTag("sleep_time_option_start_2").fetchSemanticsNodes().isNotEmpty()) {
                "sleep_time_option_start_2"
            } else {
                "sleep_time_option_start_1"
            }
            val pickedLabel = composeRule.onNodeWithTag(pickTag).fetchSemanticsNode()
                .config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text } ?: ""
            composeRule.onNodeWithTag(pickTag).performScrollTo().performClick()

            // Point 15: Rotating the phone while the sheet is open MUST keep the sheet open and
            // preserve the user's picked Fell asleep time (with Save still enabled)!
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("sleep_times_save_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("sleep_times_save_button").assertIsEnabled()
            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("sleep_times_fell_asleep_row").fetchSemanticsNodes().isNotEmpty()
            }
            if (pickedLabel.isNotBlank()) {
                composeRule.onNodeWithTag("sleep_times_fell_asleep_row")
                    .assertTextContains(pickedLabel, substring = true)
            }
            composeRule.onNodeWithTag("sleep_times_save_button").assertIsEnabled().performClick()

            // Sheet closes, Today reloads with corrected note, and sleep-times.json is written in DB folder!
            composeRule.waitUntil(15_000L) {
                var updated = false
                scenario.onActivity { act ->
                    val note = act.lastTodaySnapshot?.lastNight?.correctedLine
                    updated = !note.isNullOrBlank() &&
                        act.lastTodaySnapshot?.lastNight?.asleepText != originalAsleepText
                }
                updated && composeRule.onAllNodesWithTag("sleep_times_sheet").fetchSemanticsNodes().isEmpty()
            }
            val sleepTimesFile = File(dbFile.parentFile, "sleep-times.json")
            assertTrue("Expected sleep-times.json next to DB", sleepTimesFile.isFile)
            assertTrue("Expected $SAMPLE_DAY in sleep-times.json", sleepTimesFile.readText().contains(SAMPLE_DAY))

            // Reopen sheet -> tap "Use the ring's times" -> restores original duration & score!
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
            if (composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isEmpty()) {
                composeRule.onNodeWithTag("today_slot_night").performClick()
            }
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("correct_sleep_times_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("sleep_times_use_rings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("sleep_times_use_rings_button").performScrollTo().performClick()

            composeRule.waitUntil(15_000L) {
                var restored = false
                scenario.onActivity { act ->
                    val snap = act.lastTodaySnapshot
                    restored = snap != null &&
                        snap.lastNight?.correctedLine == null &&
                        snap.lastNight?.asleepText == originalAsleepText &&
                        snap.hero?.scores?.firstOrNull { it.title == "Sleep" }?.score == originalSleepScore
                }
                restored && composeRule.onAllNodesWithTag("sleep_times_sheet").fetchSemanticsNodes().isEmpty()
            }
        }
    }

    @Test
    fun correctedNightWithoutStagesShowsCorrectSleepTimesAndCanResetToRingsTimes() {
        // Round 1 Point 21: A corrected night without any stages must still show "Correct the sleep
        // times" in LastNightSectionCard so the user can open SleepTimesModalSheet and tap
        // "Use the ring's times" to clear the correction.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        // Remove all sleep_stages for SAMPLE_DAY while keeping its sleep_sessions row intact.
        var sessionEndIso = ""
        SQLiteDatabase.openDatabase(dbFile.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.rawQuery(
                "SELECT end FROM sleep_sessions WHERE wake_day = ? ORDER BY start DESC LIMIT 1",
                arrayOf(SAMPLE_DAY)
            ).use { c ->
                assertTrue("Expected seeded sleep_sessions row for $SAMPLE_DAY", c.moveToFirst())
                sessionEndIso = c.getString(0)
            }
            db.execSQL(
                "DELETE FROM sleep_stages WHERE session IN (SELECT start FROM sleep_sessions WHERE wake_day = ?)",
                arrayOf(SAMPLE_DAY)
            )
        }
        assertTrue("Expected ISO minute end for seeded night", sessionEndIso.length >= 16)

        // Write a sleep-times.json correction for SAMPLE_DAY beside the DB.
        val sleepTimesFile = File(dbFile.parentFile, "sleep-times.json")
        sleepTimesFile.writeText(
            """{"kind":"raavu-sleep-times","nights":{"$SAMPLE_DAY":{"start":"2026-11-16T00:30"}},"schema":1}"""
        )

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_list").fetchSemanticsNodes().isNotEmpty()
            }
            // Wait for Today to show "The ring recorded this night, but its sleep stages are missing." (Point 7)
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
            if (composeRule.onAllNodesWithText("sleep stages are missing", substring = true)
                    .fetchSemanticsNodes().isEmpty()
            ) {
                composeRule.onNodeWithTag("today_slot_night").performClick()
            }
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithText("sleep stages are missing", substring = true)
                    .fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "Recorded night without stages must not say 'No sleep recorded'",
                composeRule.onAllNodesWithText("No sleep recorded", substring = true).fetchSemanticsNodes().isEmpty()
            )

            // Button MUST appear in the no-stages branch because the night is corrected!
            composeRule.onNodeWithTag("correct_sleep_times_button")
                .performScrollTo()
                .assertIsDisplayed()
                .performClick()

            // Sheet opens and offers "Use the ring's times" to undo the correction.
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("sleep_times_use_rings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("sleep_times_use_rings_button").performScrollTo().performClick()

            composeRule.waitUntil(15_000L) {
                var cleared = false
                scenario.onActivity { act ->
                    val ln = act.lastTodaySnapshot?.lastNight
                    cleared = ln != null && !ln.isCorrected && !ln.canCorrectSleepTimes
                }
                cleared && composeRule.onAllNodesWithTag("sleep_times_sheet").fetchSemanticsNodes().isEmpty()
            }
            assertFalse(
                "sleep-times.json must no longer hold $SAMPLE_DAY after 'Use the ring's times'",
                sleepTimesFile.readText().contains(SAMPLE_DAY)
            )
            assertTrue(
                "Correct the sleep times button must vanish once uncorrected night has no stages",
                composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isEmpty()
            )
        }
    }

    @Test
    fun scoreRevisionNoticeAppearsOnRealDbChangeAndResetsOnNewBuild() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val tmpSample = seedTempSampleDb(context, SAMPLE_DAY)
        // Copy to a non-sample filename so ScoreRevisionFile actively records & checks revisions.
        val realDb = File(tmpSample.parentFile, "ring-revision-test.db")
        tmpSample.copyTo(realDb, overwrite = true)

        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = realDb.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.installedBuildOverride = "0.7.5-test-build-1"

        // 1st launch: establishes baseline in score-revision.json, NO notice shown.
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "First baseline load must not show a score revision notice",
                composeRule.onAllNodesWithTag("score_revision_notice_card").fetchSemanticsNodes().isEmpty()
            )
        }

        // Mutate synthetic DB sleep stages for 2026-11-16 so recalculated Sleep score changes materially.
        SQLiteDatabase.openDatabase(realDb.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.execSQL(
                """
                UPDATE sleep_stages
                SET stage = 'awake'
                WHERE session IN (SELECT start FROM sleep_sessions WHERE wake_day = ?)
                  AND stage = 'deep'
                """.trimIndent(),
                arrayOf(SAMPLE_DAY)
            )
        }

        // 2nd launch with SAME build -> ScoreRevisionNoticeCard appears on Today & opens detail sheet!
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("score_revision_notice_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("score_revision_notice_card").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("score_revision_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Why this score changed").assertIsDisplayed()
            composeRule.onNodeWithTag("score_revision_caption")
                .performScrollTo()
                .assertTextContains("Stored only on this phone.", substring = true)
            composeRule.onNodeWithTag("score_revision_done_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("score_revision_sheet").fetchSemanticsNodes().isEmpty()
            }
        }

        // 3rd launch with NEW installed build -> resets score-revision baseline, NO notice shown!
        TodayTestOverrides.installedBuildOverride = "0.7.5-test-build-2"
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(
                "New app build must reset baseline without showing a false revision notice",
                composeRule.onAllNodesWithTag("score_revision_notice_card").fetchSemanticsNodes().isEmpty()
            )
        }
    }

    @Test
    fun setupSettingsAndSleepTimesReadableWithoutClippingAt200PercentFontScale() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        runShellCommand("settings put system font_scale 2.0")
        waitForFontScale(2.0f)

        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        // Part A: Setup Question & Example morning at 200% font scale
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty()
            }
            val yesBounds = composeRule.onNodeWithTag("setup_yes_button").performScrollTo().getUnclippedBoundsInRoot()
            assertTrue("Expected Yes button height >= 48dp at 200%", (yesBounds.bottom - yesBounds.top) >= 48.dp)
            composeRule.onNodeWithTag("setup_no_button").performScrollTo().performClick()

            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_example_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("example_morning_title").performScrollTo().assertIsDisplayed()

            // Round 2 Point 5: Scroll all the way down to the bottom of "Last night" at 200% font
            // scale so the title scrolls off screen, and verify the fixed "These numbers are made up."
            // bar STAYS pinned inside the visible top of the viewport (plus TalkBack "Example:" prefixes)!
            composeRule.onNodeWithTag("example_night_row_HRV").performScrollTo().assertIsDisplayed()
            val fixedBarBounds = composeRule.onNodeWithTag("example_morning_made_up_label")
                .assertIsDisplayed()
                .assertTextContains("These numbers are made up.", substring = true)
                .getUnclippedBoundsInRoot()
            assertTrue(
                "Round 2 Point 5: Fixed 'These numbers are made up.' bar must stay pinned near top of viewport after scrolling to HRV (top=${fixedBarBounds.top}, bottom=${fixedBarBounds.bottom})",
                fixedBarBounds.top >= 0.dp && fixedBarBounds.bottom <= 220.dp
            )
            val nightRows = composeRule.onAllNodes(
                androidx.compose.ui.test.SemanticsMatcher("tag starts with example_night_row_") { node ->
                    node.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("example_night_row_") == true
                },
                useUnmergedTree = false
            ).fetchSemanticsNodes()
            assertTrue("Expected at least 2 example night rows", nightRows.size >= 2)
            for (rowNode in nightRows) {
                val spoken = rowNode.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString(" ") ?: ""
                assertTrue(
                    "Point 5: Every Example Last night row must start TalkBack description with 'Example:', got '$spoken'",
                    spoken.startsWith("Example:")
                )
            }

            // Point 13: Tour page 2 opens scrolled to its top after scrolling down to Next on page 1 at 200%.
            composeRule.onNodeWithTag("setup_example_continue").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_tour_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_tour_next_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_tour_position").fetchSemanticsNodes().any { node ->
                    node.config.getOrNull(SemanticsProperties.Text)?.any { it.text.contains("2 of 4") } == true
                }
            }
            // Page 2 heading must be visible right at the top WITHOUT calling performScrollTo()!
            composeRule.onNodeWithTag("setup_tour_page_title").assertIsDisplayed()
            val page2TitleBounds = composeRule.onNodeWithTag("setup_tour_page_title").getUnclippedBoundsInRoot()
            assertTrue(
                "Point 13: Tour page 2 heading must start near the top of the screen (top=${page2TitleBounds.top})",
                page2TitleBounds.top >= 0.dp && page2TitleBounds.top < 200.dp
            )

            // Round 2 Point 5 (sheet): Skip to empty Today -> open Example morning modal sheet ->
            // scroll down to HRV at 200% font scale and verify the fixed bar stays pinned at top!
            composeRule.onNodeWithTag("setup_tour_skip_button").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("empty_secondary_action_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("empty_secondary_action_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("example_morning_sheet").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("example_night_row_HRV").performScrollTo().assertIsDisplayed()
            val sheetBarBounds = composeRule.onNodeWithTag("example_morning_made_up_label")
                .assertIsDisplayed()
                .assertTextContains("These numbers are made up.", substring = true)
                .getUnclippedBoundsInRoot()
            assertTrue(
                "Round 2 Point 5: Sheet 'These numbers are made up.' bar must stay pinned near top after scrolling to HRV (top=${sheetBarBounds.top}, bottom=${sheetBarBounds.bottom})",
                sheetBarBounds.top >= 0.dp && sheetBarBounds.bottom <= 260.dp
            )
            composeRule.onNodeWithTag("example_morning_done_button").performClick()
        }

        // Part B: Settings screen at 200% font scale
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("tab_ring").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setting_wake_time").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().assertIsDisplayed()
            composeRule.onNodeWithTag("setting_version").performScrollTo().assertIsDisplayed()
            val rowBounds = composeRule.onNodeWithTag("setting_privacy_mode").getUnclippedBoundsInRoot()
            assertTrue("Expected Privacy switch row height >= 48dp at 200%", (rowBounds.bottom - rowBounds.top) >= 48.dp)
        }
    }

    @Test
    fun settingsProblemMidSetupOffersFreshSettingsRecoveryOnRingExampleAndTour() {
        // Round 1 Points 24 & 25 + Round 2 Point 6:
        // - Partly damaged settings (canSave==true) on Tour show banner & reset button AND let Next go on keeping .damaged.
        // - Unrecoverable mid-setup corruption on Example and Ring shows fixed error banner, disables refused steps,
        //   offers "Start with fresh settings" with Privacy-off warning, and recovers cleanly.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")
        val damagedBackup = File(context.filesDir, "raavu-settings.json.damaged")

        // 1. Tour page with one bad field (canSave==true, explicit privacyMode:false):
        //    shows banner + "Start with fresh settings", AND Next stays ENABLED and advances while saving .damaged!
        val badTour = """{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"setupStep":"tour","tourPage":1,"look":"oops"}"""
        settingsFile.writeText(badTour)
        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_tour_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_settings_problem_banner").assertIsDisplayed()
            composeRule.onNodeWithTag("reset_settings_button").assertIsDisplayed()
            // Round 3 Point 9: When setup steps still work (canSave==true), Next stays the primary
            // button ON TOP and "Start with fresh settings" is placed below it!
            val nextBounds = composeRule.onNodeWithTag("setup_tour_next_button").assertIsDisplayed().getUnclippedBoundsInRoot()
            val resetBounds = composeRule.onNodeWithTag("reset_settings_button").getUnclippedBoundsInRoot()
            assertTrue(
                "Round 3 Point 9: Next button must be ABOVE 'Start with fresh settings' when setup works (nextBottom=${nextBounds.bottom}, resetTop=${resetBounds.top})",
                nextBounds.bottom <= resetBounds.top
            )
            composeRule.onNodeWithTag("setup_tour_next_button").assertIsEnabled().performClick()
            composeRule.waitUntil(10_000L) {
                damagedBackup.isFile &&
                    composeRule.onAllNodesWithText("3 of 4", substring = true).fetchSemanticsNodes().isNotEmpty()
            }
            assertEquals(badTour, damagedBackup.readText())
        }

        // 2. Example page: file becomes unparseable mid-setup -> tapping Continue shows fixed error,
        //    disables Continue, AND offers "Start with fresh settings" with Privacy-off warning!
        cleanupAllFiles(context)
        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_no_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_example_screen").fetchSemanticsNodes().isNotEmpty()
            }
            settingsFile.writeText("{broken mid example")
            composeRule.onNodeWithTag("setup_example_continue").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_example_continue").assertIsNotEnabled()
            composeRule.onNodeWithTag("reset_settings_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("confirm_reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Privacy mode will be off, so your readings show again.", substring = true)
                .assertIsDisplayed()
            composeRule.onNodeWithTag("confirm_reset_settings_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty() &&
                    damagedBackup.isFile
            }
            assertEquals("{broken mid example", damagedBackup.readText())
        }

        // 3. Ring setup page: file becomes unparseable mid-setup -> tapping "Do this later" shows
        //    fixed error, disables "Do this later", offers "Start with fresh settings", and recovers!
        cleanupAllFiles(context)
        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_yes_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("setup_ring_screen").fetchSemanticsNodes().isNotEmpty()
            }
            settingsFile.writeText("{broken mid ring")
            composeRule.onNodeWithTag("setup_later_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setup_later_button").assertIsNotEnabled()
            composeRule.onNodeWithTag("reset_settings_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("confirm_reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("confirm_reset_settings_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("setup_question_screen").fetchSemanticsNodes().isNotEmpty() &&
                    damagedBackup.isFile
            }
            assertEquals("{broken mid ring", damagedBackup.readText())
        }
    }

    @Test
    fun failedFirstSettingsEditRemainsVisibleWhenSecondQuickEditSucceeds() {
        // Round 1 Point 27 + Round 2 Point 3: Two quick changes on Settings where the first fails
        // (wake-up time sync update when raavu-sync-state.json is unreadable) and the second
        // succeeds (Compact dashboard toggle) must keep the fixed failure banner visible WITHOUT
        // scrolling across Settings, Ring, Today, and rotation until the person taps "Dismiss"!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Corrupt raavu-sync-state.json so the wake-up time sync update fails while Compact
            // dashboard succeeds right after it in the same burst!
            File(context.filesDir, "raavu-sync-state.json").writeText("{corrupt sync state")
            RaavuSyncHost.resetAndReconfigure(context)

            TodayTestOverrides.settingsWriteDelayMs = 400L
            try {
                composeRule.onNodeWithTag("setting_wake_time").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("option_480").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("option_480").performScrollTo().performClick()

                composeRule.onNodeWithTag("setting_compact_dashboard").performScrollTo().performClick()
            } finally {
                TodayTestOverrides.settingsWriteDelayMs = 0L
            }

            // Fixed banner MUST be visible WITHOUT scrolling even while Settings is scrolled down!
            composeRule.waitUntil(15_000L) {
                var ok = false
                scenario.onActivity { act ->
                    ok = act.lastSettingsSnapshot?.compactDashboard == true
                }
                ok && composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("settings_save_error_banner").assertIsDisplayed()
            composeRule.onNodeWithText("saved and is in use.", substring = true).assertIsDisplayed()
            composeRule.onNodeWithText("will try again at the next sync.", substring = true).assertIsDisplayed()

            // Navigate Back to Ring, switch to Today, re-open Settings, and rotate: banner stays visible!
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("settings_save_error_banner").assertIsDisplayed()

            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_screen").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("settings_save_error_banner").assertIsDisplayed()

            scenario.recreate()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("settings_save_error_banner").assertIsDisplayed()

            // Dismissing clears the banner cleanly.
            composeRule.onNodeWithTag("dismiss_settings_error_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty()
            }
        }
    }

    @Test
    fun failedPrivacyActivationKeepsReadingsCoveredAcrossPagesWithTryAgainAndLeaveItOff() {
        // Round 2 Points 1 & 3:
        // - Turning Privacy mode ON, leaving Settings before a slow write fails -> readings stay
        //   covered with FLAG_SECURE ON, fixed banner offers "Try again" & "Leave it off" across
        //   pages and rotation.
        // - "Leave it off" explicitly uncovers Today; "Try again" once writable succeeds and creates
        //   raavu-privacy-on, keeping readings covered even if raavu-settings.json is moved aside!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")
        val markerFile = File(context.filesDir, "raavu-privacy-on")

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Force Privacy-ON write to fail (newer schema with explicit privacyMode:false).
            val goodSettingsBytes = settingsFile.readText()
            settingsFile.writeText("""{"kind":"raavu-android-settings","schema":99,"privacyMode":false}""")
            TodayTestOverrides.settingsWriteDelayMs = 500L
            try {
                composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
                // Navigate Back to Ring -> Today BEFORE the slow write fails!
                composeRule.onNodeWithTag("settings_back_button").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("tab_today").performClick()
            } finally {
                TodayTestOverrides.settingsWriteDelayMs = 0L
            }

            // Wait for the failed Privacy-ON write: Today MUST stay covered with FLAG_SECURE ON
            // and fixed banner offering "Try again" and "Leave it off"!
            // Round 3 Point 10: Banner names Privacy mode AND cover card explains readings are
            // hidden because Privacy mode couldn't be saved (not "Privacy mode is on.").
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_retry_button").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("privacy_leave_off_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("privacy_cover_card").assertIsDisplayed()
            // Both the fixed error bar AND the PrivacyCoverCard below must clearly name Privacy mode!
            assertTrue(
                "Both bar and cover card should explain that Privacy mode couldn't be saved",
                composeRule.onAllNodesWithText("Privacy mode couldn't be saved", substring = true)
                    .fetchSemanticsNodes().size >= 2
            )
            composeRule.onNodeWithText("so Raavu is keeping your readings hidden", substring = true).assertIsDisplayed()
            assertTrue(
                "Cover card must not claim 'Privacy mode is on.' when saving failed",
                composeRule.onAllNodesWithText("Privacy mode is on.", substring = true).fetchSemanticsNodes().isEmpty()
            )
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Failed Privacy-ON MUST keep FLAG_SECURE armed", hasSecure)
            }

            // Recreate -> still covered with FLAG_SECURE on Frame 1 and Try again / Leave it off!
            scenario.recreate()
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Rotated Activity MUST keep FLAG_SECURE armed after failed Privacy-ON", hasSecure)
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_retry_button").fetchSemanticsNodes().isNotEmpty()
            }

            // Restore writable settings file and tap "Try again" -> Privacy mode saves ON, banner clears,
            // and raavu-privacy-on marker is created!
            settingsFile.writeText(goodSettingsBytes)
            composeRule.onNodeWithTag("privacy_retry_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty() &&
                    markerFile.isFile
            }
            composeRule.onNodeWithTag("privacy_cover_card").assertIsDisplayed()

            // Round 2 Point 1 end-to-end: Moving ONLY raavu-settings.json away while raavu-privacy-on
            // exists MUST still arm FLAG_SECURE on Frame 1 and keep Today covered on cold restart!
            assertTrue(settingsFile.delete())
            scenario.recreate()
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Missing settings with raavu-privacy-on MUST arm FLAG_SECURE on Frame 1", hasSecure)
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
        }

        // Also test "Leave it off" path explicitly uncovers Today and clears FLAG_SECURE.
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }
            settingsFile.writeText("""{"kind":"raavu-android-settings","schema":99,"privacyMode":false}""")
            composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_leave_off_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("privacy_leave_off_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty()
            }
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertFalse("'Leave it off' must clear FLAG_SECURE", hasSecure)
            }
        }
    }

    @Test
    fun setupSearchFinishingDuringStartupReloadsSetupToShowCandidates() {
        // Round 1 Point 12: If a ring search finishes during Activity startup/recreation AFTER the
        // initial setup snapshot was built, Setup must reload instead of staying stuck on "Looking".
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        // Put user on Setup Ring step with pretend ring enabled (fast pace).
        val stepRes = RaavuSyncHost.engineClient.updateSettings(
            context.filesDir.absolutePath,
            """{"action":"start_with_ring"}"""
        )
        assertTrue("Expected start_with_ring to succeed: $stepRes", stepRes is EngineResult.Success)
        RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)

        // Inject a search that runs and finishes while startupInFlight is STILL true, right after
        // startup's settingsSnapshot() was already captured!
        var triggered = false
        TodayTestOverrides.onStartupBeforeUiCallback = {
            if (!triggered) {
                triggered = true
                val searchDone = java.util.concurrent.CountDownLatch(1)
                val listener: (local.example.raavu.engine.SyncStatus) -> Unit = { st ->
                    if (!st.isFinding && st.candidates.isNotEmpty()) {
                        searchDone.countDown()
                    }
                }
                RaavuSyncHost.addListener(listener)
                try {
                    RaavuSyncHost.startSearch()
                    searchDone.await(10, java.util.concurrent.TimeUnit.SECONDS)
                } finally {
                    RaavuSyncHost.removeListener(listener)
                }
            }
        }
        try {
            ActivityScenario.launch(MainActivity::class.java).use {
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("setup_candidates_card").fetchSemanticsNodes().isNotEmpty()
                }
                assertTrue(triggered)
            }
        } finally {
            TodayTestOverrides.onStartupBeforeUiCallback = null
        }
    }

    @Test
    fun settingsFileBreakingWhileSettingsOpenShowsStartFreshButtonAndRecovers() {
        // Round 2 Addition A: If raavu-settings.json becomes unreadable/damaged while Settings is
        // already open, a failed edit says "Start with fresh settings first" AND Settings must
        // show the "Start with fresh settings" button so the person can recover immediately.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")
        val damagedBackup = File(context.filesDir, "raavu-settings.json.damaged")

        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isEmpty())

            // Break raavu-settings.json while Settings is already open, then scroll down and tap a switch.
            settingsFile.writeText("{broken mid settings")
            composeRule.onNodeWithTag("setting_hide_stress").performScrollTo().performClick()

            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Start with fresh settings first", substring = true).assertIsDisplayed()
            composeRule.onNodeWithTag("reset_settings_button").assertIsDisplayed().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("confirm_reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("confirm_reset_settings_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isEmpty() &&
                    damagedBackup.isFile
            }
            assertEquals("{broken mid settings", damagedBackup.readText())
        }
    }

    @Test
    fun sleepTimesSaveBehindSlowReadSurvivesImmediateRotationAndUpdatesToday() {
        // Round 2 Addition C: Sleep times must save off the Activity's read worker so rotating the
        // phone immediately after tapping Save never drops the write, and the recreated Activity
        // waits for the pending save before reading Today.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            var originalAsleepText = ""
            scenario.onActivity { act ->
                originalAsleepText = act.lastTodaySnapshot?.lastNight?.asleepText ?: ""
                assertNull(act.lastTodaySnapshot?.lastNight?.correctedLine)
            }
            assertTrue(originalAsleepText.isNotEmpty())

            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
            if (composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isEmpty()) {
                composeRule.onNodeWithTag("today_slot_night").performClick()
            }
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("correct_sleep_times_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("sleep_times_fell_asleep_row").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("sleep_times_fell_asleep_row").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("sleep_time_option_start_1").fetchSemanticsNodes().isNotEmpty()
            }
            val pickTag = if (composeRule.onAllNodesWithTag("sleep_time_option_start_2").fetchSemanticsNodes().isNotEmpty()) {
                "sleep_time_option_start_2"
            } else {
                "sleep_time_option_start_1"
            }
            composeRule.onNodeWithTag(pickTag).performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("sleep_times_save_button").fetchSemanticsNodes().isNotEmpty()
            }

            // Queue a slow Today read on the old Activity's worker AND delay the sleep-times write,
            // tap Save, and IMMEDIATELY rotate!
            TodayTestOverrides.loadDelayMs = 1500L
            TodayTestOverrides.sleepTimesWriteDelayMs = 600L
            try {
                scenario.onActivity { act -> act.onClockOrZoneChanged(false) }
                composeRule.onNodeWithTag("sleep_times_save_button").assertIsEnabled().performClick()
                scenario.recreate()
            } finally {
                TodayTestOverrides.loadDelayMs = 0L
                TodayTestOverrides.sleepTimesWriteDelayMs = 0L
            }

            // Recreated Activity MUST wait for the pending write, close the sheet, and show the
            // newly saved sleep times on Today!
            composeRule.waitUntil(15_000L) {
                var updated = false
                scenario.onActivity { act ->
                    val ln = act.lastTodaySnapshot?.lastNight
                    updated = ln != null &&
                        !ln.correctedLine.isNullOrBlank() &&
                        ln.asleepText != originalAsleepText
                }
                updated && composeRule.onAllNodesWithTag("sleep_times_sheet").fetchSemanticsNodes().isEmpty()
            }
            val sleepTimesFile = File(dbFile.parentFile, "sleep-times.json")
            assertTrue("Expected sleep-times.json on disk after mid-save rotation", sleepTimesFile.isFile)
            assertTrue(sleepTimesFile.readText().contains(SAMPLE_DAY))
        }
    }

    @Test
    fun firstSavedSettingsChangeStillReloadsTodayWhenSecondQuickChangeFails() {
        // Round 2 addition: When edit #1 saves (reloadPages=true) and edit #2 fails right behind
        // it in the same SettingsPersistence burst, applySettingsPersistenceOutcome must still
        // reload Today with edit #1's saved setting while displaying edit #2's fixed error banner!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            var genBefore = -1L
            scenario.onActivity { act ->
                val snap = act.lastTodaySnapshot!!
                genBefore = snap.snapshotGeneration
                assertFalse("Expected compactDashboard=false before edit #1", snap.compactDashboard)
            }

            val gate = java.util.concurrent.CountDownLatch(1)
            val storageDir = context.filesDir.absolutePath
            SettingsPersistence.submitUpdate(
                activatingPrivacy = false,
                reloadPages = true,
                resetHeldMoment = false
            ) {
                gate.await(5, java.util.concurrent.TimeUnit.SECONDS)
                RaavuSyncHost.engineClient.updateSettings(
                    storageDir = storageDir,
                    patchJson = """{"compactDashboard":true,"appVersion":"0.7.5","buildNumber":"1","use24HourClock":false,"phoneUseImperial":false,"localeId":"en-US"}"""
                )
            }
            SettingsPersistence.submitUpdate(
                activatingPrivacy = false,
                reloadPages = false,
                resetHeldMoment = false
            ) {
                EngineResult.Failure(
                    local.example.raavu.engine.EngineError(
                        "settings_save_failed",
                        "Second change couldn't be saved."
                    )
                )
            }
            gate.countDown()

            composeRule.waitUntil(15_000L) {
                var reloadedCompact = false
                scenario.onActivity { act ->
                    val snap = act.lastTodaySnapshot
                    reloadedCompact = snap != null &&
                        snap.snapshotGeneration > genBefore &&
                        snap.compactDashboard
                }
                reloadedCompact &&
                    composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Second change couldn't be saved.", substring = true).assertIsDisplayed()
        }
    }

    @Test
    fun failedPrivacyActivationStaysCoveredFromFrameOneAfterProcessDeath() {
        // Round 2 Point 2 + Round 3 Point 1 (Codex #1 & #2):
        // Case 1 (Codex #1 failure): Privacy-ON write is STILL WAITING when onSaveInstanceState runs,
        //   write then fails (disk stays privacyMode:false), and process dies (new processId) ->
        //   Frame 1 MUST arm FLAG_SECURE and keep readings covered with "Try again" and "Leave it off"!
        // Case 2 (Codex #1 success): Privacy-ON write is WAITING when onSaveInstanceState runs,
        //   write then SUCCEEDS (disk now explicitly says privacyMode:true), and process dies ->
        //   Frame 1 stays covered with "Privacy mode is on." and ZERO error bar!
        // Case 3 (Codex #2 stale Bundle in SAME process): Two failures saved into Bundle, then
        //   "Start with fresh settings" succeeds in the SAME process before recreate completes ->
        //   same processId ignores the stale Bundle -> NO error bar, NOT covered, FLAG_SECURE OFF!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")

        // Case 1 (Codex #1 failure while waiting -> process death -> covered on Frame 1):
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Newer schema with explicit privacyMode:false causes delayed Privacy-ON write to fail.
            settingsFile.writeText("""{"kind":"raavu-android-settings","schema":99,"privacyMode":false}""")
            TodayTestOverrides.settingsWriteDelayMs = 800L
            try {
                composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
                // Navigate to Today while the Privacy-ON write is STILL WAITING!
                composeRule.onNodeWithTag("settings_back_button").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("tab_today").performClick()
                assertTrue("Write must still be waiting before onSaveInstanceState", SettingsPersistence.isPrivacyActivationPending())

                // Right AFTER old onSaveInstanceState saved (privacyUnsettled=true, failures=[]),
                // let the delayed write fail and simulate real process death (new processId)!
                var hookRan = false
                TodayTestOverrides.onBeforeRestoreStateCallback = {
                    if (!hookRan) {
                        hookRan = true
                        TodayTestOverrides.onBeforeRestoreStateCallback = null
                        SettingsPersistence.awaitPending()
                        SettingsPersistence.simulateProcessDeathForTest()
                    }
                }
                scenario.recreate()
                assertTrue(hookRan)
            } finally {
                TodayTestOverrides.settingsWriteDelayMs = 0L
                TodayTestOverrides.onBeforeRestoreStateCallback = null
            }

            // Frame 1 MUST arm FLAG_SECURE, restore failed Privacy-ON, and explain why readings are hidden!
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Frame 1 after process death MUST arm FLAG_SECURE from savedInstanceState", hasSecure)
                assertTrue("SettingsPersistence must restore privacyActivationFailed", SettingsPersistence.isPrivacyActivationFailed())
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("privacy_retry_button").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("privacy_leave_off_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("so Raavu is keeping your readings hidden", substring = true).assertIsDisplayed()
            assertTrue("Readings MUST stay hidden after process death", composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())

            // Tapping "Leave it off" cleanly uncovers Today and clears FLAG_SECURE.
            composeRule.onNodeWithTag("privacy_leave_off_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty()
            }
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertFalse("'Leave it off' must clear FLAG_SECURE after process death recovery", hasSecure)
            }
        }

        // Case 2 (Codex #1 control: Privacy-ON waiting -> saved -> write SUCCEEDS -> process death -> covered, ZERO error bar):
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            TodayTestOverrides.settingsWriteDelayMs = 800L
            try {
                composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
                composeRule.onNodeWithTag("settings_back_button").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("tab_today").performClick()
                assertTrue(SettingsPersistence.isPrivacyActivationPending())

                var hookRan = false
                TodayTestOverrides.onBeforeRestoreStateCallback = {
                    if (!hookRan) {
                        hookRan = true
                        TodayTestOverrides.onBeforeRestoreStateCallback = null
                        SettingsPersistence.awaitPending()
                        SettingsPersistence.simulateProcessDeathForTest()
                    }
                }
                scenario.recreate()
                assertTrue(hookRan)
            } finally {
                TodayTestOverrides.settingsWriteDelayMs = 0L
                TodayTestOverrides.onBeforeRestoreStateCallback = null
            }

            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Settled Privacy-ON must keep FLAG_SECURE armed", hasSecure)
                assertFalse("Settled Privacy-ON must NOT restore as failed", SettingsPersistence.isPrivacyActivationFailed())
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("Settled Privacy-ON must show NO error banner", composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty())
            composeRule.onNodeWithText("Privacy mode is on.", substring = true).assertIsDisplayed()
        }

        // Case 3 (Codex #2: Stale Bundle in SAME process after Start fresh MUST be ignored):
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            settingsFile.writeText("{broken before stale bundle")
            composeRule.onNodeWithTag("setting_compact_dashboard").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_retry_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }

            // Right AFTER old onSaveInstanceState captured BOTH failures + privacyUnsettled=true,
            // complete "Start with fresh settings" in the SAME process! New onCreate MUST trust
            // live SettingsPersistence (same processId) and ignore the stale Bundle!
            var resetRan = false
            val storagePath = context.filesDir.absolutePath
            TodayTestOverrides.onBeforeRestoreStateCallback = {
                if (!resetRan) {
                    resetRan = true
                    TodayTestOverrides.onBeforeRestoreStateCallback = null
                    SettingsPersistence.submitUpdate(
                        activatingPrivacy = false,
                        reloadPages = true,
                        resetHeldMoment = true,
                        isResetAction = true,
                        changeKind = SettingsPersistence.ChangeKind.RESET
                    ) {
                        RaavuSyncHost.engineClient.updateSettings(
                            storageDir = storagePath,
                            patchJson = """{"action":"reset_settings","keepSetupCompleted":true,"appVersion":"0.7.5","buildNumber":"1","use24HourClock":false,"phoneUseImperial":false,"localeId":"en-US"}"""
                        )
                    }
                    SettingsPersistence.awaitPending()
                }
            }
            try {
                scenario.recreate()
                assertTrue(resetRan)
            } finally {
                TodayTestOverrides.onBeforeRestoreStateCallback = null
            }

            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue("Stale Bundle from same process must NOT resurrect old error banner", composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty())
            assertTrue("Stale Bundle from same process must NOT cover Today", composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isEmpty())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertFalse("Same-process reset must clear FLAG_SECURE even with stale Bundle", hasSecure)
            }
        }
    }

    @Test
    fun successfulStartFreshClearsFailedPrivacyAndJoinedErrorsAndErrorBarKeepsButtonsInViewAt200Percent() {
        // Round 2 comment 8181702636 Points 3 & 4:
        // - Point 3: When a broken file causes Compact dashboard AND Privacy mode ON to fail
        //   (joined failure + settingsSaveErrorPrivacyFailed=true), tapping "Start with fresh settings"
        //   must clear EVERY earlier failure and the bar cleanly (even though fresh settings have Privacy OFF).
        // - Point 4: At 200% font scale on 320x640, two joined messages inside SettingsSaveErrorBar
        //   scroll inside a bounded height while "Try again", "Leave it off", and "Dismiss" stay in view!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")
        val damagedBackup = File(context.filesDir, "raavu-settings.json.damaged")

        // Part 1 (Point 3): Broken file -> failed Compact + failed Privacy-ON -> Start fresh clears bar & cover!
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            settingsFile.writeText("{broken before privacy on")
            composeRule.onNodeWithTag("setting_compact_dashboard").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_retry_button").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("privacy_leave_off_button").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("More than one settings change couldn't be saved.", substring = true)
                .assertIsDisplayed()

            // Start fresh -> MUST clear EVERY earlier failure and the bar completely (and clear FLAG_SECURE)!
            composeRule.onNodeWithTag("reset_settings_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("confirm_reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("confirm_reset_settings_button").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isEmpty() &&
                    damagedBackup.isFile
            }
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertFalse("Successful Start fresh must clear FLAG_SECURE", hasSecure)
            }
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty())
        }

        // Part 2 (Point 4): At 200% font scale on 320x640, two long joined messages scroll inside
        // SettingsSaveErrorBar's bounded text region while action buttons stay completely in view!
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        runShellCommand("settings put system font_scale 2.0")
        waitForFontScale(2.0f)

        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            val gate = java.util.concurrent.CountDownLatch(1)
            SettingsPersistence.submitUpdate(
                activatingPrivacy = false,
                reloadPages = false,
                resetHeldMoment = false,
                changeKind = SettingsPersistence.ChangeKind.WAKE_TIME
            ) {
                gate.await(5, java.util.concurrent.TimeUnit.SECONDS)
                EngineResult.Failure(
                    local.example.raavu.engine.EngineError(
                        "wake_sync_save_failed",
                        "Your wake-up time was saved, but your ring settings file couldn't be updated just now. Raavu will try again next time it opens."
                    )
                )
            }
            SettingsPersistence.submitUpdate(
                activatingPrivacy = true,
                reloadPages = true,
                resetHeldMoment = false,
                changeKind = SettingsPersistence.ChangeKind.PRIVACY_ON
            ) {
                EngineResult.Failure(
                    local.example.raavu.engine.EngineError(
                        "settings_damaged_reset_required",
                        "Earlier settings couldn't be read, so that change wasn't saved. Start with fresh settings first."
                    )
                )
            }
            gate.countDown()

            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_retry_button").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("privacy_leave_off_button").fetchSemanticsNodes().isNotEmpty()
            }
            // Round 3 Point 8: Bottom scroll fade indicator MUST be shown when error text overflows!
            composeRule.onNodeWithTag("settings_save_error_scroll_fade").assertIsDisplayed()
            val barBounds = composeRule.onNodeWithTag("settings_save_error_banner").getUnclippedBoundsInRoot()
            val textBounds = composeRule.onNodeWithTag("settings_save_error_text_scroll").getUnclippedBoundsInRoot()
            val retryBounds = composeRule.onNodeWithTag("privacy_retry_button").assertIsDisplayed().getUnclippedBoundsInRoot()
            val leaveBounds = composeRule.onNodeWithTag("privacy_leave_off_button").assertIsDisplayed().getUnclippedBoundsInRoot()
            assertTrue(
                "Point 4: Error bar height must be bounded at 200% font scale (top=${barBounds.top}, bottom=${barBounds.bottom})",
                barBounds.bottom < 420.dp
            )
            assertTrue(
                "Point 4: Only text region scrolls with bounded height <= 160dp (height=${textBounds.bottom - textBounds.top})",
                (textBounds.bottom - textBounds.top) <= 160.dp
            )
            assertTrue(
                "Point 4: 'Try again' button must remain fully inside screen at 200% (bottom=${retryBounds.bottom})",
                retryBounds.bottom <= 640.dp
            )
            assertTrue(
                "Point 4: 'Leave it off' button must remain fully inside screen at 200% (bottom=${leaveBounds.bottom})",
                leaveBounds.bottom <= 640.dp
            )
            // Round 3 Point 5: Tapping "Leave it off" removes ONLY the Privacy failure, uncovers
            // Today, and leaves the unrelated wake-up failure visible with "Dismiss"!
            composeRule.onNodeWithTag("privacy_leave_off_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_retry_button").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("dismiss_settings_error_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("dismiss_settings_error_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty()
            }
        }
    }

    @Test
    fun brokenSettingsWhileAppOpenCoversCachedTrendsImmediatelyDuringSlowReload() {
        // Round 3 Point 2 (Codex #3): When Trends is already cached in memory and raavu-settings.json
        // breaks while Settings is open, BOTH a failed settings save AND closing Settings back to
        // Trends MUST check the settings file on disk (never cached settingsSnapshotState) and arm
        // PrivacyCover + FLAG_SECURE IMMEDIATELY before any slow reload finishes!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            // Populate Trends cache so trendsSnapshotState holds real scores/charts in memory.
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isNotEmpty()
            }

            // Open Ring -> Settings, break raavu-settings.json, slow reloads to 2.5s, and fail a save.
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            settingsFile.writeText("{broken mid session")
            TodayTestOverrides.loadDelayMs = 2_500L
            try {
                composeRule.onNodeWithTag("setting_compact_dashboard").performScrollTo().performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
                }
                // FLAG_SECURE must ALREADY be armed on failed save!
                scenario.onActivity { act ->
                    val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                    assertTrue("Failed save on broken file MUST arm FLAG_SECURE immediately", hasSecure)
                }
                // Return to Trends while the 2.5s Trends reload is STILL waiting!
                composeRule.onNodeWithTag("settings_back_button").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("tab_trends").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("tab_trends").performClick()
                // Cached Trends scores MUST NOT flash even for a frame during the slow reload!
                composeRule.waitForIdle()
                composeRule.onNodeWithTag("privacy_cover_card").assertIsDisplayed()
                assertTrue(
                    "Cached Trends scores must stay covered during slow reload after file breaks",
                    composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isEmpty()
                )
            } finally {
                TodayTestOverrides.loadDelayMs = 0L
            }
        }

        // Also test closing Settings after file breaks on disk WITHOUT even tapping a failing switch!
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            settingsFile.writeText("{broken silently on disk")
            TodayTestOverrides.loadDelayMs = 2_500L
            try {
                composeRule.onNodeWithTag("settings_back_button").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("tab_trends").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("tab_trends").performClick()
                composeRule.waitForIdle()
                composeRule.onNodeWithTag("privacy_cover_card").assertIsDisplayed()
                assertTrue(composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isEmpty())
                scenario.onActivity { act ->
                    val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                    assertTrue("Returning to Trends after silent disk break MUST arm FLAG_SECURE immediately", hasSecure)
                }
            } finally {
                TodayTestOverrides.loadDelayMs = 0L
            }
        }
    }

    @Test
    fun resetSettingsDialogShowsPrivacyWarningFirstAt640x320AndOmitsCopyWhenFileMissing() {
        // Round 3 Point 3 (Codex #4):
        // Part A: At 640x320 dp with 200% font scale, "Start with fresh settings?" scrolls its
        //   body text, puts "Privacy mode will be off, so your readings show again." FIRST (visible
        //   immediately without scrolling), and keeps Cancel and Start fresh buttons inside the screen!
        // Part B: When ONLY raavu-privacy-on exists (no raavu-settings.json on disk), the dialog
        //   does NOT promise to keep a copy of an earlier settings file!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        val settingsFile = File(context.filesDir, "raavu-settings.json")
        val markerFile = File(context.filesDir, "raavu-privacy-on")

        // Part A: 640x320 dp (640x320 @ 160 dpi) + 200% text on Setup Question with broken settings
        // (no saved ring / data so Setup Question opens directly with "Start with fresh settings").
        settingsFile.writeText("{broken for 640x320 dialog")
        runShellCommand("wm size 640x320")
        runShellCommand("wm density 160")
        runShellCommand("settings put system font_scale 2.0")
        waitForFontScale(2.0f)
        try {
            ActivityScenario.launch(MainActivity::class.java).use {
                composeRule.waitUntil(15_000L) {
                    composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("reset_settings_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("reset_settings_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("reset_settings_confirm_text_scroll").assertIsDisplayed()
                composeRule.onNodeWithText("Privacy mode will be off, so your readings show again.", substring = true)
                    .assertIsDisplayed()
                composeRule.onNodeWithText("keep your earlier settings file", substring = true)
                    .assertExists()
                val cancelBounds = composeRule.onNodeWithTag("cancel_reset_settings_button").assertIsDisplayed().getUnclippedBoundsInRoot()
                val confirmBounds = composeRule.onNodeWithTag("confirm_reset_settings_button").assertIsDisplayed().getUnclippedBoundsInRoot()
                assertTrue(
                    "Cancel button must stay in view at 640x320 200% (bottom=${cancelBounds.bottom})",
                    cancelBounds.bottom <= 320.dp
                )
                assertTrue(
                    "Start fresh button must stay in view at 640x320 200% (bottom=${confirmBounds.bottom})",
                    confirmBounds.bottom <= 320.dp
                )
            }
        } finally {
            runShellCommand("wm size 320x640")
            runShellCommand("wm density 160")
            restoreFontScale("1.0")
        }

        // Part B: Only raavu-privacy-on exists (NO raavu-settings.json) -> dialog MUST NOT promise
        // to keep a copy of an earlier settings file!
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markerFile.writeText("")
        assertFalse(settingsFile.exists())

        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("reset_settings_button").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("reset_settings_confirm_dialog").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Privacy mode will be off, so your readings show again. Raavu will start with default settings.", substring = true)
                .assertIsDisplayed()
            assertTrue(
                "Dialog must NOT promise to keep a copy when raavu-settings.json does not exist",
                composeRule.onAllNodesWithText("keep your earlier settings file", substring = true).fetchSemanticsNodes().isEmpty()
            )
            composeRule.onNodeWithTag("cancel_reset_settings_button").performClick()
        }
    }

    @Test
    fun failedWakeSyncSaveUsesNewWakeTimeAfterReopenInSameProcess() {
        // Round 3 Point 4 & Note (B): When writing sync's own copy (`raavu-sync-state.json`) fails
        // on a Wake-up time change, reopening MainActivity in the SAME process (where RaavuSyncHost
        // returns its cached status and does NOT re-run AndroidSyncController.init) MUST still use
        // the new wake-up time from `raavu-settings.json` for Today and for sync!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val morning815 = unixSeconds(2026, 11, 16, 8, 15, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morning815 }
        TodayTestOverrides.use24HourClockOverride = true

        // Configure RaavuSyncHost with the pretend ring saved (so live sync actually runs end-to-end
        // on the SAME AndroidSyncController after reopening in the same process!).
        RaavuSyncHost.resetAndReconfigure(context)
        RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
        RaavuSyncHost.engineClient.resetPretendRing()
        val foundLatch = java.util.concurrent.CountDownLatch(1)
        var worksId: String? = null
        val findListener: (local.example.raavu.engine.SyncStatus) -> Unit = { st ->
            val found = st.candidates.firstOrNull { it.displayName.contains("R09", ignoreCase = true) && !it.displayName.contains("No answer", ignoreCase = true) && !it.displayName.contains("Stops", ignoreCase = true) }
                ?: st.candidates.firstOrNull()
            if (!st.isFinding && found != null) {
                worksId = found.peripheralId
                foundLatch.countDown()
            }
        }
        RaavuSyncHost.addListener(findListener)
        try {
            RaavuSyncHost.startSearch()
            assertTrue("Pretend ring search timed out", foundLatch.await(15, java.util.concurrent.TimeUnit.SECONDS))
        } finally {
            RaavuSyncHost.removeListener(findListener)
        }
        val syncedLatch = java.util.concurrent.CountDownLatch(1)
        val saveListener: (local.example.raavu.engine.SyncStatus) -> Unit = { st ->
            if (st.hasRing && !st.isSyncing && st.hasData) {
                syncedLatch.countDown()
            }
        }
        RaavuSyncHost.addListener(saveListener)
        try {
            RaavuSyncHost.chooseRing(requireNotNull(worksId), confirmed = true)
            assertTrue("Pretend ring first sync timed out", syncedLatch.await(15, java.util.concurrent.TimeUnit.SECONDS))
        } finally {
            RaavuSyncHost.removeListener(saveListener)
        }
        markSetupCompleteAndFeaturesSeen(context)

        val syncStateFile = File(context.filesDir, "raavu-sync-state.json")
        val settingsFile = File(context.filesDir, "raavu-settings.json")
        assertTrue(syncStateFile.isFile)
        assertEquals(450, JSONObject(syncStateFile.readText()).getInt("wakeMinute"))

        // 1. Open app -> RaavuSyncHost already initialized and caching status with wakeMinute=450 (07:30).
        //    Block raavu-sync-state.json as a directory so saving 09:00 (540) saves raavu-settings.json
        //    but FAILS writing sync's own copy (`wake_sync_save_failed`)!
        val firstScenario = ActivityScenario.launch(MainActivity::class.java)
        try {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Replace raavu-sync-state.json with a directory so setWakeMinuteFromSettings fails!
            assertTrue(syncStateFile.delete())
            assertTrue(syncStateFile.mkdir())
            composeRule.onNodeWithTag("setting_wake_time").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("option_540").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("option_540").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("will try again at the next sync.", substring = true).assertIsDisplayed()
            assertEquals(540, JSONObject(settingsFile.readText()).getInt("wakeMinute"))
            composeRule.onNodeWithTag("dismiss_settings_error_button").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty()
            }
        } finally {
            firstScenario.close()
        }

        // 2. Reopen MainActivity in the SAME process WITHOUT resetting RaavuSyncHost (so
        //    RaavuSyncHost.ensureInitialized returns its cached status and AndroidSyncController.init
        //    does NOT run again!). First sync while raavu-sync-state.json is STILL blocked as a
        //    directory: the write failure message must stay visible (not swallowed by try?). Then
        //    unblock and sync again: message clears and wakeMinute updates to 540!
        ActivityScenario.launch(MainActivity::class.java).use {
            // At 08:15 AM with new 09:00 wake-up time, Today shows Good night (before wake) instead
            // of Good morning (after old 07:30 wake)!
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_night_page").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("btn_sync").fetchSemanticsNodes().isNotEmpty()
            }
            // Sync #1 while raavu-sync-state.json is STILL blocked -> error message stays in view!
            val revBeforeBlocked = RaavuSyncHost.latestStatus?.revision ?: -1L
            composeRule.onNodeWithTag("btn_sync").performClick()
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && st.revision > revBeforeBlocked && !st.isSyncing &&
                    st.syncProblemText?.contains("will try again at the next sync.") == true &&
                    composeRule.onAllNodesWithText("will try again at the next sync.", substring = true)
                        .fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("will try again at the next sync.", substring = true)
                .performScrollTo()
                .assertIsDisplayed()

            // Now remove the blocking directory and run Sync #2 -> error clears & copy updates to 540!
            assertTrue(syncStateFile.delete())
            val revBefore = RaavuSyncHost.latestStatus?.revision ?: -1L
            composeRule.onNodeWithTag("btn_sync").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && st.revision > revBefore && !st.isSyncing &&
                    st.syncProblemText == null && syncStateFile.isFile
            }
            assertEquals(
                "Same-process reopened sync MUST read wakeMinute 540 from raavu-settings.json",
                540,
                JSONObject(syncStateFile.readText()).getInt("wakeMinute")
            )
        }
    }

    @Test
    fun coldStartWithGoodPrivacyOnFileShowsPrivacyOnDuringSlowFirstLoad() {
        // Comment 8185159961: Cold start with Privacy mode ON and a healthy settings file must
        // show the usual "Privacy mode is on." cover during the first load (while settingsSnapshot
        // is still null) and NEVER say "couldn't be read" or flash "Open Settings".
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        val onRes = RaavuSyncHost.engineClient.updateSettings(
            context.filesDir.absolutePath,
            """{"privacyMode":true,"appVersion":"0.7.5","buildNumber":"1","use24HourClock":false,"phoneUseImperial":false,"localeId":"en-US"}"""
        )
        assertTrue("Expected Privacy ON to save cleanly: $onRes", onRes is EngineResult.Success)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        val startupReached = java.util.concurrent.CountDownLatch(1)
        val allowFinishStartup = java.util.concurrent.CountDownLatch(1)
        TodayTestOverrides.onStartupBeforeUiCallback = {
            startupReached.countDown()
            allowFinishStartup.await(15, java.util.concurrent.TimeUnit.SECONDS)
        }
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                assertTrue("Startup worker should reach callback", startupReached.await(10, java.util.concurrent.TimeUnit.SECONDS))
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
                }
                // First load has NOT applied settingsSnapshot yet!
                scenario.onActivity { act ->
                    assertNull("Expected first load to still be in flight", act.lastSettingsSnapshot)
                    val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                    assertTrue("FLAG_SECURE must be armed from Frame 1", hasSecure)
                }
                // Round 5 Point 3: Before settings load, show only the neutral cover without
                // mentioning turning off the switch (and NEVER "couldn't be read" or "Open Settings").
                composeRule.onNodeWithText("Privacy mode is on, so your readings are hidden.", substring = false)
                    .assertIsDisplayed()
                assertTrue(
                    "Before settings load, cover must NOT mention turning off the switch",
                    composeRule.onAllNodesWithText("Turn it off", substring = true).fetchSemanticsNodes().isEmpty()
                )
                assertTrue(
                    "Healthy Privacy-ON file must NEVER show 'couldn't be read' during first load",
                    composeRule.onAllNodesWithText("couldn't be read", substring = true).fetchSemanticsNodes().isEmpty()
                )
                assertTrue(
                    "Healthy Privacy-ON file must NOT show 'Open Settings' recovery button during first load",
                    composeRule.onAllNodesWithTag("privacy_cover_open_settings_button").fetchSemanticsNodes().isEmpty()
                )

                // Release first load -> editable schema-1 settings loaded, now shows full Turn-it-off guidance!
                allowFinishStartup.countDown()
                composeRule.waitUntil(15_000L) {
                    var loaded = false
                    scenario.onActivity { act ->
                        loaded = act.lastSettingsSnapshot?.privacyMode == true &&
                            act.lastSettingsSnapshot?.canSaveSettings == true
                    }
                    loaded && composeRule.onAllNodesWithText("Turn it off", substring = true)
                        .fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithText("Privacy mode is on.", substring = true).assertIsDisplayed()
                composeRule.onNodeWithText("Turn it off", substring = true).assertIsDisplayed()
                assertTrue(
                    composeRule.onAllNodesWithText("couldn't be read", substring = true).fetchSemanticsNodes().isEmpty()
                )
            }
        } finally {
            allowFinishStartup.countDown()
            TodayTestOverrides.onStartupBeforeUiCallback = null
        }
    }

    @Test
    fun turningPrivacyOnWithSlowWriteShowsPrivacyOnNotBrokenFileOnToday() {
        // Comment 8185159961: Turning Privacy mode ON with a slow write and returning to Today
        // while the old settingsSnapshot still says privacyMode=false must show the usual
        // "Privacy mode is on." cover and NEVER say "couldn't be read" or flash "Open Settings".
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            TodayTestOverrides.settingsWriteDelayMs = 2_000L
            try {
                composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
                // Return to Today BEFORE the slow 2s Privacy-ON write completes!
                composeRule.onNodeWithTag("settings_back_button").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("tab_today").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
                }
                assertTrue("Expected Privacy-ON write to still be in flight", SettingsPersistence.isPrivacyActivationPending())
                scenario.onActivity { act ->
                    assertEquals(false, act.lastSettingsSnapshot?.privacyMode)
                    val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                    assertTrue("FLAG_SECURE must stay armed while Privacy-ON is saving", hasSecure)
                }
                composeRule.onNodeWithText("Privacy mode is on.", substring = true).assertIsDisplayed()
                assertTrue(
                    "Pending Privacy-ON save must NEVER show 'couldn't be read' on Today",
                    composeRule.onAllNodesWithText("couldn't be read", substring = true).fetchSemanticsNodes().isEmpty()
                )
                assertTrue(
                    "Pending Privacy-ON save must NOT show 'Open Settings' recovery button",
                    composeRule.onAllNodesWithTag("privacy_cover_open_settings_button").fetchSemanticsNodes().isEmpty()
                )
            } finally {
                TodayTestOverrides.settingsWriteDelayMs = 0L
            }

            // Once the slow write finishes, Today stays on "Privacy mode is on." with zero error bar!
            composeRule.waitUntil(15_000L) {
                var saved = false
                scenario.onActivity { act ->
                    saved = act.lastSettingsSnapshot?.privacyMode == true &&
                        !SettingsPersistence.isPrivacyActivationPending()
                }
                saved
            }
            composeRule.onNodeWithText("Privacy mode is on.", substring = true).assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithText("couldn't be read", substring = true).fetchSemanticsNodes().isEmpty())
        }
    }

    @Test
    fun openSleepEditorClosesAndSecuresWindowWhenFileBreaksBeforeReloadOrLateChoices() {
        // Round 4 Point 1 (Codex 1):
        // Part A: Sleep editor already open, file breaks, Today reloads (minute tick) -> sheet
        //   closes, FLAG_SECURE arms, and Today shows PrivacyCover.
        // Part B: Sleep editor opens while sleepTimeChoices is in flight, file breaks before late
        //   choices arrive -> late choices are dropped, sheet closes, and FLAG_SECURE arms.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true
        val settingsFile = File(context.filesDir, "raavu-settings.json")

        // Part A: Editor open -> break file -> Today reload (minute tick) -> sheet gone & secured!
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
            if (composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isEmpty()) {
                composeRule.onNodeWithTag("today_slot_night").performClick()
            }
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("correct_sleep_times_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("sleep_times_fell_asleep_row").fetchSemanticsNodes().isNotEmpty()
            }

            // Damage settings file and simulate a minute-tick Today reload while editor is open!
            settingsFile.writeText("{broken while sleep editor open")
            scenario.onActivity { act -> act.onClockOrZoneChanged(false) }

            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("sleep_times_sheet").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Breaking settings before reload must arm FLAG_SECURE", hasSecure)
            }
        }

        // Part B: Late sleepTimeChoices result arriving AFTER file broke must be dropped!
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_night")
            if (composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isEmpty()) {
                composeRule.onNodeWithTag("today_slot_night").performClick()
            }
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("correct_sleep_times_button").fetchSemanticsNodes().isNotEmpty()
            }

            // Hold openSleepTimes() at SleepTimesPersistence.awaitPending() before sleepTimeChoices returns!
            val gateStarted = java.util.concurrent.CountDownLatch(1)
            val releaseGate = java.util.concurrent.CountDownLatch(1)
            SleepTimesPersistence.submitCorrection(dayIso = "1999-01-01", resetToRing = false) {
                gateStarted.countDown()
                releaseGate.await(10, java.util.concurrent.TimeUnit.SECONDS)
                EngineResult.Success(
                    local.example.raavu.engine.SleepTimeCorrectionResult(
                        saved = false,
                        errorMessage = null,
                        refreshedChoices = null
                    )
                )
            }
            assertTrue(gateStarted.await(5, java.util.concurrent.TimeUnit.SECONDS))
            try {
                composeRule.onNodeWithTag("correct_sleep_times_button").performScrollTo().performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("sleep_times_sheet").fetchSemanticsNodes().isNotEmpty()
                }
                assertTrue(composeRule.onAllNodesWithTag("sleep_times_fell_asleep_row").fetchSemanticsNodes().isEmpty())

                // Break settings BEFORE releasing the late choices response (no Today reload triggered!).
                settingsFile.writeText("{broken before late sleep choices")
            } finally {
                releaseGate.countDown()
            }

            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("sleep_times_sheet").fetchSemanticsNodes().isEmpty() &&
                    composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("sleep_times_fell_asleep_row").fetchSemanticsNodes().isEmpty())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Late sleep times result after broken settings must arm FLAG_SECURE", hasSecure)
            }
        }
    }

    @Test
    fun inTabRevealsCheckBrokenSettingsAndHideCachedReadingsWithoutOpening() {
        // Round 4 Point 2 (Codex 2): Tapping "Show today's numbers" on Good night, opening folded
        // morning scores on Day, or tapping "more" in Last week on Trends after the settings file
        // breaks must re-check disk, secure the window, cover the page, and NEVER reveal readings!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val night1am = unixSeconds(2026, 11, 16, 1, 0, TIME_ZONE_CHICAGO)
        val day2pm = unixSeconds(2026, 11, 16, 14, 0, TIME_ZONE_CHICAGO)
        val settingsFile = File(context.filesDir, "raavu-settings.json")

        // 1. Good night -> break file -> tap "Show today's numbers" -> covered, no hero scores!
        writeSyncedStateFile(context, syncUnix = night1am - 300L, stepsReadUnix = night1am - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { night1am }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("show_numbers_button").fetchSemanticsNodes().isNotEmpty()
            }
            settingsFile.writeText("{broken before show numbers")
            composeRule.onNodeWithTag("show_numbers_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Show today's numbers on broken file must arm FLAG_SECURE", hasSecure)
            }
        }

        // 2. Folded morning scores (14:00 Day) -> break file -> tap folded row -> covered, no hero!
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = day2pm - 300L, stepsReadUnix = day2pm - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.clockUnixSecondsProvider = { day2pm }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_list").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_hero")
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("morning_scores_folded").fetchSemanticsNodes().isNotEmpty()
            }
            settingsFile.writeText("{broken before morning fold")
            composeRule.onNodeWithTag("morning_scores_folded").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Opening folded morning scores on broken file must arm FLAG_SECURE", hasSecure)
            }
        }

        // 3. Trends -> Last week "more" -> break file -> tap "more" -> covered, no week_review_more_content!
        cleanupAllFiles(context)
        val syncDb = SampleDataSupport.syncDatabaseFile(context)
        dbFile.copyTo(syncDb, overwrite = true)
        val fullSyncUnix = unixSeconds(2026, 11, 16, 7, 45, TIME_ZONE_CHICAGO)
        val swiftEpochOffset = 978_307_200L
        File(context.filesDir, "raavu-sync-state.json").writeText(
            JSONObject().apply {
                put("schemaVersion", 1)
                put("wakeMinute", 450)
                put("phoneHasData", true)
                put("zoneOpen", false)
                put(
                    "syncLog",
                    JSONObject().apply {
                        put("lastGoodSync", (fullSyncUnix - swiftEpochOffset).toDouble())
                        put("lastFullSync", (fullSyncUnix - swiftEpochOffset).toDouble())
                        put("stepsReadAt", (fullSyncUnix - swiftEpochOffset).toDouble())
                        put("yesterdaysStepsReadAt", (fullSyncUnix - swiftEpochOffset).toDouble())
                    }
                )
            }.toString()
        )
        RaavuSyncHost.resetAndReconfigure(context)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.dbPathOverride = null
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("tab_trends").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_list").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("trends_week_review_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_week_review")
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("week_review_more_button").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("week_review_more_content").fetchSemanticsNodes().isEmpty())
            settingsFile.writeText("{broken before week more")
            composeRule.onNodeWithTag("week_review_more_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("week_review_more_content").fetchSemanticsNodes().isEmpty())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Expanding Last week on broken file must arm FLAG_SECURE", hasSecure)
            }
        }
    }

    @Test
    fun privacyCoverUpdatesImmediatelyOnTrendsWhenFileBreaksOrRecoversDuringSlowReload() {
        // Round 4 Point 3 (Codex 3):
        // Direction A: Cache Trends with healthy Privacy ON -> break file -> open Settings (loads
        //   damage & disables switch) -> return to Trends during a slow reload -> Trends shows the
        //   file-problem cover immediately (NOT the old "Turn it off in Ring tab > Settings > Display").
        // Direction B: Cache Trends with missing settings + privacy marker -> restore healthy
        //   Privacy-ON file -> switch away and back to Trends during a slow reload -> Trends shows
        //   "Privacy mode is on." immediately (NOT the old "Your settings file is missing").
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        val settingsFile = File(context.filesDir, "raavu-settings.json")
        val markerFile = File(context.filesDir, "raavu-privacy-on")

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        // Direction A: Healthy Privacy ON cached on Trends -> break file -> Settings sees damage -> Trends slow reload
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        assertTrue(
            RaavuSyncHost.engineClient.updateSettings(
                context.filesDir.absolutePath,
                """{"privacyMode":true,"appVersion":"0.7.5","buildNumber":"1","use24HourClock":false,"phoneUseImperial":false,"localeId":"en-US"}"""
            ) is EngineResult.Success
        )
        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithText("Privacy mode is on.", substring = true).fetchSemanticsNodes().isNotEmpty()
            }
            // Break file, open Settings so Settings reloads as damaged and disables Privacy switch.
            settingsFile.writeText("{broken while trends cached healthy privacy")
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("reset_settings_button").fetchSemanticsNodes().isNotEmpty()
            }

            // Hold drainTrendsReloadQueue() at SleepTimesPersistence.awaitPending() so Trends MUST
            // render from the old cached trendsSnapshot ("Privacy mode is on.") while Settings already
            // holds the broken-file snapshot! Old page cover MUST NOT win!
            val gateAStarted = java.util.concurrent.CountDownLatch(1)
            val releaseGateA = java.util.concurrent.CountDownLatch(1)
            SleepTimesPersistence.submitCorrection(dayIso = "1999-01-01", resetToRing = false) {
                gateAStarted.countDown()
                releaseGateA.await(10, java.util.concurrent.TimeUnit.SECONDS)
                EngineResult.Success(
                    local.example.raavu.engine.SleepTimeCorrectionResult(
                        saved = false,
                        errorMessage = null,
                        refreshedChoices = null
                    )
                )
            }
            assertTrue(gateAStarted.await(5, java.util.concurrent.TimeUnit.SECONDS))
            try {
                composeRule.onNodeWithTag("settings_back_button").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("tab_trends").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("tab_trends").performClick()
                composeRule.waitForIdle()
                composeRule.onNodeWithText("couldn't be read", substring = true).assertIsDisplayed()
                assertTrue(
                    "Old healthy Privacy cover must NOT win when file is broken",
                    composeRule.onAllNodesWithText("Privacy mode is on.", substring = true).fetchSemanticsNodes().isEmpty()
                )
            } finally {
                releaseGateA.countDown()
            }
        }

        // Direction B: Missing settings + marker cached on Trends -> repair with healthy Privacy ON -> Trends slow reload
        cleanupAllFiles(context)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markerFile.writeText("")
        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("tab_trends").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithText("Your settings file is missing", substring = true).fetchSemanticsNodes().isNotEmpty()
            }
            // Repair settings file on disk while keeping Privacy mode ON.
            settingsFile.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"seenFeatures":["sleep-times","sleep-need","day-order","privacy"]}""")
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("ring_tab_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Hold drainTrendsReloadQueue() at SleepTimesPersistence.awaitPending() so Trends MUST
            // render from the old cached missing-file trendsSnapshot! Old cover MUST NOT win!
            val gateBStarted = java.util.concurrent.CountDownLatch(1)
            val releaseGateB = java.util.concurrent.CountDownLatch(1)
            SleepTimesPersistence.submitCorrection(dayIso = "1999-01-01", resetToRing = false) {
                gateBStarted.countDown()
                releaseGateB.await(10, java.util.concurrent.TimeUnit.SECONDS)
                EngineResult.Success(
                    local.example.raavu.engine.SleepTimeCorrectionResult(
                        saved = false,
                        errorMessage = null,
                        refreshedChoices = null
                    )
                )
            }
            assertTrue(gateBStarted.await(5, java.util.concurrent.TimeUnit.SECONDS))
            try {
                composeRule.onNodeWithTag("tab_trends").performClick()
                composeRule.waitForIdle()
                // While settings reload for the newly repaired file is still queued behind the
                // held Trends read, show only the neutral Privacy-on text (never the old missing-file
                // cover, and never "Turn it off" until editable settings load).
                composeRule.onNodeWithText("Privacy mode is on, so your readings are hidden.", substring = false)
                    .assertIsDisplayed()
                assertTrue(
                    "Old missing-file cover must NOT win after file is repaired with Privacy ON",
                    composeRule.onAllNodesWithText("Your settings file is missing", substring = true).fetchSemanticsNodes().isEmpty()
                )
                assertTrue(
                    composeRule.onAllNodesWithText("Turn it off", substring = true).fetchSemanticsNodes().isEmpty()
                )
            } finally {
                releaseGateB.countDown()
            }
        }
    }

    @Test
    fun privacyRetryDisablesBarButtonsUntilSaveEnds() {
        // Round 4 Point 5: After tapping "Try again" in the Privacy error bar, both "Try again"
        // and "Leave it off" stay disabled until the retry finishes so conflicting taps cannot race.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")

        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            val goodSettingsBytes = settingsFile.readText()
            settingsFile.writeText("""{"kind":"raavu-android-settings","schema":99,"privacyMode":false}""")
            composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_retry_button").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("privacy_leave_off_button").fetchSemanticsNodes().isNotEmpty()
            }

            // Tap "Try again" with a 1.5s slow retry (still failing): both buttons MUST disable while saving
            // and re-enable once the failed retry finishes!
            TodayTestOverrides.settingsWriteDelayMs = 1_500L
            try {
                composeRule.onNodeWithTag("privacy_retry_button").assertIsEnabled().performClick()
                composeRule.onNodeWithTag("privacy_retry_button").assertIsNotEnabled()
                composeRule.onNodeWithTag("privacy_leave_off_button").assertIsNotEnabled()
            } finally {
                TodayTestOverrides.settingsWriteDelayMs = 0L
            }
            composeRule.waitUntil(10_000L) {
                try {
                    composeRule.onNodeWithTag("privacy_retry_button").assertIsEnabled()
                    composeRule.onNodeWithTag("privacy_leave_off_button").assertIsEnabled()
                    true
                } catch (_: AssertionError) {
                    false
                }
            }

            // Now restore writable settings, tap "Try again" with a 1s delay -> disabled during save,
            // then bar clears cleanly once Privacy mode ON saves!
            settingsFile.writeText(goodSettingsBytes)
            TodayTestOverrides.settingsWriteDelayMs = 1_000L
            try {
                composeRule.onNodeWithTag("privacy_retry_button").performClick()
                composeRule.onNodeWithTag("privacy_retry_button").assertIsNotEnabled()
                composeRule.onNodeWithTag("privacy_leave_off_button").assertIsNotEnabled()
            } finally {
                TodayTestOverrides.settingsWriteDelayMs = 0L
            }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty()
            }
        }
    }

    @Test
    fun openingFoldedCardWithBrokenSettingsCoversWithoutOpeningOrSaving() {
        // Round 4 addition (comment 8187509095): Opening a folded card after raavu-settings.json
        // breaks must re-check disk, arm FLAG_SECURE, cover Today, keep the card closed, and save
        // nothing to raavu-sync-state.json.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")
        val stateFile = File(context.filesDir, "raavu-sync-state.json")

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("today_list").performScrollToKey("slot_${SAMPLE_DAY}_Readiness")
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("today_slot_Readiness").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty())
            assertEquals("", JSONObject(stateFile.readText()).optString("openCards"))

            settingsFile.writeText("{broken before opening folded card")
            composeRule.onNodeWithTag("today_slot_Readiness").performClick()

            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("couldn't be read", substring = true).assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("fold_less_Readiness").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
            FoldPersistence.awaitPending()
            assertEquals("", JSONObject(stateFile.readText()).optString("openCards"))
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Opening a folded card on broken settings must arm FLAG_SECURE", hasSecure)
                val slot = act.lastTodaySnapshot?.slots?.firstOrNull { it.key == "Readiness" }
                assertFalse("Folded card must not open in cached snapshot", slot?.isOpen == true)
            }
        }
    }

    @Test
    fun openingTodayExplainerWithBrokenSettingsCoversWithoutOpeningSheet() {
        // Round 4 addition (comment 8187509095): Tapping a Today explainer after raavu-settings.json
        // breaks must re-check disk, arm FLAG_SECURE, cover Today, and never open the sheet.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("hero_score_Readiness").fetchSemanticsNodes().isNotEmpty()
            }

            settingsFile.writeText("{broken before opening today explainer")
            composeRule.onNodeWithTag("hero_score_Readiness").performScrollTo().performClick()

            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("couldn't be read", substring = true).assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("metric_explainer_sheet").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("explainer_sheet_title").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Opening a Today explainer on broken settings must arm FLAG_SECURE", hasSecure)
            }
        }
    }

    @Test
    fun openingTrendsExplainerWithBrokenSettingsCoversWithoutOpeningSheet() {
        // Round 4 addition (comment 8187509095): Tapping a Trends explainer after raavu-settings.json
        // breaks must re-check disk, arm FLAG_SECURE, cover Trends, and never open the sheet.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        val settingsFile = File(context.filesDir, "raavu-settings.json")

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("tab_trends").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_list").fetchSemanticsNodes().isNotEmpty() &&
                    composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("trends_list").performScrollToKey("trends_scores")
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodes(hasContentDescription("About Readiness")).fetchSemanticsNodes().isNotEmpty()
            }

            settingsFile.writeText("{broken before opening trends explainer")
            composeRule.onNode(hasContentDescription("About Readiness")).performClick()

            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("couldn't be read", substring = true).assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("metric_explainer_sheet").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("explainer_sheet_title").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isEmpty())
            scenario.onActivity { act ->
                val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                assertTrue("Opening a Trends explainer on broken settings must arm FLAG_SECURE", hasSecure)
            }
        }
    }

    @Test
    fun wakeSyncErrorBarClearsAutomaticallyAfterRepairSyncWhileKeepingUnrelatedFailure() {
        // Round 5 Point 1 (Codex 1): Leaving the wake-up sync error bar open, restoring access to
        // raavu-sync-state.json, and syncing must clear ONLY wake_sync_save_failed without a tap,
        // while keeping any second unrelated open failure in the bar.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val morningUnix = unixSeconds(2026, 11, 16, 8, 15, TIME_ZONE_CHICAGO)
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }
        TodayTestOverrides.use24HourClockOverride = true

        RaavuSyncHost.resetAndReconfigure(context)
        RaavuSyncHost.engineClient.setPretendRingMode(enabled = true, fastPace = true)
        RaavuSyncHost.engineClient.resetPretendRing()
        var worksId: String? = null
        val foundLatch = java.util.concurrent.CountDownLatch(1)
        val findListener: (local.example.raavu.engine.SyncStatus) -> Unit = { st ->
            val found = st.candidates.firstOrNull {
                it.displayName.contains("R09", ignoreCase = true) &&
                    !it.displayName.contains("No answer", ignoreCase = true) &&
                    !it.displayName.contains("Stops", ignoreCase = true)
            } ?: st.candidates.firstOrNull()
            if (!st.isFinding && found != null) {
                worksId = found.peripheralId
                foundLatch.countDown()
            }
        }
        RaavuSyncHost.addListener(findListener)
        try {
            RaavuSyncHost.startSearch()
            assertTrue("Pretend ring search timed out", foundLatch.await(15, java.util.concurrent.TimeUnit.SECONDS))
        } finally {
            RaavuSyncHost.removeListener(findListener)
        }
        val syncedLatch = java.util.concurrent.CountDownLatch(1)
        val saveListener: (local.example.raavu.engine.SyncStatus) -> Unit = { st ->
            if (st.hasRing && !st.isSyncing && st.hasData) {
                syncedLatch.countDown()
            }
        }
        RaavuSyncHost.addListener(saveListener)
        try {
            RaavuSyncHost.chooseRing(requireNotNull(worksId), confirmed = true)
            assertTrue("Pretend ring first sync timed out", syncedLatch.await(15, java.util.concurrent.TimeUnit.SECONDS))
        } finally {
            RaavuSyncHost.removeListener(saveListener)
        }
        markSetupCompleteAndFeaturesSeen(context)

        val syncStateFile = File(context.filesDir, "raavu-sync-state.json")
        val settingsFile = File(context.filesDir, "raavu-settings.json")
        assertTrue(syncStateFile.isFile)
        assertEquals(450, JSONObject(syncStateFile.readText()).getInt("wakeMinute"))

        ActivityScenario.launch(MainActivity::class.java).use {
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Part A: Fail sync-state copy write on wake-up edit, leave the bar OPEN (no Dismiss!),
            // unblock raavu-sync-state.json, and sync -> bar must clear on its own!
            assertTrue(syncStateFile.delete())
            assertTrue(syncStateFile.mkdir())
            composeRule.onNodeWithTag("setting_wake_time").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("option_540").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("option_540").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("will try again at the next sync.", substring = true).assertIsDisplayed()
            assertEquals(540, JSONObject(settingsFile.readText()).getInt("wakeMinute"))

            // Leave banner open, return to Ring, unblock sync state, and sync.
            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("btn_sync").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("settings_save_error_banner").assertIsDisplayed()
            assertTrue(syncStateFile.delete())
            val revBeforeA = RaavuSyncHost.latestStatus?.revision ?: -1L
            composeRule.onNodeWithTag("btn_sync").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && st.revision > revBeforeA && !st.isSyncing && syncStateFile.isFile
            }
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("settings_save_error_banner").fetchSemanticsNodes().isEmpty()
            }
            assertEquals(540, JSONObject(syncStateFile.readText()).getInt("wakeMinute"))

            // Part B: Same with a second, unrelated open failure -> repair sync clears ONLY the
            // wake-up failure and keeps the unrelated failure visible!
            composeRule.onNodeWithTag("ring_settings_button").performScrollTo().performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }
            assertTrue(syncStateFile.delete())
            assertTrue(syncStateFile.mkdir())
            composeRule.onNodeWithTag("setting_wake_time").performScrollTo().performClick()
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithTag("option_390").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("option_390").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithText("will try again at the next sync.", substring = true)
                    .fetchSemanticsNodes().isNotEmpty()
            }
            val saved390Bytes = settingsFile.readText()
            assertEquals(390, JSONObject(saved390Bytes).getInt("wakeMinute"))

            // Add an unrelated open failure (Hide stress edit fails against a schema-99 file), then
            // restore the valid wake=390 settings file and unblock sync state.
            settingsFile.writeText("""{"kind":"raavu-android-settings","schema":99,"privacyMode":false}""")
            composeRule.onNodeWithTag("setting_hide_stress").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithText("newer version", substring = true)
                    .fetchSemanticsNodes().isNotEmpty()
            }
            settingsFile.writeText(saved390Bytes)
            assertTrue(syncStateFile.delete())

            composeRule.onNodeWithTag("settings_back_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("btn_sync").fetchSemanticsNodes().isNotEmpty()
            }
            val revBeforeB = RaavuSyncHost.latestStatus?.revision ?: -1L
            composeRule.onNodeWithTag("btn_sync").performScrollTo().performClick()
            composeRule.waitUntil(15_000L) {
                val st = RaavuSyncHost.latestStatus
                st != null && st.revision > revBeforeB && !st.isSyncing && syncStateFile.isFile
            }
            composeRule.waitUntil(5_000L) {
                composeRule.onAllNodesWithText("will try again at the next sync.", substring = true)
                    .fetchSemanticsNodes().isEmpty()
            }
            composeRule.onNodeWithTag("settings_save_error_banner").assertIsDisplayed()
            composeRule.onNodeWithText("newer version", substring = true).assertIsDisplayed()
            assertEquals(390, JSONObject(syncStateFile.readText()).getInt("wakeMinute"))
        }
    }

    @Test
    fun turningPrivacyOffShowsLoadingThenReadErrorOnBothTodayAndTrends() {
        // Round 5 Point 2 (Codex 2): With covered Today and Trends pages cached, turning Privacy
        // mode OFF must NEVER keep showing "Privacy mode is on": while the refresh is slow both
        // pages show loading with readings hidden, and if the refresh fails both show the usual
        // read error with pull-to-refresh to retry.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        assertTrue(
            RaavuSyncHost.engineClient.updateSettings(
                context.filesDir.absolutePath,
                """{"privacyMode":true,"appVersion":"0.7.5","buildNumber":"1","use24HourClock":false,"phoneUseImperial":false,"localeId":"en-US"}"""
            ) is EngineResult.Success
        )

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            // Cache BOTH covered Today and covered Trends pages.
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty() &&
                    scenario.let { s ->
                        var cached = false
                        s.onActivity { act -> cached = act.lastTrendsSnapshot?.emptyState == "privacy_mode" }
                        cached
                    }
            }
            composeRule.onNodeWithTag("tab_ring").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("ring_settings_button").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("ring_settings_button").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
            }

            // Hold Today and Trends reloads behind SleepTimesPersistence.awaitPending(), and make
            // the subsequent reads fail cleanly via invalid timezone (real EngineResult.Failure).
            val gateStarted = java.util.concurrent.CountDownLatch(1)
            val releaseGate = java.util.concurrent.CountDownLatch(1)
            SleepTimesPersistence.submitCorrection(dayIso = "1999-01-01", resetToRing = false) {
                gateStarted.countDown()
                releaseGate.await(15, java.util.concurrent.TimeUnit.SECONDS)
                EngineResult.Success(
                    local.example.raavu.engine.SleepTimeCorrectionResult(
                        saved = false,
                        errorMessage = null,
                        refreshedChoices = null
                    )
                )
            }
            assertTrue(gateStarted.await(5, java.util.concurrent.TimeUnit.SECONDS))
            TodayTestOverrides.timeZoneIdOverride = "Not/A_Real_Zone"
            try {
                composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().performClick()
                composeRule.waitUntil(15_000L) {
                    var off = false
                    scenario.onActivity { act -> off = act.lastSettingsSnapshot?.privacyMode == false }
                    off
                }
                composeRule.onNodeWithTag("settings_back_button").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("tab_today").fetchSemanticsNodes().isNotEmpty()
                }

                // 1. Slow read on Today: loading state shown, NO Privacy cover, NO readings!
                composeRule.onNodeWithTag("tab_today").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("today_loading_skeleton").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("today_loading_skeleton").assertIsDisplayed()
                assertTrue(composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isEmpty())
                assertTrue(composeRule.onAllNodesWithText("Privacy mode is on", substring = true).fetchSemanticsNodes().isEmpty())
                assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())

                // 2. Slow read on Trends: loading state shown, NO Privacy cover, NO readings!
                composeRule.onNodeWithTag("tab_trends").performClick()
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("today_loading_skeleton").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("today_loading_skeleton").assertIsDisplayed()
                assertTrue(composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isEmpty())
                assertTrue(composeRule.onAllNodesWithText("Privacy mode is on", substring = true).fetchSemanticsNodes().isEmpty())
                assertTrue(composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isEmpty())
            } finally {
                releaseGate.countDown()
            }

            // 3. Failed read on Trends: usual read error shown, NO Privacy cover, NO readings!
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_load_error").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Pull down to try again", substring = true).assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithText("Privacy mode is on", substring = true).fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isEmpty())

            // 4. Failed read on Today: usual read error shown, NO Privacy cover, NO readings!
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_load_error").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithText("Pull down to try again", substring = true).assertIsDisplayed()
            assertTrue(composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithText("Privacy mode is on", substring = true).fetchSemanticsNodes().isEmpty())
            assertTrue(composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isEmpty())

            // 5. Pull-to-refresh recovers both pages once reads succeed again.
            TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
            composeRule.onNodeWithTag("today_list").performTouchInput { swipeDown() }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isNotEmpty()
            }
        }
    }

    @Test
    fun newerVersionFileWithPrivacyOnNeverPointsToDisabledSwitchColdStartAndLoaded() {
        // Round 5 Point 3 (Codex 3): An intact newer-version settings file with privacyMode: true
        // must say only "Privacy mode is on, so your readings are hidden." at cold start before
        // settings load, and after loading must show Swift's newer-version guidance (Update Raavu /
        // start with fresh settings) — NEVER pointing to the disabled Privacy switch.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        File(context.filesDir, "raavu-settings.json").writeText(
            """{"kind":"raavu-android-settings","schema":2,"privacyMode":true,"setupStep":"done"}"""
        )

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        val startupReached = java.util.concurrent.CountDownLatch(1)
        val allowFinishStartup = java.util.concurrent.CountDownLatch(1)
        TodayTestOverrides.onStartupBeforeUiCallback = {
            startupReached.countDown()
            allowFinishStartup.await(15, java.util.concurrent.TimeUnit.SECONDS)
        }
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                assertTrue("Startup worker should reach callback", startupReached.await(10, java.util.concurrent.TimeUnit.SECONDS))
                composeRule.waitUntil(5_000L) {
                    composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
                }
                scenario.onActivity { act ->
                    assertNull("Expected settingsSnapshot to still be null before first load finishes", act.lastSettingsSnapshot)
                    val hasSecure = (act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
                    assertTrue("FLAG_SECURE must be armed from Frame 1", hasSecure)
                }
                // Before settings load: neutral cover without mentioning turning the switch off.
                composeRule.onNodeWithText("Privacy mode is on, so your readings are hidden.", substring = false)
                    .assertIsDisplayed()
                assertTrue(
                    "Cold start before settings load must NOT point to the Privacy switch",
                    composeRule.onAllNodesWithText("Turn it off", substring = true).fetchSemanticsNodes().isEmpty()
                )
                assertTrue(
                    composeRule.onAllNodesWithTag("privacy_cover_open_settings_button").fetchSemanticsNodes().isEmpty()
                )

                // After settings load: show newer-version guidance and "Open Settings", still never "Turn it off"!
                allowFinishStartup.countDown()
                composeRule.waitUntil(15_000L) {
                    var loaded = false
                    scenario.onActivity { act ->
                        loaded = act.lastSettingsSnapshot?.settingsProblemCode == "newer_version"
                    }
                    loaded && composeRule.onAllNodesWithText("Update Raavu", substring = true)
                        .fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithText("Update Raavu", substring = true).assertIsDisplayed()
                composeRule.onNodeWithTag("privacy_cover_open_settings_button").assertIsDisplayed()
                assertTrue(
                    "Loaded newer-version cover must NEVER direct user to the disabled switch",
                    composeRule.onAllNodesWithText("Turn it off", substring = true).fetchSemanticsNodes().isEmpty()
                )

                // Trends must show the same newer-version guidance.
                composeRule.onNodeWithTag("tab_trends").performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithText("Update Raavu", substring = true).fetchSemanticsNodes().isNotEmpty()
                }
                assertTrue(
                    composeRule.onAllNodesWithText("Turn it off", substring = true).fetchSemanticsNodes().isEmpty()
                )
                // Tapping Open Settings confirms the Privacy switch really is disabled and Reset is offered.
                composeRule.onNodeWithTag("privacy_cover_open_settings_button").performClick()
                composeRule.waitUntil(10_000L) {
                    composeRule.onAllNodesWithTag("settings_screen").fetchSemanticsNodes().isNotEmpty()
                }
                composeRule.onNodeWithTag("reset_settings_button").assertIsDisplayed()
                composeRule.onNodeWithTag("setting_privacy_mode").performScrollTo().assertIsNotEnabled()
            }
        } finally {
            allowFinishStartup.countDown()
            TodayTestOverrides.onStartupBeforeUiCallback = null
        }
    }

    @Test
    fun settingsReloadAfterFailedPrivacyOffPageReadsKeepsReadErrorsOnTodayAndTrends() {
        // Codex comment 8192414414: With Privacy off on disk and old covered pages still cached,
        // returning from the background queues Today & Trends reloads before the settings reload.
        // When both page reads fail and the settings reload then succeeds, applySettingsResult must
        // NOT clear todayLoadErrorState / trendsLoadErrorState and send either tab back to loading.
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dbFile = seedTempSampleDb(context, SAMPLE_DAY)
        val morningUnix = unixSeconds(2026, 11, 16, 8, 30, TIME_ZONE_CHICAGO)
        writeSyncedStateFile(context, syncUnix = morningUnix - 300L, stepsReadUnix = morningUnix - 300L)
        markSetupCompleteAndFeaturesSeen(context)
        assertTrue(
            RaavuSyncHost.engineClient.updateSettings(
                context.filesDir.absolutePath,
                """{"privacyMode":true,"appVersion":"0.7.5","buildNumber":"1","use24HourClock":false,"phoneUseImperial":false,"localeId":"en-US"}"""
            ) is EngineResult.Success
        )

        TodayTestOverrides.dbPathOverride = dbFile.absolutePath
        TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
        TodayTestOverrides.clockUnixSecondsProvider = { morningUnix }

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            // 1. Cache covered Today and covered Trends pages while Privacy is ON.
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                var cached = false
                scenario.onActivity { act ->
                    cached = act.lastTodaySnapshot?.emptyState == "privacy_mode" &&
                        act.lastTrendsSnapshot?.emptyState == "privacy_mode" &&
                        act.lastSettingsSnapshot?.privacyMode == true
                }
                cached
            }
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isNotEmpty()
            }

            // 2. Background the Activity, turn Privacy OFF on disk, and force page reads to fail
            //    with an invalid timezone while settings reload still succeeds.
            scenario.moveToState(androidx.lifecycle.Lifecycle.State.CREATED)
            File(context.filesDir, "raavu-settings.json").writeText(
                """{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"setupStep":"done"}"""
            )
            File(context.filesDir, "raavu-privacy-on").delete()
            TodayTestOverrides.timeZoneIdOverride = "Not/A_Real_Zone"

            // 3. Return from background: onStart() enqueues Today + Trends reads BEFORE
            //    enqueueSettingsReload() on the serial worker, so settings reload finishes AFTER
            //    both page reads fail.
            scenario.moveToState(androidx.lifecycle.Lifecycle.State.RESUMED)
            composeRule.waitUntil(15_000L) {
                var settingsLoaded = false
                scenario.onActivity { act ->
                    settingsLoaded = act.lastSettingsSnapshot?.privacyMode == false
                }
                settingsLoaded
            }
            composeRule.waitForIdle()

            // Today MUST still show the read error (never cleared back to loading skeleton!).
            composeRule.onNodeWithTag("today_load_error").assertIsDisplayed()
            assertTrue(
                "Settings reload after failed Today read must not revert Today to loading",
                composeRule.onAllNodesWithTag("today_loading_skeleton").fetchSemanticsNodes().isEmpty()
            )
            assertTrue(composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isEmpty())

            // Repeat background-return while ALREADY on Trends (flipping hideStress in the file so
            // we can prove the second settings reload finished AFTER the failed Trends read!).
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("trends_load_error").fetchSemanticsNodes().isNotEmpty()
            }
            scenario.moveToState(androidx.lifecycle.Lifecycle.State.CREATED)
            File(context.filesDir, "raavu-settings.json").writeText(
                """{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"hideStress":true,"setupStep":"done"}"""
            )
            scenario.moveToState(androidx.lifecycle.Lifecycle.State.RESUMED)
            composeRule.waitUntil(15_000L) {
                var secondSettingsLoaded = false
                scenario.onActivity { act ->
                    secondSettingsLoaded = act.lastSettingsSnapshot?.hideStress == true &&
                        act.lastSettingsSnapshot?.privacyMode == false
                }
                secondSettingsLoaded
            }
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("trends_load_error").assertIsDisplayed()
            assertTrue(
                "Settings reload after failed Trends read must not revert Trends to loading",
                composeRule.onAllNodesWithTag("today_loading_skeleton").fetchSemanticsNodes().isEmpty()
            )
            assertTrue(composeRule.onAllNodesWithTag("privacy_cover_card").fetchSemanticsNodes().isEmpty())

            // 4. Return to Today (still invalid tz -> still shows read error), then restore valid
            //    timezone and pull-to-refresh -> both tabs recover cleanly.
            composeRule.onNodeWithTag("tab_today").performClick()
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithTag("today_load_error").fetchSemanticsNodes().isNotEmpty()
            }
            TodayTestOverrides.timeZoneIdOverride = TIME_ZONE_CHICAGO
            composeRule.onNodeWithTag("today_list").performTouchInput { swipeDown() }
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("today_hero_card").fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("tab_trends").performClick()
            composeRule.waitUntil(15_000L) {
                composeRule.onAllNodesWithTag("trends_scores_card").fetchSemanticsNodes().isNotEmpty()
            }
        }
    }
}
