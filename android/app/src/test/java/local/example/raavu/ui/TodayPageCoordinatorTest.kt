package local.example.raavu.ui

import local.example.raavu.engine.TodayPageSnapshot
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TodayPageCoordinatorTest {
    private fun stubSnapshot(generation: Long): TodayPageSnapshot = TodayPageSnapshot(
        snapshotGeneration = generation,
        emptyState = null,
        emptyTitle = null,
        emptyMessage = null,
        emptyDetail = null,
        emptySpinning = false,
        emptyActionLabel = null,
        sqliteVersion = "3.55.0",
        calibrating = false,
        use24HourClock = true,
        momentSleepNeedMinutes = 480,
        todayIso = "2026-11-16",
        selectedIso = "2026-11-16",
        selectedLongDay = "Mon, Nov 16",
        isToday = true,
        hasData = true,
        availableDays = emptyList(),
        headerTitle = "Good morning",
        barTitle = "Today",
        headerSubtitle = null,
        canJumpToToday = false,
        moment = "morning",
        nightPageDefault = false,
        momentSymbol = "sunrise",
        momentGlow = "morning",
        showUpdating = false,
        syncProblemText = null,
        heroFolds = false,
        morningFoldTitle = "This morning",
        morningFoldLine = null,
        backToNightLabel = "Back to Good night",
        slots = emptyList(),
        hero = null,
        stepsNow = null,
        yourDay = null,
        tonight = null,
        tonightBattery = null,
        nightPage = null,
        nudges = emptyList(),
        drift = null,
        scoreCards = emptyMap(),
        lastNight = null,
        vitals = null,
        activity = null,
        throughTheDay = null,
        explainers = emptyMap(),
        footerLines = emptyList()
    )

    @Test
    fun dropsOlderResultImmediatelyWhileNewerRequestIsStillPending() {
        // Point 2 (C4): req1 starts, req2 starts before req1 finishes. When req1 completes while
        // req2 is still in flight, req1 MUST be dropped immediately (never applied!).
        val coord = TodayPageCoordinator()
        val req1 = coord.beginRequest()
        val req2 = coord.beginRequest()

        assertFalse("Superseded req1 must be rejected even before req2 completes", coord.shouldApply(req1, stubSnapshot(10L)))
        assertFalse("Superseded req1 error must also be rejected while req2 is pending", coord.shouldApplyError(req1))
        assertTrue("Active latest req2 must be accepted", coord.shouldApply(req2, stubSnapshot(11L)))
    }

    @Test
    fun rejectsOutOfOrderRequestsAndStaleSnapshotGenerations() {
        val coord = TodayPageCoordinator()
        val req1 = coord.beginRequest()
        val req2 = coord.beginRequest()

        // Request 2 completes first with generation 10 -> accepted.
        assertTrue(coord.shouldApply(req2, stubSnapshot(10L)))
        // Request 1 completes later (even with a higher generation!) -> rejected because requestId < latestRequestId.
        assertFalse(coord.shouldApply(req1, stubSnapshot(11L)))

        // Request 3 completes with stale/duplicate generation 10 -> rejected.
        val req3 = coord.beginRequest()
        assertFalse(coord.shouldApply(req3, stubSnapshot(10L)))
        assertFalse(coord.shouldApply(req3, stubSnapshot(9L)))
        // Request 3 with newer generation 12 -> accepted.
        assertTrue(coord.shouldApply(req3, stubSnapshot(12L)))

        // Stale error from request 1 is also rejected.
        assertFalse(coord.shouldApplyError(req1))
        val req4 = coord.beginRequest()
        assertTrue(coord.shouldApplyError(req4))
    }
}
