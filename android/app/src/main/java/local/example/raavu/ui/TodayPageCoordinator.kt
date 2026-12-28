package local.example.raavu.ui

import local.example.raavu.engine.TodayPageSnapshot
import java.util.concurrent.atomic.AtomicLong

/**
 * Pure monotonic ordering guard for asynchronous Today page loads.
 * Guarantees that an older background DB read can never overwrite a newer result, whether due to
 * out-of-order thread scheduling (`requestId`) or an older Swift snapshot generation.
 */
class TodayPageCoordinator {
    private val requestCounter = AtomicLong(0L)
    private var lastAppliedRequestId: Long = 0L
    private var lastAppliedGeneration: Long = -1L

    fun beginRequest(): Long = requestCounter.incrementAndGet()

    @Synchronized
    fun shouldApply(requestId: Long, snapshot: TodayPageSnapshot): Boolean {
        if (requestId < lastAppliedRequestId) return false
        if (snapshot.snapshotGeneration <= lastAppliedGeneration) return false
        lastAppliedRequestId = requestId
        lastAppliedGeneration = snapshot.snapshotGeneration
        return true
    }

    @Synchronized
    fun shouldApplyError(requestId: Long): Boolean {
        if (requestId < lastAppliedRequestId) return false
        lastAppliedRequestId = requestId
        return true
    }

    @Synchronized
    fun reset() {
        lastAppliedRequestId = 0L
        lastAppliedGeneration = -1L
    }
}
