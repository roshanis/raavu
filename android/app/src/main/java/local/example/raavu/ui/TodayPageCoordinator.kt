package local.example.raavu.ui

import local.example.raavu.engine.EarlyPrivacyModeReader
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.RingBatteryInfo
import local.example.raavu.engine.SettingsSnapshot
import local.example.raavu.engine.SyncStatus
import local.example.raavu.engine.TodayPageSnapshot
import local.example.raavu.engine.TodayTestOverrides
import local.example.raavu.engine.TrendsPageSnapshot
import java.io.File
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors
import java.util.concurrent.Future

/**
 * Pure monotonic ordering guard for asynchronous Today page loads.
 * Guarantees that any superseded request (`requestId < latestRequestId`) is dropped immediately
 * as soon as a newer request exists (even while the newer request is still in flight), and that
 * an older Swift snapshot generation can never overwrite a newer one.
 */
class TodayPageCoordinator {
    private var latestRequestId: Long = 0L
    private var lastAppliedRequestId: Long = 0L
    private var lastAppliedGeneration: Long = -1L

    @Synchronized
    fun beginRequest(): Long {
        latestRequestId += 1L
        return latestRequestId
    }

    @Synchronized
    fun shouldApply(requestId: Long, snapshot: TodayPageSnapshot): Boolean {
        if (requestId < latestRequestId) return false
        if (requestId < lastAppliedRequestId) return false
        if (snapshot.snapshotGeneration <= lastAppliedGeneration) return false
        lastAppliedRequestId = requestId
        lastAppliedGeneration = snapshot.snapshotGeneration
        return true
    }

    @Synchronized
    fun shouldApplyError(requestId: Long): Boolean {
        if (requestId < latestRequestId) return false
        if (requestId < lastAppliedRequestId) return false
        lastAppliedRequestId = requestId
        return true
    }

    @Synchronized
    fun reset() {
        latestRequestId = 0L
        lastAppliedRequestId = 0L
        lastAppliedGeneration = -1L
    }
}

/**
 * Pure monotonic ordering guard for asynchronous Trends page loads (7d/30d switches, sync updates,
 * pull-to-refresh) so a slower earlier read can never overwrite a newer range or sync result.
 */
class TrendsPageCoordinator {
    private var latestRequestId: Long = 0L
    private var lastAppliedRequestId: Long = 0L
    private var lastAppliedGeneration: Long = -1L

    @Synchronized
    fun beginRequest(): Long {
        latestRequestId += 1L
        return latestRequestId
    }

    @Synchronized
    fun shouldApply(requestId: Long, snapshot: TrendsPageSnapshot): Boolean {
        if (requestId < latestRequestId) return false
        if (requestId < lastAppliedRequestId) return false
        if (snapshot.snapshotGeneration <= lastAppliedGeneration) return false
        lastAppliedRequestId = requestId
        lastAppliedGeneration = snapshot.snapshotGeneration
        return true
    }

    @Synchronized
    fun shouldApplyError(requestId: Long): Boolean {
        if (requestId < latestRequestId) return false
        if (requestId < lastAppliedRequestId) return false
        lastAppliedRequestId = requestId
        return true
    }
}

/**
 * Tracks optimistic card fold taps so a page read started before a tap (or whose callback was
 * already queued when the user tapped) never reverts the card's open state while still letting
 * fresh readings/scores land, and always respecting forced-open cards (`foldable == false`).
 */
class PendingFoldOverlay {
    private data class Entry(
        val toggleId: Long,
        val desiredOpen: Boolean,
        val completedSeq: Long?
    )

    private var nextToggleId: Long = 0L
    private var completedSeqCounter: Long = 0L
    private val entries = HashMap<String, Entry>()

    @Synchronized
    fun recordToggle(cardKey: String, desiredOpen: Boolean): Long {
        nextToggleId += 1L
        entries[cardKey] = Entry(nextToggleId, desiredOpen, completedSeq = null)
        return nextToggleId
    }

    @Synchronized
    fun markPersisted(cardKey: String, toggleId: Long) {
        completedSeqCounter += 1L
        val current = entries[cardKey]
        if (current != null && current.toggleId == toggleId) {
            entries[cardKey] = current.copy(completedSeq = completedSeqCounter)
        }
    }

    @Synchronized
    fun markFailed(cardKey: String, toggleId: Long) {
        val current = entries[cardKey]
        if (current != null && current.toggleId == toggleId) {
            entries.remove(cardKey)
        }
    }

    @Synchronized
    fun latestDesiredOpen(cardKey: String): Boolean? = entries[cardKey]?.desiredOpen

    @Synchronized
    fun captureReadFoldSeq(): Long = completedSeqCounter

