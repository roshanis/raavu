package local.example.raavu.ble

import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import local.example.raavu.MainActivity
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.LoggingPrefsInfo
import local.example.raavu.engine.SyncStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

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
    fun supersededConfigureResultNeverOverwritesNewerConfigurationStatus() {
        // Leftover #1: Configuration A starts (genA), configuration B starts and finishes (genB,
        // revision 1, no ring), then slow configuration A returns late with a higher Swift revision
        // (revision 3, ring saved). Host must drop A's result and keep B active!
        RaavuSyncHost.clearCachedStatusForTest()
        val received = mutableListOf<SyncStatus>()
        val listener: (SyncStatus) -> Unit = { received.add(it) }
        RaavuSyncHost.addListener(listener)
        try {
            val genA = RaavuSyncHost.nextConfigGenerationForTest()
            val genB = RaavuSyncHost.nextConfigGenerationForTest()
            val statusB = status(revision = 1L, isSyncing = false).copy(hasRing = false, ringName = null)
            val statusA = status(revision = 3L, isSyncing = false).copy(hasRing = true, ringName = "R09 stale-A")

            val resB = RaavuSyncHost.applyConfigureResult(genB, EngineResult.Success(statusB))
            assertTrue(resB is EngineResult.Success && resB.data == statusB)
            assertEquals(statusB, RaavuSyncHost.latestStatus)

            val resA = RaavuSyncHost.applyConfigureResult(genA, EngineResult.Success(statusA))
            assertTrue("Superseded config A must not overwrite B", resA is EngineResult.Success && resA.data == statusB)
            assertEquals("Host latestStatus must remain configuration B", statusB, RaavuSyncHost.latestStatus)
            assertEquals(listOf(statusB), received)
        } finally {
            RaavuSyncHost.removeListener(listener)
            RaavuSyncHost.clearCachedStatusForTest()
        }
    }
}
