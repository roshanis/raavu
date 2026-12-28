package local.example.raavu.engine

import android.content.Context
import java.io.File

data class LaunchDatabase(
    val path: String,
    val dayIso: String,
    val isSample: Boolean,
    val sampleClockUnixSeconds: Long? = null
)

/**
 * Release builds run real radio sync only (no simulated rings or debug test hooks).
 */
object SyncModeSupport {
    const val IS_TEST_MODE_AVAILABLE = false
    const val TEST_MODE_LABEL = ""

    fun setTestMode(
        client: NativeEngineClient,
        @Suppress("UNUSED_PARAMETER") enabled: Boolean,
        @Suppress("UNUSED_PARAMETER") fastPace: Boolean = false
    ): EngineResult<SyncStatus> = client.syncStatus()

    fun resetTestMode(client: NativeEngineClient): EngineResult<SyncStatus> =
        client.syncStatus()
}

/**
 * Release database wiring: no sample data generator or made-up fixtures exist in release builds.
 */
object SampleDataSupport {
    fun prepareLaunchDatabase(
        context: Context,
        @Suppress("UNUSED_PARAMETER") client: NativeEngineClient
    ): EngineResult<LaunchDatabase> {
        val dbFile = syncDatabaseFile(context)
        return EngineResult.Success(
            LaunchDatabase(
                path = dbFile.absolutePath,
                dayIso = "",
                isSample = false
            )
        )
    }

    fun syncDatabaseFile(context: Context): File =
        File(context.filesDir, "ring.db")
}