    @Synchronized
    fun applyToSnapshot(snapshot: TodayPageSnapshot, readStartFoldSeq: Long): TodayPageSnapshot {
        if (entries.isEmpty()) return snapshot
        val iter = entries.entries.iterator()
        while (iter.hasNext()) {
            val e = iter.next().value
            if (e.completedSeq != null && e.completedSeq <= readStartFoldSeq) {
                iter.remove()
            }
        }
        if (entries.isEmpty()) return snapshot
        var changed = false
        val updatedSlots = snapshot.slots.map { slot ->
            // Respect cards held open (`foldable == false`, e.g., Morning's Last night).
            if (!slot.foldable) {
                slot
            } else {
                val pending = entries[slot.key]
                if (pending != null && slot.isOpen != pending.desiredOpen) {
                    changed = true
                    slot.copy(isOpen = pending.desiredOpen)
                } else {
                    slot
                }
            }
        }
        return if (changed) snapshot.copy(slots = updatedSlots) else snapshot
    }
}

/**
 * Process-scoped serial executor for persisting user card fold taps so closing or rotating an
 * Activity (`onDestroy`) never drops a tap that was just queued (Addition A).
 */
object FoldPersistence {
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-fold-persist").apply { isDaemon = true }
    }

    fun submit(task: () -> Unit): Future<*> = executor.submit(task)

    /** Waits on a background thread for any already-queued fold writes to finish on disk. */
    fun awaitPending() {
        try {
            executor.submit {}.get()
        } catch (_: Exception) {
        }
    }
}

/**
 * Process-scoped serial executor and pending-state coordinator for settings updates (Round 1
 * Points 2, 14 & 27; Round 2 Point 3):
 * - Runs settings writes off the Activity's read worker so a slow Today read never delays a
 *   Privacy mode write, and destroying/rotating the old Activity never drops the write or loses
 *   its result.
 * - Tracks any in-flight OR failed Privacy mode activation (`pendingPrivacyOnCount` and
 *   `privacyActivationFailed`) so a recreated Activity arms `FLAG_SECURE` and `PrivacyCoverCard`
 *   on Frame 1, an older failure can never lift the cover while a newer activation is waiting,
 *   and a failed Privacy activation keeps readings covered until "Try again" succeeds or the
 *   person explicitly taps "Leave it off".
 * - Tracks sticky `pendingResetHeldMoment` across back-to-back edits (Point 14).
 * - Retains and combines failed writes (`unshownFailure`) across coalesced writes, screen
 *   changes, and rotations until the person explicitly dismisses or resolves them (Round 2 Point 3).
 */
object SettingsPersistence {
    private val RESET_ELIGIBLE_ERROR_CODES = setOf(
        "settings_problem_reset_required",
        "settings_unreadable",
        "settings_newer_version",
        "settings_damaged_reset_required"
    )

    data class RetainedFailure(
        val failureSeq: Long,
        val error: local.example.raavu.engine.EngineError,
        val failureCount: Int = 1,
        val offersReset: Boolean = false,
        val privacyActivationFailed: Boolean = false
    )

    data class Outcome(
        val seq: Long,
        val result: EngineResult<SettingsSnapshot>,
        val reloadPages: Boolean,
        val resetHeldMoment: Boolean,
        val retainedFailure: RetainedFailure? = null,
        val latestSuccessSnapshot: SettingsSnapshot? = null,
        val resetSucceeded: Boolean = false
    )

