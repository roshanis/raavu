package local.example.raavu.ble

import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import local.example.raavu.MainActivity
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.LoggingPrefsInfo
import local.example.raavu.engine.SyncStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class RaavuSyncHostTest {
    private fun status(
        revision: Long,
        isSyncing: Boolean,
        problemCode: String? = null
    ) = SyncStatus(
        revision = revision,
        hasRing = true,
        ringName = "R09 synthetic",
        pairedToThisPhone = false,
        isFinding = false,
        connectingToName = null,
        connectingMessage = null,
        isSyncing = isSyncing,
        syncFraction = if (isSyncing) 0.1 else null,
        syncStageLabel = if (isSyncing) "Connecting…" else null,
        syncProblemCode = problemCode,
        syncProblemText = if (problemCode == "bluetoothOff") "Bluetooth is off." else null,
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
        loggingIsOn = null,
        loggingPrefs = LoggingPrefsInfo(30, true, true),
        hasData = false,
        dataGeneration = 0,
        pretendRingEnabled = false
    )

    @Test
    fun bluetoothReceiverUsesReceiverExportedOnAndroid13PlusAndExactActions() {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {}
        }

        // API 33 (Android 13) and API 36 (Android 16) MUST pass Context.RECEIVER_EXPORTED so
        // broadcasts from the Bluetooth system app UID are actually delivered.
        for (sdkInt in listOf(33, 34, 36)) {
            var recordedActions: List<String>? = null
            var recordedFlags: Int? = null
            RaavuSyncHost.registerBluetoothReceiver(
                context = null,
                receiver = receiver,
                sdkInt = sdkInt
            ) { _, actions, flags ->
                recordedActions = actions
                recordedFlags = flags
            }
            assertEquals(
                listOf(BluetoothAdapter.ACTION_STATE_CHANGED, BluetoothDevice.ACTION_BOND_STATE_CHANGED),
                recordedActions
            )
            assertEquals(
                "API $sdkInt must register Bluetooth receiver with Context.RECEIVER_EXPORTED",
                Context.RECEIVER_EXPORTED,
                recordedFlags
            )
        }

        // API 31-32 uses the pre-API-33 registration without export flags.
        var api31Flags: Int? = -1
        RaavuSyncHost.registerBluetoothReceiver(
            context = null,
            receiver = receiver,
            sdkInt = 31
        ) { _, _, flags ->
            api31Flags = flags
        }
        assertNull(api31Flags)
    }

    @Test
    fun outOfOrderOlderSnapshotIsDroppedByHostAndMainActivityRevisionGuard() {
        RaavuSyncHost.clearCachedStatusForTest()
        val received = mutableListOf<SyncStatus>()
        val listener: (SyncStatus) -> Unit = { received.add(it) }
        RaavuSyncHost.addListener(listener)
        try {
            val newerDone = status(revision = 12L, isSyncing = false, problemCode = "bluetoothOff")
            val staleBusy = status(revision = 11L, isSyncing = true, problemCode = null)
            val duplicateDone = status(revision = 12L, isSyncing = false, problemCode = "bluetoothOff")
            val nextStart = status(revision = 13L, isSyncing = true, problemCode = null)

            assertTrue("Newer completed snapshot should publish", RaavuSyncHost.publish(newerDone))
            assertFalse("Stale older busy snapshot MUST be dropped", RaavuSyncHost.publish(staleBusy))
            assertFalse("Duplicate revision MUST be dropped", RaavuSyncHost.publish(duplicateDone))

            assertEquals(12L, RaavuSyncHost.latestStatus?.revision)
            assertFalse("latestStatus must stay idle, not stuck syncing", RaavuSyncHost.latestStatus!!.isSyncing)
            assertEquals("bluetoothOff", RaavuSyncHost.latestStatus?.syncProblemCode)
            assertEquals(listOf(newerDone), received)

            // Next higher revision publishes cleanly.
            assertTrue(RaavuSyncHost.publish(nextStart))
            assertEquals(13L, RaavuSyncHost.latestStatus?.revision)
            assertEquals(listOf(newerDone, nextStart), received)

            // MainActivity revision guard enforces the same strict ordering.
            assertTrue(MainActivity.shouldApplyStatus(lastRenderedRevision = -1L, incomingRevision = 12L))
            assertFalse(MainActivity.shouldApplyStatus(lastRenderedRevision = 12L, incomingRevision = 11L))
            assertFalse(MainActivity.shouldApplyStatus(lastRenderedRevision = 12L, incomingRevision = 12L))
            assertTrue(MainActivity.shouldApplyStatus(lastRenderedRevision = 12L, incomingRevision = 13L))
        } finally {
            RaavuSyncHost.removeListener(listener)
            RaavuSyncHost.clearCachedStatusForTest()
        }
    }

    @Test
    fun supersededConfigureResultNeverOverwritesOrClearsNewerConfigurationStatus() {
        // Point 10 / Leftover #1: Configuration A starts (genA), configuration B starts and finishes
        // (genB, revision 1, no ring), then slow configuration A returns late with BOTH a higher
        // revision success AND a failure. Neither may replace or clear B, even when contended!
        RaavuSyncHost.resetHostForTest()
        val received = mutableListOf<SyncStatus>()
        val listener: (SyncStatus) -> Unit = { received.add(it) }
        RaavuSyncHost.addListener(listener)
        try {
            val genA = RaavuSyncHost.nextConfigGenerationForTest("/tmp/db-a")
            val genB = RaavuSyncHost.nextConfigGenerationForTest("/tmp/db-b")
            val statusB = status(revision = 1L, isSyncing = false).copy(hasRing = false, ringName = null)
            val statusA = status(revision = 3L, isSyncing = false).copy(hasRing = true, ringName = "R09 stale-A")

            val resB = RaavuSyncHost.applyConfigureResult(genB, EngineResult.Success(statusB), "true|en-US|America/Chicago")
            assertTrue(resB is EngineResult.Success && resB.data == statusB)
            assertEquals(statusB, RaavuSyncHost.latestStatus)

            // Late success from stale A (higher revision 3 > 1) must NOT overwrite B.
            val resASuccess = RaavuSyncHost.applyConfigureResult(genA, EngineResult.Success(statusA), "true|en-US|America/Chicago")
            assertTrue("Superseded config A success must not overwrite B", resASuccess is EngineResult.Success && resASuccess.data == statusB)
            assertEquals("Host latestStatus must remain configuration B", statusB, RaavuSyncHost.latestStatus)

            // Late failure from stale A must NOT clear B either!
            val resAFail = RaavuSyncHost.applyConfigureResult(genA, EngineResult.Failure(EngineError("stale", "stale")))
            assertTrue("Superseded config A failure must not clear B", resAFail is EngineResult.Success && resAFail.data == statusB)
            assertEquals("Host latestStatus must still be configuration B", statusB, RaavuSyncHost.latestStatus)
            assertEquals(listOf(statusB), received)

            // Concurrent contention check: holding statusLock while B commits still prevents A from clearing B.
            val startLatch = CountDownLatch(1)
            val doneLatch = CountDownLatch(2)
            val tA = Thread {
                startLatch.await(2, TimeUnit.SECONDS)
                RaavuSyncHost.applyConfigureResult(genA, EngineResult.Failure(EngineError("race", "race")))
                doneLatch.countDown()
            }
            val tB = Thread {
                startLatch.await(2, TimeUnit.SECONDS)
                val genC = RaavuSyncHost.nextConfigGenerationForTest("/tmp/db-c")
                val statusC = status(revision = 2L, isSyncing = false).copy(ringName = "R09 fresh-C")
                RaavuSyncHost.applyConfigureResult(genC, EngineResult.Success(statusC), "false|en-US|America/Chicago")
                doneLatch.countDown()
            }
            tA.start()
            tB.start()
            startLatch.countDown()
            assertTrue(doneLatch.await(5, TimeUnit.SECONDS))
            assertEquals("R09 fresh-C", RaavuSyncHost.latestStatus?.ringName)
        } finally {
            RaavuSyncHost.removeListener(listener)
            RaavuSyncHost.resetHostForTest()
        }
    }

    @Test
    fun formatChangeWhileClosedRefreshesCachedSyncStatusInsteadOfReturningStale24HourForm() {
        // Point 11 / Leftover #9: When the phone switches between 24-hour and 12-hour time while
        // the app is closed, resolveCachedOrRefresh MUST call refresh instead of returning cached 24h status.
        RaavuSyncHost.resetHostForTest()
        try {
            val dbPath = "/tmp/format-change.db"
            val gen = RaavuSyncHost.nextConfigGenerationForTest(dbPath)
            val status24h = status(revision = 10L, isSyncing = false).copy(lastSyncedText = "Synced 21:05")
            val status12h = status(revision = 11L, isSyncing = false).copy(lastSyncedText = "Synced 9:05 PM")

            val init = RaavuSyncHost.applyConfigureResult(gen, EngineResult.Success(status24h), "true|en-US|America/Chicago")
            assertTrue(init is EngineResult.Success)

            // Same format key -> returns cached without calling refresh.
            var refreshCalls = 0
            val sameFormat = RaavuSyncHost.resolveCachedOrRefresh(dbPath, "true|en-US|America/Chicago") {
                refreshCalls += 1
                EngineResult.Success(status12h)
            }
            assertEquals(0, refreshCalls)
            assertEquals("Synced 21:05", (sameFormat as EngineResult.Success).data.lastSyncedText)

            // Round 2 Point 8: When the format changed while closed, registering a listener with
            // the new expected format key MUST NOT replay the stale 24-hour status before refresh!
            val listenerReceived = mutableListOf<SyncStatus>()
            val formatListener: (SyncStatus) -> Unit = { listenerReceived.add(it) }
            RaavuSyncHost.addListener(formatListener, expectedFormatKey = "false|en-US|America/Chicago")
            try {
                assertTrue(
                    "addListener must NOT hand out stale 24-hour cached status when format changed",
                    listenerReceived.isEmpty()
                )

                // Switched to 12-hour clock -> MUST invoke refresh and publish the fresh 12-hour status!
                val changedFormat = RaavuSyncHost.resolveCachedOrRefresh(dbPath, "false|en-US|America/Chicago") {
                    refreshCalls += 1
                    EngineResult.Success(status12h)
                }
                assertEquals(1, refreshCalls)
                assertEquals("Synced 9:05 PM", (changedFormat as EngineResult.Success).data.lastSyncedText)
                assertEquals("Synced 9:05 PM", RaavuSyncHost.latestStatus?.lastSyncedText)
                assertEquals(listOf("Synced 9:05 PM"), listenerReceived.map { it.lastSyncedText })
            } finally {
                RaavuSyncHost.removeListener(formatListener)
            }
        } finally {
            RaavuSyncHost.resetHostForTest()
        }
    }
}
