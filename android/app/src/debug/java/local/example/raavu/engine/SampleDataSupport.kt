package local.example.raavu.engine

import android.content.Context
import java.io.File
import java.util.Calendar
import java.util.TimeZone

data class LaunchDatabase(
    val path: String,
    val dayIso: String,
    val isSample: Boolean,
    val sampleClockUnixSeconds: Long? = null
)

/**
 * Debug-only step hook for multi-process Delete All restart tests. Excluded from Release builds.
 */
interface DebugDeleteStepHook {
    fun onStep(stepName: String)
}

/**
 * Debug-only JNI declarations for sample database seeding, the Android runtime probe, and
 * pretend ring testing. Excluded from release builds via both the `debug` source set and
 * `#if DEBUG` in Swift.
 */
object DebugNativeEngine {
    external fun nativeProbeRuntime(storageDir: String): String?
    external fun nativeSeedSampleDatabase(dbPath: String, dayIso: String): String?
    external fun nativeSetPretendRingMode(enabled: Boolean, fastPace: Boolean): String?
    external fun nativeResetPretendRing(): String?
    external fun nativeSetDeleteAllStepHook(hook: DebugDeleteStepHook?)
    external fun nativeResetDeleteAllForTests()
}

fun NativeEngineClient.probeRuntime(storageDir: String): EngineResult<RuntimeProbe> = callNative(
    invoke = { DebugNativeEngine.nativeProbeRuntime(storageDir) },
    parse = EngineJsonParser::parseRuntimeProbe
)

fun NativeEngineClient.seedSampleDatabase(dbPath: String, dayIso: String): EngineResult<SampleSeedResult> = callNative(
    invoke = { DebugNativeEngine.nativeSeedSampleDatabase(dbPath, dayIso) },
    parse = EngineJsonParser::parseSampleSeed
)

fun NativeEngineClient.setPretendRingMode(
    enabled: Boolean,
    fastPace: Boolean = false
): EngineResult<SyncStatus> = callNative(
    invoke = { DebugNativeEngine.nativeSetPretendRingMode(enabled, fastPace) },
    parse = EngineJsonParser::parseSyncStatus
)

fun NativeEngineClient.resetPretendRing(): EngineResult<SyncStatus> = callNative(
    invoke = { DebugNativeEngine.nativeResetPretendRing() },
    parse = EngineJsonParser::parseSyncStatus
)

/**
 * Debug-only pretend ring wiring (excluded from release builds via `src/debug/` and `#if DEBUG`).
 */
object SyncModeSupport {
    const val IS_TEST_MODE_AVAILABLE = true
    const val TEST_MODE_LABEL = "Use pretend ring"

    fun setTestMode(
        client: NativeEngineClient,
        enabled: Boolean,
        fastPace: Boolean = false
    ): EngineResult<SyncStatus> = client.setPretendRingMode(enabled, fastPace)

    fun resetTestMode(client: NativeEngineClient): EngineResult<SyncStatus> =
        client.resetPretendRing()
}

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
            is EngineResult.Success -> {
                val cal = Calendar.getInstance(TimeZone.getTimeZone(TodayTestOverrides.currentTimeZoneId())).apply {
                    set(2026, Calendar.NOVEMBER, 16, 8, 30, 0)
                    set(Calendar.MILLISECOND, 0)
                }
                EngineResult.Success(
                    LaunchDatabase(
                        path = dbFile.absolutePath,
                        dayIso = seeded.data.day,
                        isSample = true,
                        sampleClockUnixSeconds = cal.timeInMillis / 1000L
                    )
                )
            }
            is EngineResult.Failure -> seeded
        }
    }

    fun syncDatabaseFile(context: Context): File =
        File(context.filesDir, "ring-debug.db")
}
