package local.example.raavu.engine

import android.content.Context
import java.io.File

data class LaunchDatabase(
    val path: String,
    val dayIso: String,
    val isSample: Boolean
)

/**
 * Release database wiring: no sample data generator or made-up fixtures exist in release builds.
 */
object SampleDataSupport {
    fun prepareLaunchDatabase(
        context: Context,
        client: NativeEngineClient
    ): EngineResult<LaunchDatabase> {
        val dbFile = File(context.filesDir, "ring.db")
        return EngineResult.Success(
            LaunchDatabase(
                path = dbFile.absolutePath,
                dayIso = "",
                isSample = false
            )
        )
    }
}