    private val lock = Any()
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-settings-persist").apply { isDaemon = true }
    }
    private val listeners = CopyOnWriteArraySet<(Outcome) -> Unit>()

    private var latestSeq: Long = 0L
    private var inFlightCount: Int = 0
    private var pendingPrivacyOnCount: Int = 0
    private var privacyActivationFailed: Boolean = false
    private var pendingReloadPages: Boolean = false
    private var pendingResetHeldMoment: Boolean = false
    private var pendingResetSucceeded: Boolean = false
    private var pendingSuccessSnapshot: SettingsSnapshot? = null
    private var unshownFailure: RetainedFailure? = null

    fun addListener(listener: (Outcome) -> Unit) {
        listeners.add(listener)
    }

    fun removeListener(listener: (Outcome) -> Unit) {
        listeners.remove(listener)
    }

    fun peekUnshownFailure(): RetainedFailure? = synchronized(lock) { unshownFailure }

    fun isResetEligibleCode(code: String?): Boolean = code != null && code in RESET_ELIGIBLE_ERROR_CODES

    /**
     * Clears the retained error banner once the person explicitly dismisses it, taps "Leave it off",
     * or resolves it. Never clears a newer failure that arrived after `upToSeq`.
     */
    fun clearFailure(upToSeq: Long? = null, clearPrivacyFailure: Boolean = true) {
        synchronized(lock) {
            val current = unshownFailure
            if (current != null && (upToSeq == null || current.failureSeq <= upToSeq)) {
                unshownFailure = null
            }
            if (clearPrivacyFailure) {
                privacyActivationFailed = false
            }
        }
    }

    /**
     * Restores a retained failure (and failed Privacy-ON protection) from Android's
     * `savedInstanceState` after background process death, so Frame 1 stays covered until
     * "Try again" succeeds or "Leave it off" is tapped.
     */
    fun restoreFailureAfterProcessDeath(
        message: String?,
        offersReset: Boolean,
        privacyActivationFailed: Boolean
    ) {
        if (!privacyActivationFailed && message.isNullOrBlank()) return
        synchronized(lock) {
            if (privacyActivationFailed) {
                this.privacyActivationFailed = true
            }
            if (unshownFailure == null && !message.isNullOrBlank()) {
                latestSeq += 1L
                unshownFailure = RetainedFailure(
                    failureSeq = latestSeq,
                    error = local.example.raavu.engine.EngineError(
                        code = if (offersReset) "settings_problem_reset_required" else "settings_save_failed",
                        message = message
                    ),
                    failureCount = 1,
                    offersReset = offersReset,
                    privacyActivationFailed = privacyActivationFailed
                )
            } else if (unshownFailure != null && privacyActivationFailed && !unshownFailure!!.privacyActivationFailed) {
                unshownFailure = unshownFailure!!.copy(privacyActivationFailed = true)
            }
        }
    }

    /** Backwards-compatible alias used by unit tests; clears failure up to `failureSeq`. */
    fun markFailureShown(failureSeq: Long) {
        clearFailure(upToSeq = failureSeq, clearPrivacyFailure = true)
    }

    /**
     * Frame-1 synchronous Privacy mode check combining any in-flight or failed Privacy activation
     * with `EarlyPrivacyModeReader.readPrivacyModeSync`.
     */
    fun effectiveInitialPrivacyMode(storageDir: File): Boolean {
        val protectedInMemory = synchronized(lock) {
            pendingPrivacyOnCount > 0 || privacyActivationFailed
        }
        if (protectedInMemory) return true
        return EarlyPrivacyModeReader.readPrivacyModeSync(storageDir)
    }

    fun isPrivacyActivationPending(): Boolean = synchronized(lock) { pendingPrivacyOnCount > 0 }

    fun isPrivacyActivationFailed(): Boolean = synchronized(lock) { privacyActivationFailed }

    fun hasPendingWrites(): Boolean = synchronized(lock) { inFlightCount > 0 }

    fun submitUpdate(
        activatingPrivacy: Boolean,
        reloadPages: Boolean,
        resetHeldMoment: Boolean,
        isResetAction: Boolean = false,
        performWrite: () -> EngineResult<SettingsSnapshot>
    ): Long {
        val mySeq = synchronized(lock) {
            latestSeq += 1L
            inFlightCount += 1
            if (activatingPrivacy) {
                pendingPrivacyOnCount += 1
            }
            if (reloadPages) {
                pendingReloadPages = true
            }
            latestSeq
        }
        executor.execute {
            val delayMs = TodayTestOverrides.settingsWriteDelayMs
            if (delayMs > 0L) {
                try {
                    Thread.sleep(delayMs)
                } catch (_: InterruptedException) {
                }
            }
            val result = try {
                performWrite()
            } catch (_: Throwable) {
                EngineResult.Failure(
                    local.example.raavu.engine.EngineError(
                        "settings_save_failed",
                        "That change couldn't be saved. Try again."
                    )
                )
            }
            val outcome: Outcome? = synchronized(lock) {
                inFlightCount = (inFlightCount - 1).coerceAtLeast(0)
                if (activatingPrivacy) {
                    pendingPrivacyOnCount = (pendingPrivacyOnCount - 1).coerceAtLeast(0)
                }
                when (result) {
                    is EngineResult.Success -> {
                        pendingSuccessSnapshot = result.data
                        if (resetHeldMoment) {
                            pendingResetHeldMoment = true
                        }
                        if (activatingPrivacy) {
                            privacyActivationFailed = false
                            val cur = unshownFailure
                            if (cur != null && cur.privacyActivationFailed && cur.failureCount == 1) {
                                unshownFailure = null
                            } else if (cur != null && cur.privacyActivationFailed) {
                                unshownFailure = cur.copy(privacyActivationFailed = false)
                            }
                        }
                        if (isResetAction) {
                            // A successful "Start with fresh settings" clears EVERY earlier failure
                            // (including joined messages and failed Privacy-ON); any failure that
                            // arrives after the reset is still recorded normally.
                            privacyActivationFailed = false
                            unshownFailure = null
                            pendingResetSucceeded = true
                        }
                    }
                    is EngineResult.Failure -> {
                        if (activatingPrivacy) {
                            privacyActivationFailed = true
                        }
                        val plainMessage = result.error.message.ifBlank {
                            "That change couldn't be saved. Try again."
                        }
                        val incomingError = local.example.raavu.engine.EngineError(
                            code = result.error.code,
                            message = plainMessage
                        )
                        val incomingOffersReset = isResetEligibleCode(incomingError.code)
                        // If Start fresh wrote fresh settings (privacy off) and only sync-state
                        // update failed, drop pre-reset errors and show only the sync error.
                        if (isResetAction && incomingError.code == "wake_sync_save_failed") {
                            privacyActivationFailed = false
                            unshownFailure = RetainedFailure(
                                failureSeq = mySeq,
                                error = incomingError,
                                failureCount = 1,
                                offersReset = false,
                                privacyActivationFailed = false
                            )
                        } else {
                            val existing = unshownFailure
                            unshownFailure = if (existing == null) {
                                RetainedFailure(
                                    failureSeq = mySeq,
                                    error = incomingError,
                                    failureCount = 1,
                                    offersReset = incomingOffersReset,
                                    privacyActivationFailed = activatingPrivacy
                                )
                            } else {
                                val combinedMessage = combineFailureMessages(existing, plainMessage)
                                RetainedFailure(
                                    failureSeq = mySeq,
                                    error = local.example.raavu.engine.EngineError(
                                        code = incomingError.code,
                                        message = combinedMessage
                                    ),
                                    failureCount = existing.failureCount + 1,
                                    offersReset = existing.offersReset || incomingOffersReset,
                                    privacyActivationFailed = existing.privacyActivationFailed || activatingPrivacy
                                )
                            }
                        }
                    }
                }
                if (mySeq == latestSeq) {
                    val finalReload = pendingReloadPages
                    val finalResetHeld = pendingResetHeldMoment
                    val finalResetSucceeded = pendingResetSucceeded
                    val finalFailure = unshownFailure
                    val finalSuccess = pendingSuccessSnapshot
                    pendingReloadPages = false
                    pendingResetHeldMoment = false
                    pendingResetSucceeded = false
                    pendingSuccessSnapshot = null
                    Outcome(
                        seq = mySeq,
                        result = result,
                        reloadPages = finalReload,
                        resetHeldMoment = finalResetHeld,
                        retainedFailure = finalFailure,
                        latestSuccessSnapshot = finalSuccess,
                        resetSucceeded = finalResetSucceeded
                    )
                } else {
                    null
                }
            }
            if (outcome != null) {
                for (listener in listeners) {
                    try {
                        listener(outcome)
                    } catch (_: Exception) {
                    }
                }
            }
        }
        return mySeq
    }

    private fun combineFailureMessages(existing: RetainedFailure, nextMessage: String): String {
        val prefix = "More than one settings change couldn't be saved."
        val prevBody = existing.error.message.removePrefix("$prefix ").trim()
        val nextBody = nextMessage.trim()
        return when {
            prevBody.contains(nextBody) -> "$prefix $prevBody"
            else -> "$prefix $prevBody $nextBody"
        }
    }

    /** Waits on a background thread for any already-queued settings writes to finish on disk. */
    fun awaitPending() {
        try {
            executor.submit {}.get()
        } catch (_: Exception) {
        }
    }

    internal fun resetForTest() {
        awaitPending()
        synchronized(lock) {
            latestSeq = 0L
            inFlightCount = 0
            pendingPrivacyOnCount = 0
            privacyActivationFailed = false
            pendingReloadPages = false
            pendingResetHeldMoment = false
            pendingResetSucceeded = false
            pendingSuccessSnapshot = null
            unshownFailure = null
        }
    }
}

