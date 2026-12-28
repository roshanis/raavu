package local.example.raavu.ui

import local.example.raavu.engine.TodayPageSnapshot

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
