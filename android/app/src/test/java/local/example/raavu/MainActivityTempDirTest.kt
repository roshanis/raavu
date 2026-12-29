package local.example.raavu

import local.example.raavu.engine.DayScores
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.LoggingPrefsInfo
import local.example.raavu.engine.SyncStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MainActivityTempDirTest {
    @Test
    fun showsErrorAndSkipsLoadingScoresWhenTempDirConfigurationFails() {
        var loadedScores = false
        val expectedError = EngineError("temp_dir_failed", "Cache directory does not exist.")
        val result = MainActivity.loadScoresAfterConfiguringTempDir(
            configureTempDir = { expectedError },
            loadScores = {
                loadedScores = true
                EngineResult.Success(
                    DayScores(
                        day = "2026-11-16",
                        hasData = true,
                        sleep = 97,
                        readiness = 99,
                        activity = 92,
                        sleepInsight = "",
                        readinessInsight = "",
                        activityInsight = "",
                        calibrating = false,
                        nights = 14,
                        sqliteVersion = "3.55.0"
                    )
                )
            }
        )
        assertFalse("loadScores must not run when configureTempDir fails", loadedScores)
        assertEquals(EngineResult.Failure(expectedError), result)
    }

    @Test
    fun loadsScoresWhenTempDirConfigurationSucceeds() {
        val sample = DayScores(
            day = "2026-11-16",
            hasData = true,
            sleep = 97,
            readiness = 99,
            activity = 92,
            sleepInsight = "ok",
            readinessInsight = "ok",
            activityInsight = "ok",
            calibrating = false,
            nights = 14,
            sqliteVersion = "3.55.0"
        )
        var loadedScores = false
        val result = MainActivity.loadScoresAfterConfiguringTempDir(
            configureTempDir = { null },
            loadScores = {
                loadedScores = true
                EngineResult.Success(sample)
            }
        )
        assertTrue(loadedScores)
        assertEquals(EngineResult.Success(sample), result)
    }

    @Test
    fun formatsSyncInitializationFailureAndGuardsOlderRevisions() {
        val err = EngineError("state_store_error", "State store could not be decoded.")
        val text = MainActivity.formatSyncInitError(err)
        assertFalse("Plain Ring startup error must not expose raw code", text.contains("state_store_error"))
        assertFalse("Plain Ring startup error must not expose raw exception text", text.contains("could not be decoded"))
        assertTrue(text.contains("Pull down to try again."))
        assertFalse("Ring startup error must not restrict pull-to-refresh to Today", text.contains("Pull down on Today"))

        val newer = MainActivity.formatSyncInitError(EngineError("newer_format", "schema 99"))
        assertTrue(newer.contains("newer version of Raavu"))
        assertFalse(newer.contains("newer_format"))

        val storage = MainActivity.formatSyncInitError(EngineError("storage_unwritable", "EACCES"))
        assertTrue(storage.contains("storage folder"))
        assertTrue(storage.contains("Pull down to try again."))
        assertFalse(storage.contains("Pull down on Today"))
        assertFalse(storage.contains("EACCES"))

        assertEquals(MainActivity.PendingAction.SEARCH, MainActivity.parsePendingPermissionAction("SEARCH"))
        assertEquals(MainActivity.PendingAction.SYNC, MainActivity.parsePendingPermissionAction("SYNC"))
        assertEquals(MainActivity.PendingAction.TURN_ON_LOGGING, MainActivity.parsePendingPermissionAction("TURN_ON_LOGGING"))
        assertEquals(MainActivity.PendingAction.NONE, MainActivity.parsePendingPermissionAction("UNKNOWN"))
        assertEquals(MainActivity.PendingAction.NONE, MainActivity.parsePendingPermissionAction(null))

        assertTrue(MainActivity.shouldApplyStatus(-1L, 1L))
        assertFalse(MainActivity.shouldApplyStatus(5L, 4L))
        assertFalse(MainActivity.shouldApplyStatus(5L, 5L))
        assertTrue(MainActivity.shouldApplyStatus(5L, 6L))

        val confirmingStatus = SyncStatus(
            revision = 5L,
            hasRing = true,
            ringName = "R09 A",
            pairedToThisPhone = false,
            isFinding = false,
            connectingToName = null,
            connectingMessage = null,
            isSyncing = false,
            syncFraction = null,
            syncStageLabel = null,
            syncProblemCode = null,
            syncProblemText = null,
            searched = true,
            nothingFoundText = null,
            tapYourRingText = "Tap your ring",
            candidates = emptyList(),
            confirmingPeripheralId = "11111111-1111-1111-1111-111111111111",
            confirmTitle = "Use another ring?",
            confirmMessage = "Switch rings?",
            confirmActionLabel = "Use this ring",
            choiceMessage = null,
            message = null,
            lastSync = null,
            loggingSummary = null,
            loggingIsOn = null,
            loggingPrefs = LoggingPrefsInfo(30, true, true),
            hasData = false,
            dataGeneration = 0,
            pretendRingEnabled = true
        )
        assertTrue(
            "Same-revision confirming snapshot must restore dismissed confirmation dialog on onStart",
            MainActivity.shouldRestoreConfirmationDialog(confirmingStatus, lastRenderedRevision = 5L, isDialogShowing = false)
        )
        assertFalse(
            MainActivity.shouldRestoreConfirmationDialog(confirmingStatus, lastRenderedRevision = 5L, isDialogShowing = true)
        )
        assertFalse(
            MainActivity.shouldRestoreConfirmationDialog(confirmingStatus, lastRenderedRevision = 4L, isDialogShowing = false)
        )
        assertFalse(
            MainActivity.shouldRestoreConfirmationDialog(confirmingStatus.copy(confirmingPeripheralId = null), lastRenderedRevision = 5L, isDialogShowing = false)
        )
    }
}