/**
 * Process-scoped serial executor for saving or resetting sleep-time corrections (`sleep-times.json`)
 * off the Activity's read worker so rotating or closing the screen never drops a pending save, and
 * any newly created Activity waits for pending writes before reading Today, Trends, or choices
 * (Round 2 Addition C).
 */
object SleepTimesPersistence {
    data class Outcome(
        val seq: Long,
        val dayIso: String,
        val resetToRing: Boolean,
        val result: EngineResult<local.example.raavu.engine.SleepTimeCorrectionResult>
    )

    private val lock = Any()
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "raavu-sleep-times-persist").apply { isDaemon = true }
    }
    private val listeners = CopyOnWriteArraySet<(Outcome) -> Unit>()

    private var latestSeq: Long = 0L
    private var inFlightCount: Int = 0
    private var latestCompletedOutcome: Outcome? = null

    fun addListener(listener: (Outcome) -> Unit) {
        listeners.add(listener)
    }

    fun removeListener(listener: (Outcome) -> Unit) {
        listeners.remove(listener)
    }

    fun hasPendingWrites(): Boolean = synchronized(lock) { inFlightCount > 0 }

    fun completedOutcomeFor(seq: Long): Outcome? = synchronized(lock) {
        latestCompletedOutcome?.takeIf { it.seq == seq }
    }

    fun submitCorrection(
        dayIso: String,
        resetToRing: Boolean,
        performWrite: () -> EngineResult<local.example.raavu.engine.SleepTimeCorrectionResult>
    ): Long {
        val mySeq = synchronized(lock) {
            latestSeq += 1L
            inFlightCount += 1
            latestSeq
        }
        executor.execute {
            val delayMs = local.example.raavu.engine.TodayTestOverrides.sleepTimesWriteDelayMs
            if (delayMs > 0L) {
                try {
                    Thread.sleep(delayMs)
                } catch (_: InterruptedException) {
                }
            }
            val result = try {
                performWrite()
            } catch (_: Throwable) {
                EngineResult.Failure(
                    local.example.raavu.engine.EngineError(
                        "sleep_times_save_failed",
                        "That didn't save. Try again."
                    )
                )
            }
            val outcome = Outcome(
                seq = mySeq,
                dayIso = dayIso,
                resetToRing = resetToRing,
                result = result
            )
            synchronized(lock) {
                inFlightCount = (inFlightCount - 1).coerceAtLeast(0)
                latestCompletedOutcome = outcome
            }
            for (listener in listeners) {
                try {
                    listener(outcome)
                } catch (_: Exception) {
                }
            }
        }
        return mySeq
    }

    /** Waits on a background thread for any already-queued sleep-times writes to finish on disk. */
    fun awaitPending() {
        try {
            executor.submit {}.get()
        } catch (_: Exception) {
        }
    }

    internal fun resetForTest() {
        awaitPending()
        synchronized(lock) {
            latestSeq = 0L
            inFlightCount = 0
            latestCompletedOutcome = null
        }
    }
}

