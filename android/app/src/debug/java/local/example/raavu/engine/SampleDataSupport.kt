package local.example.raavu.engine

import android.content.Context
import java.io.File

data class LaunchDatabase(
    val path: String,
    val dayIso: String,
    val isSample: Boolean
)

/**
 * Debug-only JNI declarations for sample database seeding and the Android runtime probe.
 * Excluded from release builds via both the `debug` source set and `#if DEBUG` in Swift.
 */
object DebugNativeEngine {
    external fun nativeProbeRuntime(storageDir: String): String?
    external fun nativeSeedSampleDatabase(dbPath: String, dayIso: String): String?
}

fun NativeEngineClient.probeRuntime(storageDir: String): EngineResult<RuntimeProbe> = callNative(
    invoke = { DebugNativeEngine.nativeProbeRuntime(storageDir) },
    parse = EngineJsonParser::parseRuntimeProbe
)

fun NativeEngineClient.seedSampleDatabase(dbPath: String, dayIso: String): EngineResult<SampleSeedResult> = callNative(
    invoke = { DebugNativeEngine.nativeSeedSampleDatabase(dbPath, dayIso) },
    parse = EngineJsonParser::parseSampleSeed
)

/**
 * Debug-only sample database wiring (excluded from release builds via the `debug` source set
 * and `#if DEBUG` in Swift). Seeds synthetic made-up data into `sample-raavu-part1.db`.
 */
object SampleDataSupport {
    const val DEFAULT_SAMPLE_DAY = "2026-11-16"
    const val SAMPLE_DB_NAME = "sample-raavu-part1.db"

    fun prepareLaunchDatabase(
        context: Context,
        client: NativeEngineClient
    ): EngineResult<LaunchDatabase> {
        val dbFile = File(context.filesDir, SAMPLE_DB_NAME)
        return when (val seeded = client.seedSampleDatabase(dbFile.absolutePath, DEFAULT_SAMPLE_DAY)) {
            is EngineResult.Success -> EngineResult.Success(
                LaunchDatabase(
                    path = dbFile.absolutePath,
                    dayIso = seeded.data.day,
                    isSample = true
                )
            )
            is EngineResult.Failure -> seeded
        }
    }
}
