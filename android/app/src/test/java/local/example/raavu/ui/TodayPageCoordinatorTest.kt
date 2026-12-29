package local.example.raavu.ui

import local.example.raavu.MainActivity
import local.example.raavu.engine.EnglishRegionLocale
import local.example.raavu.engine.LoggingPrefsInfo
import local.example.raavu.engine.RingBatteryInfo
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayPageSnapshot
import local.example.raavu.engine.TodaySlot
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.engine.TrendsPageSnapshot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

class TodayPageCoordinatorTest {
    private fun stubSnapshot(
        generation: Long,
        todayIso: String = "2026-11-16",
        selectedIso: String = "2026-11-16",
        barTitle: String = "Today",
        selectedLongDay: String = "Mon, Nov 16",
        headerSubtitle: String? = "Mon, Nov 16 · Last synced 07:42",
        showUpdating: Boolean = false,
        slots: List<TodaySlot> = emptyList()
    ): TodayPageSnapshot = TodayPageSnapshot(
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
        todayIso = todayIso,
        selectedIso = selectedIso,
        selectedLongDay = selectedLongDay,
        isToday = selectedIso == todayIso,
        hasData = true,
        availableDays = emptyList(),
        headerTitle = "Good morning",
        barTitle = barTitle,
        headerSubtitle = headerSubtitle,
        canJumpToToday = selectedIso != todayIso,
        moment = if (selectedIso == todayIso) "morning" else null,
        nightPageDefault = false,
        momentSymbol = "sunrise",
        momentGlow = "morning",
        showUpdating = showUpdating,
        syncProblemText = null,
        heroFolds = false,
        morningFoldTitle = "This morning",
        morningFoldLine = null,
        backToNightLabel = "Back to Good night",
        slots = slots,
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

    private fun stubSyncStatus(
        isSyncing: Boolean = false,
        syncStageLabel: String? = null,
        syncProblemCode: String? = null,
        syncProblemText: String? = null,
        hasData: Boolean = true
    ): SyncStatus = SyncStatus(
        revision = 1L,
        hasRing = true,
        ringName = "R09 pretend (works)",
        pairedToThisPhone = false,
        isFinding = false,
        connectingToName = null,
        connectingMessage = null,
        isSyncing = isSyncing,
        syncFraction = if (isSyncing) 0.5 else null,
        syncStageLabel = syncStageLabel,
        syncProblemCode = syncProblemCode,
        syncProblemText = syncProblemText,
        searched = false,
        nothingFoundText = null,
        tapYourRingText = "",
        candidates = emptyList(),
        confirmingPeripheralId = null,
        confirmTitle = null,
        confirmMessage = null,
        confirmActionLabel = null,
        choiceMessage = null,
        message = null,
        lastSync = null,
        loggingSummary = null,
        loggingIsOn = true,
        loggingPrefs = LoggingPrefsInfo(30, true, true),
        hasData = hasData,
        dataGeneration = 1,
        pretendRingEnabled = true
    )

    private fun slot(key: String, foldable: Boolean, isOpen: Boolean): TodaySlot = TodaySlot(
        key = key,
        title = key,
        foldable = foldable,
        isOpen = isOpen,
        foldedSummary = null,
        foldedSpoken = null,
        showLessLabel = "Show less",
        openHint = "Tap to show"
    )

    @Test
    fun dropsOlderResultImmediatelyWhileNewerRequestIsStillPending() {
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

        assertTrue(coord.shouldApply(req2, stubSnapshot(10L)))
        assertFalse(coord.shouldApply(req1, stubSnapshot(11L)))

        val req3 = coord.beginRequest()
        assertFalse(coord.shouldApply(req3, stubSnapshot(10L)))
        assertFalse(coord.shouldApply(req3, stubSnapshot(9L)))
        assertTrue(coord.shouldApply(req3, stubSnapshot(12L)))

        assertFalse(coord.shouldApplyError(req1))
        val req4 = coord.beginRequest()
        assertTrue(coord.shouldApplyError(req4))
    }

    @Test
    fun reverseSwipeThroughPendingTodayCountsFromTodayNotStaleEarlierDay() {
        // Point 1: Oct 31 is displayed on screen (`selectedIso = "2026-10-31"`), user asked for
        // Nov 1 Today (`requestedDayIso = null`), then swipes back BEFORE Nov 1 arrives.
        // Anchor MUST resolve to "2026-11-01" so delta=-1 lands on "2026-10-31", NOT "2026-10-30"!
        val days = listOf("2026-10-30", "2026-10-31", "2026-11-01")
        val anchor = TodayStateLogic.resolveSwipeAnchorIso(
            requestedDayIso = null,
            todayIso = "2026-11-01",
            selectedIso = "2026-10-31",
            availableDayIsos = days
        )
        assertEquals("2026-11-01", anchor)
        assertEquals("2026-10-31", days[days.indexOf(anchor) - 1])

        // When an explicit earlier day is requested, anchor uses requestedDayIso directly.
        assertEquals(
            "2026-10-31",
            TodayStateLogic.resolveSwipeAnchorIso("2026-10-31", "2026-11-01", "2026-11-01", days)
        )

        // When todayIso is absent from availableDayIsos (empty today fallback), fall back to selectedIso.
        assertEquals(
            "2026-10-31",
            TodayStateLogic.resolveSwipeAnchorIso(null, "2026-11-02", "2026-10-31", listOf("2026-10-30", "2026-10-31"))
        )
    }

    @Test
    fun pendingFoldOverlayPreservesTapAcrossWaitingReadAndQueuedCallbackAndRespectsForcedOpenCards() {
        // Point 2: A read started BEFORE a tap (waiting read) AND a callback already queued when the
        // tap occurs must NEVER undo the fold, while keeping the rest of the new snapshot intact and
        // never folding a forced-open card (`foldable == false`).
        val overlay = PendingFoldOverlay()

        // 1. Read R1 starts before any tap (readStartFoldSeq = 0).
        val r1Seq = overlay.captureReadFoldSeq()
        // User taps Sleep open while R1 is still waiting/running.
        val t1 = overlay.recordToggle("Sleep", desiredOpen = true)
        // R1 lands with updated headerSubtitle ("Fresh sync") and old fold state (Sleep=false, night forced open).
        val r1Snap = stubSnapshot(
            generation = 2L,
            headerSubtitle = "Fresh sync",
            slots = listOf(
                slot("night", foldable = false, isOpen = true),
                slot("Sleep", foldable = true, isOpen = false)
            )
        )
        val merged1 = overlay.applyToSnapshot(r1Snap, r1Seq)
        assertEquals("Fresh sync", merged1.headerSubtitle)
        assertTrue("Pending Sleep open must be overlaid onto waiting read R1", merged1.slots.first { it.key == "Sleep" }.isOpen)

        // 2. Callback already queued on main thread (captured seq 0 before toggle finished persisting at seq 1):
        // Even AFTER t1 finishes persisting on disk, a stale callback with readStartFoldSeq = 0 STILL keeps Sleep open!
        overlay.markPersisted("Sleep", t1)
        val mergedQueued = overlay.applyToSnapshot(r1Snap.copy(snapshotGeneration = 3L), readStartFoldSeq = r1Seq)
        assertTrue("Queued callback started before toggle persisted must keep Sleep open", mergedQueued.slots.first { it.key == "Sleep" }.isOpen)

        // 3. A newer read R2 started AFTER t1 persisted sees disk truth and clears the pending entry cleanly.
        val r2Seq = overlay.captureReadFoldSeq()
        val r2Snap = stubSnapshot(
            generation = 4L,
            slots = listOf(
                slot("night", foldable = false, isOpen = true),
                slot("Sleep", foldable = true, isOpen = true)
            )
        )
        val merged2 = overlay.applyToSnapshot(r2Snap, r2Seq)
        assertTrue(merged2.slots.first { it.key == "Sleep" }.isOpen)

        // 4. Forced-open card (Morning's Last night, foldable == false) is NEVER folded closed by an overlay!
        val tNight = overlay.recordToggle("night", desiredOpen = false)
        val morningSnap = stubSnapshot(
            generation = 5L,
            slots = listOf(slot("night", foldable = false, isOpen = true))
        )
        val mergedMorning = overlay.applyToSnapshot(morningSnap, readStartFoldSeq = 0L)
        assertTrue("Forced-open card (foldable=false) must stay open", mergedMorning.slots.first { it.key == "night" }.isOpen)

        // 5. Failed toggle clears the pending entry so reload restores disk truth.
        overlay.markFailed("night", tNight)
        val afternoonSnap = stubSnapshot(
            generation = 6L,
            slots = listOf(slot("night", foldable = true, isOpen = true))
        )
        assertTrue(overlay.applyToSnapshot(afternoonSnap, readStartFoldSeq = 0L).slots.first { it.key == "night" }.isOpen)
    }

    @Test
    fun liveHeaderTracksSyncStagesWithoutBumpingDbFingerprintWhileProblemTextChangesDoBumpFingerprint() {
        // Point 3 & Addition C:
        val todaySnap = stubSnapshot(
            generation = 1L,
            todayIso = "2026-11-16",
            selectedIso = "2026-11-16",
            barTitle = "Today",
            selectedLongDay = "Mon, Nov 16",
            headerSubtitle = "Mon, Nov 16 · Connecting…",
            showUpdating = true
        )
        val stage1 = stubSyncStatus(isSyncing = true, syncStageLabel = "Checking ring settings… 14 of 43", hasData = true)
        val stage2 = stubSyncStatus(isSyncing = true, syncStageLabel = "Reading HRV… 35 of 43", hasData = true)

        // Live header immediately advances from live SyncStatus without needing a new DB snapshot!
        val h1 = TodayStateLogic.resolveLiveHeaderStatus(todaySnap, stage1)
        val h2 = TodayStateLogic.resolveLiveHeaderStatus(todaySnap, stage2)
        assertTrue(h1.showUpdating)
        assertEquals("Mon, Nov 16 · Checking ring settings… 14 of 43", h1.subtitle)
        assertEquals("Mon, Nov 16 · Reading HRV… 35 of 43", h2.subtitle)

        // Fingerprint stays IDENTICAL across stage ticks when hasData == true (zero extra DB reads!).
        assertEquals(MainActivity.syncUiFingerprint(stage1), MainActivity.syncUiFingerprint(stage2))

        // Earlier day header stays untouched during sync.
        val pastSnap = stubSnapshot(
            generation = 2L,
            todayIso = "2026-11-16",
            selectedIso = "2026-11-15",
            barTitle = "Yesterday",
            selectedLongDay = "Sun, Nov 15",
            headerSubtitle = "Sun, Nov 15",
            showUpdating = false
        )
        val pastHeader = TodayStateLogic.resolveLiveHeaderStatus(pastSnap, stage2)
        assertFalse(pastHeader.showUpdating)
        assertEquals("Sun, Nov 15", pastHeader.subtitle)

        // Addition C: Changed syncProblemText with the SAME syncProblemCode MUST change fingerprint!
        val probA = stubSyncStatus(syncProblemCode = "interrupted", syncProblemText = "Message A")
        val probB = stubSyncStatus(syncProblemCode = "interrupted", syncProblemText = "Message B")
        assertNotEquals(
            "Changed problem text with same problem code must trigger Today banner update",
            MainActivity.syncUiFingerprint(probA),
            MainActivity.syncUiFingerprint(probB)
        )
    }

    @Test
    fun heldSleepNeedPreservesNoneOnSameDayAndResetsOnNewDay() {
        // Point 4: Hold "none" (null) when heldNeedDayIso matches currentTodayIso.
        val unheld = TodayStateLogic.resolveHeldNeed(null, null, "2026-11-16")
        assertNull(unheld.minutes)
        assertFalse(unheld.holdEmptyNeed)

        val heldNone = TodayStateLogic.resolveHeldNeed("2026-11-16", null, "2026-11-16")
        assertNull(heldNone.minutes)
        assertTrue("Held null sleep need on same day must set holdEmptyNeed=true", heldNone.holdEmptyNeed)

        val heldValue = TodayStateLogic.resolveHeldNeed("2026-11-16", 430, "2026-11-16")
        assertEquals(430, heldValue.minutes)
        assertFalse(heldValue.holdEmptyNeed)

        val nextDay = TodayStateLogic.resolveHeldNeed("2026-11-16", null, "2026-11-17")
        assertNull(nextDay.minutes)
        assertFalse("New calendar day must release prior day's held need", nextDay.holdEmptyNeed)
    }

    @Test
    fun newCalendarDayResetsSelectionAndTodayIsAlwaysNormalizedToNull() {
        // Point 9 & Addition F (including Honolulu sequence):
        assertFalse(TodayStateLogic.shouldResetSelectionForNewDay("2026-11-16", "2026-11-16"))
        assertTrue(TodayStateLogic.shouldResetSelectionForNewDay("2026-11-16", "2026-11-17"))
        assertTrue(TodayStateLogic.shouldResetSelectionForNewDay("2026-11-17", "2026-11-16"))

        // If user had "2026-11-16" explicitly open in Chicago on Nov 17, then moved to Honolulu where
        // "2026-11-16" IS Today, normalizeRequestedDayAfterLoad normalizes it to null so the next
        // midnight in Honolulu moves to Nov 17 cleanly!
        assertNull(TodayStateLogic.normalizeRequestedDayAfterLoad("2026-11-16", "2026-11-16", "2026-11-16"))
        assertEquals("2026-11-15", TodayStateLogic.normalizeRequestedDayAfterLoad("2026-11-15", "2026-11-16", "2026-11-15"))
    }

    @Test
    fun pullToRefreshRetriesStartupWhenSyncInitFailedEvenIfPageReadSucceeded() {
        // Round 3 Point 1: Keep sync initialization separate from page readability!
        val bothFailed = TodayStateLogic.planPullToRefresh(syncInitialized = false, initialPageLoaded = false)
        assertTrue(bothFailed.retryStartup)
        assertFalse(bothFailed.preserveHeldMoment)

        val syncFailedPageReadable = TodayStateLogic.planPullToRefresh(syncInitialized = false, initialPageLoaded = true)
        assertTrue("Pull must retry startup when sync init failed even though Today page loaded", syncFailedPageReadable.retryStartup)
        assertTrue("Pull must preserve held moment when Today page is already shown", syncFailedPageReadable.preserveHeldMoment)

        val pageFailedSyncOk = TodayStateLogic.planPullToRefresh(syncInitialized = true, initialPageLoaded = false)
        assertTrue("Pull must retry startup when initial page load failed", pageFailedSyncOk.retryStartup)
        assertFalse(pageFailedSyncOk.preserveHeldMoment)

        val bothReady = TodayStateLogic.planPullToRefresh(syncInitialized = true, initialPageLoaded = true)
        assertFalse("Normal pull when both parts succeeded does not re-run startup", bothReady.retryStartup)
        assertTrue(bothReady.preserveHeldMoment)
    }

    @Test
    fun clockOrZoneChangePlanGuardsStartupInFlightAndFailedStart() {
        // Order 1: Ordinary tick during startup is ignored so startup is never superseded.
        assertEquals(
            TodayStateLogic.ClockChangeAction.IGNORE,
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = true,
                initialPageLoaded = false,
                forceRefreshMoment = false,
                tzChanged = false,
                dayChanged = false
            )
        )
        // Order 1 (retry while loaded): Ordinary tick while retry startup is in flight is still ignored.
        assertEquals(
            TodayStateLogic.ClockChangeAction.IGNORE,
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = true,
                initialPageLoaded = true,
                forceRefreshMoment = false,
                tzChanged = false,
                dayChanged = false
            )
        )
        // Order 1b: Midnight / date / timezone / forced refresh during startup defers reload until startup settles.
        assertEquals(
            TodayStateLogic.ClockChangeAction.DEFER_UNTIL_STARTUP_COMPLETES,
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = true,
                initialPageLoaded = false,
                forceRefreshMoment = false,
                tzChanged = false,
                dayChanged = true
            )
        )
        assertEquals(
            TodayStateLogic.ClockChangeAction.DEFER_UNTIL_STARTUP_COMPLETES,
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = true,
                initialPageLoaded = false,
                forceRefreshMoment = true,
                tzChanged = false,
                dayChanged = false
            )
        )
        // Order 2: Ordinary tick after a failed start is ignored (never bypasses startup).
        assertEquals(
            TodayStateLogic.ClockChangeAction.IGNORE,
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = false,
                initialPageLoaded = false,
                forceRefreshMoment = false,
                tzChanged = false,
                dayChanged = false
            )
        )
        // Order 2b: Significant clock/date change after a failed start updates clock state without direct reload.
        assertEquals(
            TodayStateLogic.ClockChangeAction.UPDATE_CLOCK_STATE_ONLY,
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = false,
                initialPageLoaded = false,
                forceRefreshMoment = false,
                tzChanged = true,
                dayChanged = false
            )
        )
        // Loaded normal state: ordinary tick reloads keeping moment; significant change holds new moment and reloads.
        assertEquals(
            TodayStateLogic.ClockChangeAction.RELOAD_KEEPING_MOMENT,
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = false,
                initialPageLoaded = true,
                forceRefreshMoment = false,
                tzChanged = false,
                dayChanged = false
            )
        )
        assertEquals(
            TodayStateLogic.ClockChangeAction.HOLD_MOMENT_AND_RELOAD,
            TodayStateLogic.planClockOrZoneChange(
                startupInFlight = false,
                initialPageLoaded = true,
                forceRefreshMoment = false,
                tzChanged = false,
                dayChanged = true
            )
        )
    }

    @Test
    fun syncEndingIdleStatusClearsStaleConnectingSubtitleWithoutSpinner() {
        // Round 3 follow-up: When live status turns idle before the post-sync read lands, do not
        // display the old snapshot's "Connecting…" subtitle without a spinner.
        val inSyncSnap = stubSnapshot(
            generation = 5L,
            todayIso = "2026-11-16",
            selectedIso = "2026-11-16",
            barTitle = "Today",
            selectedLongDay = "Mon, Nov 16",
            headerSubtitle = "Mon, Nov 16 · Connecting…",
            showUpdating = true
        )
        val idleStatus = stubSyncStatus(isSyncing = false, syncStageLabel = null, hasData = true)
        val resolved = TodayStateLogic.resolveLiveHeaderStatus(inSyncSnap, idleStatus)
        assertFalse(resolved.showUpdating)
        assertEquals("Mon, Nov 16", resolved.subtitle)
        assertFalse(resolved.subtitle?.contains("Connecting") == true)
    }

    @Test
    fun foldReconciliationDetectsOppositeDiskStateAfterEarlierFailedWrite() {
        // Round 3 follow-up: Tap 1 (open) failed on disk, Tap 2 (close) flipped disk to open ->
        // reconciliation detects diskOpen (true) != desiredOpen (false)!
        val overlay = PendingFoldOverlay()
        overlay.recordToggle("Sleep", desiredOpen = true)
        overlay.recordToggle("Sleep", desiredOpen = false)
        assertEquals(false, overlay.latestDesiredOpen("Sleep"))
        assertTrue(TodayStateLogic.needsFoldReconciliation(diskOpen = true, desiredOpen = false))
        assertFalse(TodayStateLogic.needsFoldReconciliation(diskOpen = false, desiredOpen = false))
    }

    @Test
    fun cannotOpenDataRetainsExistingReadablePageWithWarning() {
        // Round 4 follow-up: A subsequent cannot_open_data snapshot retains a readable page.
        val readable = stubSnapshot(generation = 10L)
        val cannotOpen = stubSnapshot(generation = 11L).copy(emptyState = "cannot_open_data")
        val newerVersion = stubSnapshot(generation = 12L).copy(emptyState = "newer_version")

        assertTrue(TodayStateLogic.shouldRetainReadablePageOnReadError(readable, cannotOpen))
        assertFalse(TodayStateLogic.shouldRetainReadablePageOnReadError(null, cannotOpen))
        assertFalse(TodayStateLogic.shouldRetainReadablePageOnReadError(readable, newerVersion))
    }

    @Test
    fun explainerResolutionRespectsSourceAndNeverCrossesSleepHrWithVitalsHr() {
        // Round 2 follow-up: Sleep's overnight HR explainer resolves strictly from lastNight, never
        // falling back to Vitals' resting HR summary or stale text when lastNight is absent.
        val vitalHr = local.example.raavu.engine.TodayVital(
            kind = "restingHR",
            label = "Resting heart rate",
            shortLabel = "RHR",
            valueText = "54",
            unitText = "bpm",
            missingText = "–",
            comparisonText = "1 bpm below average",
            tone = "good",
            arrowDirection = "down",
            shortDelta = "↓1",
            why = "Lower at rest suggests good recovery.",
            isCalibrating = false,
            spoken = "Resting heart rate 54 bpm from Vitals",
            explainerId = "resting_hr"
        )
        val snapWithVitalsOnly = stubSnapshot(generation = 20L).copy(
            vitals = local.example.raavu.engine.TodayVitals(
                title = "Vitals",
                allMissing = false,
                allCalibrating = false,
                calibratingBanner = null,
                emptyMessage = "",
                rows = listOf(vitalHr),
                caption = ""
            ),
            lastNight = null
        )
        assertEquals(
            "Resting heart rate 54 bpm from Vitals",
            TodayStateLogic.resolveExplainerCurrent(snapWithVitalsOnly, "vitals", "resting_hr")
        )
        assertNull(
            "Sleep overnight HR explainer must NOT leak Vitals resting HR summary when lastNight is null",
            TodayStateLogic.resolveExplainerCurrent(snapWithVitalsOnly, "last_night_hr", "resting_hr")
        )
    }

    @Test
    fun trendsCoordinatorAndLiveHeaderRejectStaleSnapshotsAndUpdateSyncStage() {
        val coord = TrendsPageCoordinator()
        val req1 = coord.beginRequest()
        val req2 = coord.beginRequest()
        val snap1 = local.example.raavu.engine.TrendsPageSnapshot(
            snapshotGeneration = 1L,
            emptyState = null,
            emptyTitle = null,
            emptyMessage = null,
            emptyDetail = null,
            emptySpinning = false,
            todayIso = "2026-11-16",
            rangeDays = 7,
            hasData = true,
            headerTitle = "Trends",
            headerSubtitle = "Connecting…",
            showUpdating = true,
            syncProblemText = null,
            weekReview = null,
            dayLabels = listOf("16 Nov"),
            scores = null,
            recovery = emptyList(),
            stress = null,
            steps = null,
            weekendSleep = null,
            dataCoverage = null,
            ringBattery = null,
            explainers = emptyMap(),
            footerLines = emptyList()
        )
        assertFalse(coord.shouldApply(req1, snap1))
        assertTrue(coord.shouldApply(req2, snap1.copy(snapshotGeneration = 2L)))

        val syncing = stubSyncStatus(isSyncing = true, syncStageLabel = "Reading HRV… 35 of 43", hasData = true)
        val live = TodayStateLogic.resolveTrendsLiveHeaderStatus(snap1, rangeDays = 7, liveSyncStatus = syncing)
        assertTrue(live.showUpdating)
        assertEquals("Reading HRV… 35 of 43", live.subtitle)

        val idle = stubSyncStatus(isSyncing = false, syncStageLabel = null, hasData = true)
        val afterSync = TodayStateLogic.resolveTrendsLiveHeaderStatus(snap1, rangeDays = 30, liveSyncStatus = idle)
        assertFalse(afterSync.showUpdating)
        assertEquals("The last 30 days with data", afterSync.subtitle)
    }

    @Test
    fun explainerResolutionCoversEveryTodaySourceAndSleepStagesHasNoYoursLine() {
        // Blocking 3: Sleep stages in Last night must pass source "last_night_stages" and show NO
        // "Yours" line, while overnight HR shows its own valueText and never leaks into stages.
        val heroScore = local.example.raavu.engine.TodayHeroScore(
            title = "Readiness",
            score = 88,
            displayValue = "88",
            colorKey = "readiness",
            band = "Good",
            bandKind = "good",
            inProgress = false,
            stepsSoFarText = null,
            stepsSoFarCaption = null,
            leadLine = null,
            shortUsualLine = null,
            explainerId = "readiness",
            explainerCurrent = "88 · Good",
            comparisonLines = emptyList(),
            spokenLabel = "Readiness 88"
        )
        val heroVital = local.example.raavu.engine.TodayVital(
            kind = "restingHR",
            label = "Resting heart rate",
            shortLabel = "RHR",
            valueText = "54",
            unitText = "bpm",
            missingText = "–",
            comparisonText = "1 bpm below average",
            tone = "good",
            arrowDirection = "down",
            shortDelta = "↓1",
            why = "",
            isCalibrating = false,
            spoken = "Resting heart rate 54 bpm",
            explainerId = "resting-heart-rate"
        )
        val snap = stubSnapshot(generation = 25L).copy(
            hero = local.example.raavu.engine.TodayHero(
                heading = "Good morning",
                scores = listOf(heroScore),
                ambientMood = "warm",
                isPersonalBest = false,
                personalBestLine = null,
                dayLine = null,
                leadPoints = null,
                vitalsStrip = listOf(heroVital),
                noteFirstSentence = null,
                noteFullText = null,
                noteAuthor = null,
                calibratingShort = null,
                calibratingFull = null,
                spokenLabel = ""
            ),
            lastNight = local.example.raavu.engine.TodayLastNight(
                title = "Last night",
                hasNight = true,
                emptyNightMessage = "",
                inBedLine = "23:00–06:30",
                asleepText = "7 h 00 m",
                stages = emptyList(),
                hypnogram = local.example.raavu.engine.TodayHypnogram(
                    domainMinutes = 450.0,
                    spans = emptyList(),
                    connectors = emptyList(),
                    xTicks = emptyList(),
                    caption = "",
                    spokenSummary = "",
                    explainerId = "sleep-stages"
                ),
                stagesUnreadableLine = null,
                partialUnreadableLine = null,
                correctedLine = null,
                sleepBalance = null,
                tonightBedtime = null,
                overnightHR = local.example.raavu.engine.TodayOvernightHR(
                    title = "Resting heart rate",
                    valueText = "Lowest 54 bpm at 03:30",
                    curveSentence = null,
                    emptyMessage = "",
                    domainMinutes = 450.0,
                    yMin = 45.0,
                    yMax = 75.0,
                    yTicks = emptyList(),
                    xTicks = emptyList(),
                    points = emptyList(),
                    lowestPoint = null,
                    lowestLabel = null,
                    usualMean = null,
                    usualKeyText = null,
                    usualKeySpoken = null,
                    caption = "",
                    spokenSummary = "",
                    explainerId = "resting-heart-rate"
                )
            ),
            vitals = local.example.raavu.engine.TodayVitals(
                title = "Vitals",
                allMissing = false,
                allCalibrating = false,
                calibratingBanner = null,
                emptyMessage = "",
                rows = listOf(heroVital),
                caption = ""
            )
        )

        assertEquals("88 · Good", TodayStateLogic.resolveExplainerCurrent(snap, "hero_score", "readiness"))
        assertEquals("Resting heart rate 54 bpm", TodayStateLogic.resolveExplainerCurrent(snap, "hero_vital", "resting-heart-rate"))
        assertNull(
            "About Sleep stages must NOT display a Yours line",
            TodayStateLogic.resolveExplainerCurrent(snap, "last_night_stages", "sleep-stages")
        )
        assertNull(
            "last_night_hr must NOT leak overnight HR text when explainerId is sleep-stages",
            TodayStateLogic.resolveExplainerCurrent(snap, "last_night_hr", "sleep-stages")
        )
        assertEquals(
            "Lowest 54 bpm at 03:30",
            TodayStateLogic.resolveExplainerCurrent(snap, "last_night_hr", "resting-heart-rate")
        )
        assertEquals("Resting heart rate 54 bpm", TodayStateLogic.resolveExplainerCurrent(snap, "vitals", "resting-heart-rate"))
        assertNull(TodayStateLogic.resolveExplainerCurrent(snap, "activity", "steps-calories"))
        assertNull(TodayStateLogic.resolveExplainerCurrent(snap, "through_the_day", "resting-heart-rate"))
    }

    @Test
    fun staleStartupResultNeverCapturesHeldSleepNeedWhenClockChangedDuringStartup() {
        // Small S5: When preserveClockSelection is true (midnight/clock change landed while startup
        // was in flight), the old startup snapshot must NOT repopulate heldNeedDayIso/heldNeedMinutes.
        assertFalse(
            TodayStateLogic.shouldCaptureHeldNeed(
                preserveClockSelection = true,
                emptyState = null,
                heldNeedDayIso = null,
                snapTodayIso = "2026-11-16"
            )
        )
        assertTrue(
            TodayStateLogic.shouldCaptureHeldNeed(
                preserveClockSelection = false,
                emptyState = null,
                heldNeedDayIso = null,
                snapTodayIso = "2026-11-16"
            )
        )
        assertFalse(
            TodayStateLogic.shouldCaptureHeldNeed(
                preserveClockSelection = false,
                emptyState = null,
                heldNeedDayIso = "2026-11-16",
                snapTodayIso = "2026-11-16"
            )
        )
        assertFalse(
            TodayStateLogic.shouldCaptureHeldNeed(
                preserveClockSelection = false,
                emptyState = "no_data_yet",
                heldNeedDayIso = null,
                snapTodayIso = "2026-11-16"
            )
        )
    }

    @Test
    fun englishRegionLocaleSendsOnlyEnglishAndRegionForForeignAndExtendedTags() {
        // Round 2 Blocking 3: German, Egyptian Arabic (with and without -u-nu-arab), language-only,
        // script-qualified, and private-extension tags must collapse strictly to `en-<REGION>` or `en`.
        assertEquals("en-US", EnglishRegionLocale.tagFor(Locale.US))
        assertEquals("en-GB", EnglishRegionLocale.tagFor(Locale.UK))
        assertEquals("en-DE", EnglishRegionLocale.tagFor(Locale.GERMANY))
        assertEquals("en", EnglishRegionLocale.tagFor(Locale.GERMAN))
        assertEquals("en-EG", EnglishRegionLocale.tagFor(Locale.forLanguageTag("ar-EG")))
        assertEquals("en-EG", EnglishRegionLocale.tagFor(Locale.forLanguageTag("ar-EG-u-nu-arab")))
        assertEquals("en", EnglishRegionLocale.tagFor(Locale.forLanguageTag("ar-u-nu-arab")))

        assertEquals("en-US", EnglishRegionLocale.tagForLanguageTag("en-US"))
        assertEquals("en-GB", EnglishRegionLocale.tagForLanguageTag("en-GB"))
        assertEquals("en-DE", EnglishRegionLocale.tagForLanguageTag("de-DE"))
        assertEquals("en-EG", EnglishRegionLocale.tagForLanguageTag("ar-EG"))
        assertEquals("en-EG", EnglishRegionLocale.tagForLanguageTag("ar-EG-u-nu-arab"))
        assertEquals("en-EG", EnglishRegionLocale.tagForLanguageTag("ar_EG@numbers=arab"))
        assertEquals("en-CN", EnglishRegionLocale.tagForLanguageTag("zh-Hans-CN"))
        assertEquals("en-419", EnglishRegionLocale.tagForLanguageTag("es-419"))
        assertEquals("en", EnglishRegionLocale.tagForLanguageTag("de"))
        assertEquals("en", EnglishRegionLocale.tagForLanguageTag("ar-u-nu-arab"))
        assertEquals("en", EnglishRegionLocale.tagForLanguageTag("de-x-DE"))
        assertEquals("en", EnglishRegionLocale.tagForLanguageTag(""))

        // Verify TodayTestOverrides.currentLocaleId() normalizes both override and live Locale.getDefault().
        val savedDefault = Locale.getDefault()
        try {
            TodayTestOverrides.reset()
            TodayTestOverrides.localeIdOverride = "de-DE"
            assertEquals("en-DE", TodayTestOverrides.currentLocaleId())
            TodayTestOverrides.localeIdOverride = "ar-EG-u-nu-arab"
            assertEquals("en-EG", TodayTestOverrides.currentLocaleId())
            TodayTestOverrides.localeIdOverride = "de"
            assertEquals("en", TodayTestOverrides.currentLocaleId())

            TodayTestOverrides.localeIdOverride = null
            Locale.setDefault(Locale.forLanguageTag("de-DE"))
            assertEquals("en-DE", TodayTestOverrides.currentLocaleId())
            Locale.setDefault(Locale.forLanguageTag("ar-EG-u-nu-arab"))
            assertEquals("en-EG", TodayTestOverrides.currentLocaleId())
            Locale.setDefault(Locale.GERMAN)
            assertEquals("en", TodayTestOverrides.currentLocaleId())
        } finally {
            TodayTestOverrides.reset()
            Locale.setDefault(savedDefault)
        }
    }

    @Test
    fun ringBatteryKeepsLastGoodReadingsAcrossBusyOrFailedTodayRead() {
        // Round 2 Small #2: An empty battery from a busy or failed Today read must not hide good
        // readings from Trends or `lastGoodRingBattery`, while still taking the freshest `lastSyncedText`.
        val goodBattery = RingBatteryInfo(
            hasReadings = true,
            emptyMessage = "No battery readings yet. The ring's level is read at every sync.",
            levelLabel = "Level",
            levelValue = "78",
            levelUnit = "%",
            batterySymbol = "battery.75percent",
            drainLabel = "Drain",
            drainValue = "12%",
            drainUnit = "/day",
            timeLeftLabel = "Time left",
            timeLeftValue = "6",
            timeLeftUnit = "days",
            projectionLine = "At this pace, charge around Sunday.",
            warn = false,
            chargeSoonLabel = "Charge soon",
            lastSyncedText = "Synced 08:00"
        )
        val emptyFromBusyToday = RingBatteryInfo(
            hasReadings = false,
            emptyMessage = "No battery readings yet. The ring's level is read at every sync.",
            levelLabel = "Level",
            levelValue = "–",
            levelUnit = "",
            batterySymbol = null,
            drainLabel = "Drain",
            drainValue = "–",
            drainUnit = "",
            timeLeftLabel = "Time left",
            timeLeftValue = "–",
            timeLeftUnit = "",
            projectionLine = null,
            warn = false,
            chargeSoonLabel = "Charge soon",
            lastSyncedText = "Synced 08:15"
        )

        val olderToday52 = goodBattery.copy(levelValue = "52", lastSyncedText = "Synced 07:30")
        val newerTrends19 = goodBattery.copy(levelValue = "19", lastSyncedText = "Synced 09:00")

        // Round 3 Small #2: Newer Trends (19%) in lastGoodBattery beats older Today (52%).
        val resolvedNewerTrends = TodayStateLogic.resolveRingBattery(
            lastGoodBattery = newerTrends19,
            latestBattery = newerTrends19,
            todayBattery = olderToday52,
            trendsBattery = newerTrends19
        )
        assertTrue(resolvedNewerTrends?.hasReadings == true)
        assertEquals("19", resolvedNewerTrends?.levelValue)
        assertEquals("Synced 09:00", resolvedNewerTrends?.lastSyncedText)

        // Round 3 Small #2: Genuine empty Today after switching/forgetting clears lastGoodBattery
        // and must NOT let an older Trends page resurrect stale 52% readings!
        val cleared = TodayStateLogic.updateLastGoodRingBattery(olderToday52, "no_data_yet", emptyFromBusyToday)
        assertNull(cleared)
        val resolvedEmptyAfterClear = TodayStateLogic.resolveRingBattery(
            lastGoodBattery = cleared,
            latestBattery = emptyFromBusyToday,
            todayBattery = emptyFromBusyToday,
            trendsBattery = olderToday52
        )
        assertFalse(resolvedEmptyAfterClear?.hasReadings == true)
        assertEquals("Synced 08:15", resolvedEmptyAfterClear?.lastSyncedText)

        // Busy Today keeps lastGoodBattery (78%) while taking Today's fresher lastSyncedText.
        val keptOnBusy = TodayStateLogic.updateLastGoodRingBattery(goodBattery, "first_sync_running", emptyFromBusyToday)
        val resolvedFromLastGood = TodayStateLogic.resolveRingBattery(
            lastGoodBattery = keptOnBusy,
            latestBattery = emptyFromBusyToday,
            todayBattery = emptyFromBusyToday,
            trendsBattery = goodBattery
        )
        assertTrue(resolvedFromLastGood?.hasReadings == true)
        assertEquals("78", resolvedFromLastGood?.levelValue)
        assertEquals("Synced 08:15", resolvedFromLastGood?.lastSyncedText)

        // updateLastGoodRingBattery preserves prior good battery on busy/error, clears on genuine empty.
        assertEquals(
            goodBattery,
            TodayStateLogic.updateLastGoodRingBattery(goodBattery, "first_sync_running", emptyFromBusyToday)
        )
        assertEquals(
            goodBattery,
            TodayStateLogic.updateLastGoodRingBattery(goodBattery, "cannot_open_data", emptyFromBusyToday)
        )
        assertEquals(
            goodBattery,
            TodayStateLogic.updateLastGoodRingBattery(goodBattery, "newer_version", emptyFromBusyToday)
        )
        assertNull(
            TodayStateLogic.updateLastGoodRingBattery(goodBattery, "no_data_yet", emptyFromBusyToday)
        )
        assertNull(
            TodayStateLogic.updateLastGoodRingBattery(goodBattery, null, emptyFromBusyToday)
        )
        assertEquals(
            goodBattery,
            TodayStateLogic.updateLastGoodRingBattery(null, null, goodBattery)
        )
    }

    @Test
    fun storeErrorBusyRetainsReadableTrendsPageWithoutReplacingIt() {
        // Round 2 Small #3 & Round 3 Small #3: `StoreError.busy` (`emptyState == "first_sync_running"`)
        // keeps an existing readable Trends page ONLY when its range and calendar day match the request.
        val readable = TrendsPageSnapshot(
            snapshotGeneration = 10L,
            emptyState = null,
            emptyTitle = null,
            emptyMessage = null,
            emptyDetail = null,
            emptySpinning = false,
            todayIso = "2026-11-16",
            rangeDays = 7,
            hasData = true,
            headerTitle = "Trends",
            headerSubtitle = "The last 7 days with data",
            showUpdating = false,
            syncProblemText = null,
            weekReview = null,
            dayLabels = listOf("16 Nov"),
            scores = null,
            recovery = emptyList(),
            stress = null,
            steps = null,
            weekendSleep = null,
            dataCoverage = null,
            ringBattery = null,
            explainers = emptyMap(),
            footerLines = emptyList()
        )
        val busySameRangeAndDay = readable.copy(
            snapshotGeneration = 11L,
            emptyState = "first_sync_running",
            hasData = false,
            emptyMessage = "Your ring is syncing…",
            emptySpinning = true
        )
        val busyDifferentRange = busySameRangeAndDay.copy(snapshotGeneration = 12L, rangeDays = 30)
        val busyDifferentDay = busySameRangeAndDay.copy(snapshotGeneration = 13L, todayIso = "2026-11-17")
        val busyDifferentRangeAndDay = busySameRangeAndDay.copy(
            snapshotGeneration = 14L,
            rangeDays = 30,
            todayIso = "2026-11-17"
        )
        val noData = readable.copy(
            snapshotGeneration = 15L,
            emptyState = "no_data_yet",
            hasData = false
        )

        assertTrue(TodayStateLogic.shouldRetainReadableTrendsOnBusy(readable, busySameRangeAndDay))
        assertFalse(
            "Busy 30-day read must not retain stale 7-day Trends page",
            TodayStateLogic.shouldRetainReadableTrendsOnBusy(readable, busyDifferentRange)
        )
        assertFalse(
            "Busy read after midnight must not retain yesterday's Trends page",
            TodayStateLogic.shouldRetainReadableTrendsOnBusy(readable, busyDifferentDay)
        )
        assertFalse(
            "Busy 30-day read after midnight must not retain yesterday's 7-day page",
            TodayStateLogic.shouldRetainReadableTrendsOnBusy(readable, busyDifferentRangeAndDay)
        )
        assertFalse(TodayStateLogic.shouldRetainReadableTrendsOnBusy(null, busySameRangeAndDay))
        assertFalse(TodayStateLogic.shouldRetainReadableTrendsOnBusy(noData, busySameRangeAndDay))
        assertFalse(TodayStateLogic.shouldRetainReadableTrendsOnBusy(readable, noData))
    }

    @Test
    fun wallDayIsoUsesGregorianCalendarEvenUnderThaiLocale() {
        // Round 3 Small #4: `wallDayIso` must always return a Gregorian ISO year (2026), never
        // a Buddhist Era year (2569) when the phone locale uses a non-Gregorian calendar.
        val saved = Locale.getDefault()
        try {
            Locale.setDefault(Locale.forLanguageTag("th-TH"))
            // 2026-11-16T14:30:00Z == 2026-11-16 08:30 America/Chicago
            assertEquals("2026-11-16", MainActivity.wallDayIso("America/Chicago", 1_794_839_400L))
            Locale.setDefault(Locale.forLanguageTag("ja-JP-u-ca-japanese"))
            assertEquals("2026-11-16", MainActivity.wallDayIso("America/Chicago", 1_794_839_400L))
        } finally {
            Locale.setDefault(saved)
        }
    }

    @Test
    fun trendsStillReloadsOnSyncStatusWhenFirstTodayReadFailed() {
        // Round 2 Small #4: Even when `initialPageLoaded == false` (first Today read failed),
        // a sync ending must reload Trends whenever Trends is visible or already loaded.
        assertTrue(
            TodayStateLogic.shouldReloadTrendsOnSyncStatus(
                reloadOnGenerationChange = true,
                startupInFlight = false,
                onTrendsOrHasSnapshot = true,
                trendsSyncChanged = true
            )
        )
        assertFalse(
            TodayStateLogic.shouldReloadTrendsOnSyncStatus(
                reloadOnGenerationChange = true,
                startupInFlight = true,
                onTrendsOrHasSnapshot = true,
                trendsSyncChanged = true
            )
        )
        assertFalse(
            TodayStateLogic.shouldReloadTrendsOnSyncStatus(
                reloadOnGenerationChange = true,
                startupInFlight = false,
                onTrendsOrHasSnapshot = false,
                trendsSyncChanged = true
            )
        )
        assertFalse(
            TodayStateLogic.shouldReloadTrendsOnSyncStatus(
                reloadOnGenerationChange = true,
                startupInFlight = false,
                onTrendsOrHasSnapshot = true,
                trendsSyncChanged = false
            )
        )
        assertFalse(
            TodayStateLogic.shouldReloadTrendsOnSyncStatus(
                reloadOnGenerationChange = false,
                startupInFlight = false,
                onTrendsOrHasSnapshot = true,
                trendsSyncChanged = true
            )
        )
    }

    @Test
    fun cannotOpenDataTrendsRetentionRequiresMatchingRangeAndCalendarDay() {
        // Leftover #6: cannot_open_data retains a readable Trends page ONLY for the same range and day.
        val readable7d = local.example.raavu.engine.TrendsPageSnapshot(
            snapshotGeneration = 20L,
            emptyState = null,
            emptyTitle = null,
            emptyMessage = null,
            emptyDetail = null,
            emptySpinning = false,
            todayIso = "2026-11-16",
            rangeDays = 7,
            hasData = true,
            headerTitle = "Trends",
            headerSubtitle = "The last 7 days with data",
            showUpdating = false,
            syncProblemText = null,
            weekReview = null,
            dayLabels = listOf("16 Nov"),
            scores = null,
            recovery = emptyList(),
            stress = null,
            steps = null,
            weekendSleep = null,
            dataCoverage = null,
            ringBattery = null,
            explainers = emptyMap(),
            footerLines = emptyList()
        )
        val errSame = readable7d.copy(
            snapshotGeneration = 21L,
            emptyState = "cannot_open_data",
            hasData = false
        )
        assertTrue(TodayStateLogic.shouldRetainReadableTrendsOnReadError(readable7d, errSame))
        assertFalse(
            "30-day cannot_open_data must not retain stale 7-day Trends",
            TodayStateLogic.shouldRetainReadableTrendsOnReadError(readable7d, errSame.copy(rangeDays = 30))
        )
        assertFalse(
            "Next-day cannot_open_data must not retain yesterday's Trends",
            TodayStateLogic.shouldRetainReadableTrendsOnReadError(readable7d, errSame.copy(todayIso = "2026-11-17"))
        )
    }

    @Test
    fun transientFallbackBatteryWithLastSyncLevelNeverReplacesDbDrainAndMidnightSyncedStillUpdates() {
        // Leftovers #7 and #8:
        // 1. A DB-backed battery has Drain + Time left; a transient/busy fallback from buildEmpty
        //    with lastSync.battery (hasReadings=true, fromDatabase=false, Drain="—") must NOT
        //    overwrite currentLastGood.
        // 2. When both Today and Trends are retained past midnight, latestLastSyncedText still
        //    updates Ring's "Synced" header to "Synced yesterday 23:58".
        val dbBattery = local.example.raavu.engine.RingBatteryInfo(
            hasReadings = true,
            emptyMessage = "",
            levelLabel = "Level at 23:58",
            levelValue = "84",
            levelUnit = "%",
            batterySymbol = "battery.75percent",
            drainLabel = "Drain",
            drainValue = "0.5",
            drainUnit = "%/h",
            timeLeftLabel = "Time left",
            timeLeftValue = "5",
            timeLeftUnit = "days",
            projectionLine = "About 5 days left",
            warn = false,
            chargeSoonLabel = "Charge soon",
            lastSyncedText = "Synced 23:58",
            fromDatabase = true
        )
        val fallbackBusyBattery = dbBattery.copy(
            drainValue = "—",
            drainUnit = "",
            timeLeftValue = "—",
            timeLeftUnit = "",
            projectionLine = "Sync a couple of times over a few hours to estimate battery life.",
            lastSyncedText = "Synced yesterday 23:58",
            fromDatabase = false
        )

        val kept = TodayStateLogic.updateLastGoodRingBattery(
            currentLastGood = dbBattery,
            incomingEmptyState = "first_sync_running",
            incomingBattery = fallbackBusyBattery
        )
        assertEquals("0.5", kept?.drainValue)
        assertEquals("5", kept?.timeLeftValue)

        // When currentLastGood is null, fallback with hasReadings=true is still allowed as initial fallback.
        val initialFallback = TodayStateLogic.updateLastGoodRingBattery(
            currentLastGood = null,
            incomingEmptyState = "cannot_open_data",
            incomingBattery = fallbackBusyBattery
        )
        assertEquals("84", initialFallback?.levelValue)

        // Leftover #7: latestLastSyncedText overrides older retained page timestamps.
        val resolved = TodayStateLogic.resolveRingBattery(
            lastGoodBattery = kept,
            latestBattery = dbBattery,
            todayBattery = dbBattery,
            trendsBattery = dbBattery,
            latestLastSyncedText = "Synced yesterday 23:58"
        )
        assertEquals("Synced yesterday 23:58", resolved?.lastSyncedText)
        assertEquals("0.5", resolved?.drainValue)
        assertEquals("5", resolved?.timeLeftValue)
    }

    @Test
    fun clockChangeAfterFailedTodayStartRefreshesTrendsAndRingWithoutTouchingToday() {
        // Leftover #5: when Today failed to load (`initialPageLoaded == false`), clock changes
        // still allow refreshing loaded Trends and Ring once startup is not in flight.
        assertTrue(
            TodayStateLogic.shouldRefreshTrendsOnClockWhenTodayUnloaded(
                startupInFlight = false,
                initialPageLoaded = false,
                onTrendsOrHasSnapshot = true
            )
        )
        assertFalse(
            TodayStateLogic.shouldRefreshTrendsOnClockWhenTodayUnloaded(
                startupInFlight = true,
                initialPageLoaded = false,
                onTrendsOrHasSnapshot = true
            )
        )
        assertTrue(
            TodayStateLogic.shouldRefreshRingOnClockWhenTodayUnloaded(
                startupInFlight = false,
                initialPageLoaded = false,
                onRingOrHasSyncOrBattery = true
            )
        )
        assertFalse(
            TodayStateLogic.shouldRefreshRingOnClockWhenTodayUnloaded(
                startupInFlight = false,
                initialPageLoaded = true,
                onRingOrHasSyncOrBattery = true
            )
        )
    }
}