/**
 * Pure Today screen state rules (day swipe anchor, live sync header overlay, held sleep need
 * including "none", and calendar date change reset) so they can be verified directly on the JVM.
 */
object TodayStateLogic {
    data class LiveHeaderStatus(
        val subtitle: String?,
        val showUpdating: Boolean
    )

    data class HeldSleepNeed(
        val minutes: Int?,
        val holdEmptyNeed: Boolean
    )

    data class PullRetryPlan(
        val retryStartup: Boolean,
        val preserveHeldMoment: Boolean
    )

    enum class ClockChangeAction {
        /** Ignore an ordinary tick while startup is still in flight or before the first page loaded. */
        IGNORE,
        /** Record a significant clock/zone/day change during startup and reload once startup finishes. */
        DEFER_UNTIL_STARTUP_COMPLETES,
        /** Update clock/day state after a failed start without bypassing startup with a direct read. */
        UPDATE_CLOCK_STATE_ONLY,
        /** Ordinary minute tick on a loaded page: refresh timestamps/readings keeping the held moment. */
        RELOAD_KEEPING_MOMENT,
        /** Significant clock/zone/day change on a loaded page: hold the new moment and reload. */
        HOLD_MOMENT_AND_RELOAD
    }

    /**
     * Decides how `MainActivity.onClockOrZoneChanged` reacts to a system clock/timezone broadcast
     * or minute tick (`ACTION_TIME_TICK`) given startup state (Part 3b clock race fix).
     *
     * A minute tick arriving while startup is still in flight (including between worker completion
     * and the UI callback) or after a failed start must never supersede startup or bypass startup
     * with an unconfigured `todayPage` read. Significant clock/date/zone changes during startup
     * update observed clock state and defer a reload until startup settles.
     */
    fun planClockOrZoneChange(
        startupInFlight: Boolean,
        initialPageLoaded: Boolean,
        forceRefreshMoment: Boolean,
        tzChanged: Boolean,
        dayChanged: Boolean
    ): ClockChangeAction {
        val significantChange = forceRefreshMoment || tzChanged || dayChanged
        if (startupInFlight) {
            return if (significantChange) {
                ClockChangeAction.DEFER_UNTIL_STARTUP_COMPLETES
            } else {
                ClockChangeAction.IGNORE
            }
        }
        if (!initialPageLoaded) {
            return if (significantChange) {
                ClockChangeAction.UPDATE_CLOCK_STATE_ONLY
            } else {
                ClockChangeAction.IGNORE
            }
        }
        return if (significantChange) {
            ClockChangeAction.HOLD_MOMENT_AND_RELOAD
        } else {
            ClockChangeAction.RELOAD_KEEPING_MOMENT
        }
    }

    /**
     * Decides whether pull-to-refresh retries startup (Round 3 Point 1).
     * Sync initialization and initial page availability are tracked separately so a half-failed
     * startup (readable history on Today, failed sync host init) still retries sync init on pull
     * while preserving the held moment when a readable page is already on screen.
     */
    fun planPullToRefresh(
        syncInitialized: Boolean,
        initialPageLoaded: Boolean
    ): PullRetryPlan = PullRetryPlan(
        retryStartup = !syncInitialized || !initialPageLoaded,
        preserveHeldMoment = initialPageLoaded
    )

    /**
     * Resolves the starting day for `moveDay(delta)`. `requestedDayIso == null` means Today was
     * asked for (even while Today is still loading over an earlier day), so swiping back steps
     * from `todayIso` rather than skipping a day from the stale `selectedIso` (Point 1).
     */
    fun resolveSwipeAnchorIso(
        requestedDayIso: String?,
        todayIso: String,
        selectedIso: String,
        availableDayIsos: List<String>
    ): String {
        if (requestedDayIso != null) return requestedDayIso
        return if (availableDayIsos.contains(todayIso)) todayIso else selectedIso
    }

    /**
     * Resolves Today's header subtitle and spinner from live `SyncStatus` without triggering a
     * database read for each sync stage tick (Point 3, mirroring `TodayView.swift:372-377`).
     * When live status has just turned idle while an earlier in-sync snapshot (`snapshot.showUpdating`)
     * is still on screen, avoid showing a stale in-sync stage string like "Connecting…" without a spinner.
     */
    fun resolveLiveHeaderStatus(
        snapshot: TodayPageSnapshot,
        liveSyncStatus: SyncStatus?
    ): LiveHeaderStatus {
        val liveSyncing = liveSyncStatus?.isSyncing == true
        val showUpdating = snapshot.isToday && (liveSyncing || (liveSyncStatus == null && snapshot.showUpdating))
        val stage = liveSyncStatus?.syncStageLabel?.takeIf { it.isNotBlank() }
        val subtitle = if (snapshot.isToday && liveSyncing && stage != null) {
            if (snapshot.barTitle == snapshot.selectedLongDay) stage else "${snapshot.selectedLongDay} · $stage"
        } else if (snapshot.isToday && liveSyncStatus != null && !liveSyncing && snapshot.showUpdating) {
            if (snapshot.barTitle == snapshot.selectedLongDay) null else snapshot.selectedLongDay
        } else {
            snapshot.headerSubtitle
        }
        return LiveHeaderStatus(subtitle = subtitle, showUpdating = showUpdating)
    }

    /**
     * Returns true when a persisted toggle returned the opposite open state from the user's latest
     * intent (e.g., an earlier disk write failed so a subsequent toggle flipped to the wrong side).
     */
    fun needsFoldReconciliation(diskOpen: Boolean, desiredOpen: Boolean): Boolean =
        diskOpen != desiredOpen

    /**
     * Retains a readable Today page on screen with a visible stale-data warning when a subsequent
     * read fails with `cannot_open_data` instead of wiping out the previously readable page.
     */
    fun shouldRetainReadablePageOnReadError(
        existing: TodayPageSnapshot?,
        incoming: TodayPageSnapshot
    ): Boolean =
        existing != null &&
            existing.emptyState == null &&
            incoming.emptyState == "cannot_open_data"

    /**
     * Resolves the live "Yours" line for an open metric explainer sheet strictly by source +
     * metric id so Sleep's overnight HR sheet never falls back to Vitals' resting HR summary or
     * stale remembered text after rotation or sync.
     */
    fun resolveExplainerCurrent(
        snapshot: TodayPageSnapshot,
        source: String?,
        explainerId: String
    ): String? = when (source) {
        "hero_score" -> snapshot.hero?.scores?.firstOrNull { it.explainerId == explainerId }?.explainerCurrent
        "hero_vital" -> snapshot.hero?.vitalsStrip?.firstOrNull { it.explainerId == explainerId }?.spoken
        "last_night_stages" -> null
        "last_night_hr" -> if (explainerId == snapshot.lastNight?.overnightHR?.explainerId) {
            snapshot.lastNight.overnightHR.valueText
        } else {
            null
        }
        "vitals" -> snapshot.vitals?.rows?.firstOrNull { it.explainerId == explainerId }?.spoken
        "activity", "through_the_day" -> null
        else -> snapshot.hero?.scores?.firstOrNull { it.explainerId == explainerId }?.explainerCurrent
            ?: snapshot.vitals?.rows?.firstOrNull { it.explainerId == explainerId }?.spoken
    }

    /**
     * Decides whether a loaded Today snapshot may capture `heldNeedDayIso`/`heldNeedMinutes`.
     * When `preserveClockSelection` is true (a midnight/zone/clock change landed while startup was
     * in flight), the stale startup snapshot must NOT repopulate held sleep need for the old day
     * before the deferred new-day reload runs (Round 1 Small S5).
     */
    fun shouldCaptureHeldNeed(
        preserveClockSelection: Boolean,
        emptyState: String?,
        heldNeedDayIso: String?,
        snapTodayIso: String
    ): Boolean = !preserveClockSelection && emptyState == null && heldNeedDayIso != snapTodayIso

    /**
     * Encodes the held sleep need for Swift, preserving an explicitly held "none" (`null`) on the
     * held day so the first sleep need arriving in a sync cannot shift the moment (Point 4).
     */
    fun resolveHeldNeed(
        heldNeedDayIso: String?,
        heldNeedMinutes: Int?,
        currentTodayIso: String
    ): HeldSleepNeed {
        if (heldNeedDayIso != currentTodayIso) {
            return HeldSleepNeed(minutes = null, holdEmptyNeed = false)
        }
        return if (heldNeedMinutes != null) {
            HeldSleepNeed(minutes = heldNeedMinutes, holdEmptyNeed = false)
        } else {
            HeldSleepNeed(minutes = null, holdEmptyNeed = true)
        }
    }

    /**
     * Whenever the calendar date changes (midnight or time-zone shift to a different calendar day),
     * return to the new Today — even if an earlier day or a day that was once Today was open
     * (Point 9 & Addition F, matching `DashboardModel.swift:54-57`).
     */
    fun shouldResetSelectionForNewDay(
        lastObservedDayIso: String,
        wallTodayIso: String
    ): Boolean = lastObservedDayIso.isNotEmpty() && wallTodayIso != lastObservedDayIso

    /**
     * Normalizes `requestedDayIso` after a Today snapshot lands so viewing Today is ALWAYS stored
     * as `null` (never pinned to a fixed date string that happened to match Today, Addition F).
     */
    fun normalizeRequestedDayAfterLoad(
        requestedDayIso: String?,
        snapTodayIso: String,
        snapSelectedIso: String
    ): String? {
        if (snapSelectedIso == snapTodayIso) return null
        if (requestedDayIso != null && snapSelectedIso != requestedDayIso) return snapSelectedIso
        return requestedDayIso
    }

    /**
     * Resolves Trends' header subtitle and spinner from live `SyncStatus` without triggering extra
     * DB reads on each sync stage tick (mirrors `TrendsScreen.swift:37-47`).
     */
    fun resolveTrendsLiveHeaderStatus(
        snapshot: TrendsPageSnapshot?,
        rangeDays: Int,
        liveSyncStatus: SyncStatus?
    ): LiveHeaderStatus {
        val liveSyncing = liveSyncStatus?.isSyncing == true
        val stage = liveSyncStatus?.syncStageLabel?.takeIf { it.isNotBlank() }
        if (snapshot == null || !snapshot.hasData) {
            return LiveHeaderStatus(
                subtitle = if (liveSyncing) "Your ring is syncing…" else snapshot?.headerSubtitle,
                showUpdating = liveSyncing || (liveSyncStatus == null && snapshot?.showUpdating == true)
            )
        }
        val subtitle = if (liveSyncing && stage != null) {
            stage
        } else if (liveSyncStatus != null && !liveSyncing && snapshot.showUpdating) {
            if (rangeDays == 7) "The last 7 days with data" else "The last 30 days with data"
        } else {
            snapshot.headerSubtitle
        }
        return LiveHeaderStatus(
            subtitle = subtitle,
            showUpdating = liveSyncing || (liveSyncStatus == null && snapshot.showUpdating)
        )
    }

    /**
     * Retains a readable Trends page on screen when a subsequent read fails with
     * `cannot_open_data` ONLY when its range and calendar day match the request (Leftover #6).
     */
    fun shouldRetainReadableTrendsOnReadError(
        existing: TrendsPageSnapshot?,
        incoming: TrendsPageSnapshot
    ): Boolean =
        existing != null &&
            existing.emptyState == null &&
            existing.hasData &&
            incoming.emptyState == "cannot_open_data" &&
            existing.rangeDays == incoming.rangeDays &&
            existing.todayIso == incoming.todayIso

    /**
     * Keeps a readable Trends page on screen when a concurrent sync causes `StoreError.busy`
     * (`emptyState == "first_sync_running"`) ONLY when its range and calendar day match the
     * request (Round 2 Small #3, tightened in Round 3 Small #3).
     */
    fun shouldRetainReadableTrendsOnBusy(
        existing: TrendsPageSnapshot?,
        incoming: TrendsPageSnapshot
    ): Boolean =
        existing != null &&
            existing.emptyState == null &&
            existing.hasData &&
            incoming.emptyState == "first_sync_running" &&
            existing.rangeDays == incoming.rangeDays &&
            existing.todayIso == incoming.todayIso

    /**
     * Picks the battery header for Ring from the newest Today/Trends/Ring result: uses
     * `lastGoodBattery` first (so newer Trends beats older Today and transient busy/failed reads
     * never hide good battery readings), merges the freshest `lastSyncedText` (including
     * `latestLastSyncedText` captured even when Today and Trends are both retained on busy/error,
     * Leftover #7), and when `lastGoodBattery` is cleared by a genuine empty answer (`latestBattery`
     * with `hasReadings == false`), returns that empty answer so an older page cannot resurrect
     * stale battery readings (Round 2 Small #2, Round 3 Small #2, Leftover #7).
     */
    fun resolveRingBattery(
        lastGoodBattery: RingBatteryInfo?,
        latestBattery: RingBatteryInfo?,
        todayBattery: RingBatteryInfo?,
        trendsBattery: RingBatteryInfo?,
        latestLastSyncedText: String? = null
    ): RingBatteryInfo? {
        val freshestLastSynced = latestLastSyncedText
            ?: latestBattery?.lastSyncedText
            ?: todayBattery?.lastSyncedText
            ?: trendsBattery?.lastSyncedText
        if (lastGoodBattery != null && lastGoodBattery.hasReadings) {
            return if (freshestLastSynced != null && freshestLastSynced != lastGoodBattery.lastSyncedText) {
                lastGoodBattery.copy(lastSyncedText = freshestLastSynced)
            } else {
                lastGoodBattery
            }
        }
        if (latestBattery != null) {
            return if (freshestLastSynced != null && freshestLastSynced != latestBattery.lastSyncedText) {
                latestBattery.copy(lastSyncedText = freshestLastSynced)
            } else {
                latestBattery
            }
        }
        val fallback = todayBattery ?: trendsBattery
        return if (fallback != null && freshestLastSynced != null && freshestLastSynced != fallback.lastSyncedText) {
            fallback.copy(lastSyncedText = freshestLastSynced)
        } else {
            fallback
        }
    }

    /**
     * Updates `lastGoodRingBattery` when a Today, Trends, or Ring battery snapshot arrives:
     * - Transient/error snapshots (`first_sync_running`, `cannot_open_data`, `newer_version`) or
     *   non-database fallbacks (`fromDatabase == false`, Leftover #8) NEVER replace an existing
     *   database-backed `currentLastGood` (preserving Drain and Time left), only populating if
     *   `currentLastGood` is still null and `incomingBattery` has readings.
     * - Database-backed snapshots with `hasReadings == true` become the new last good battery.
     * - Genuine non-error database-backed snapshots with no battery readings clear `lastGoodBattery`.
     */
    fun updateLastGoodRingBattery(
        currentLastGood: RingBatteryInfo?,
        incomingEmptyState: String?,
        incomingBattery: RingBatteryInfo?
    ): RingBatteryInfo? {
        val isTransientOrError = incomingEmptyState == "first_sync_running" ||
            incomingEmptyState == "cannot_open_data" ||
            incomingEmptyState == "newer_version" ||
            (incomingBattery != null && !incomingBattery.fromDatabase)
        if (isTransientOrError) {
            return currentLastGood ?: incomingBattery?.takeIf { it.hasReadings }
        }
        if (incomingBattery?.hasReadings == true) return incomingBattery
        return null
    }

    /**
     * Decides whether a clock/zone/day broadcast or tick should refresh Trends or Ring even when
     * Today's first read failed (`initialPageLoaded == false`, Leftover #5). Never bypasses Today's
     * failed-start guard; only refreshes already-open or visible Trends / Ring surfaces.
     */
    fun shouldRefreshTrendsOnClockWhenTodayUnloaded(
        startupInFlight: Boolean,
        initialPageLoaded: Boolean,
        onTrendsOrHasSnapshot: Boolean
    ): Boolean = !startupInFlight && !initialPageLoaded && onTrendsOrHasSnapshot

    fun shouldRefreshRingOnClockWhenTodayUnloaded(
        startupInFlight: Boolean,
        initialPageLoaded: Boolean,
        onRingOrHasSyncOrBattery: Boolean
    ): Boolean = !startupInFlight && !initialPageLoaded && onRingOrHasSyncOrBattery

    /**
     * Decides whether a `SyncStatus` change should trigger a Trends reload (Round 2 Small #4).
     * Even when Today's first read failed (`initialPageLoaded == false`), a sync that updates or
     * finishes still reloads Trends once startup is not in flight and Trends is visible or loaded.
     */
    fun shouldReloadTrendsOnSyncStatus(
        reloadOnGenerationChange: Boolean,
        startupInFlight: Boolean,
        onTrendsOrHasSnapshot: Boolean,
        trendsSyncChanged: Boolean
    ): Boolean =
        reloadOnGenerationChange &&
            !startupInFlight &&
            onTrendsOrHasSnapshot &&
            trendsSyncChanged
}
