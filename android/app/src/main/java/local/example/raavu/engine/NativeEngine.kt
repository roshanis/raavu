package local.example.raavu.engine

import android.system.ErrnoException
import android.system.Os
import java.io.File
import java.util.TimeZone

/**
 * Low-level JNI declarations bound to `libRaavuEngineJNI.so` (`android/engine/Sources/RaavuEngineJNI`).
 * Package name (`local.example.raavu.engine`) is tied to `namespace` in `build.gradle.kts` so
 * overriding `applicationId` locally never breaks JNI symbol lookup.
 */
object NativeEngine {
    @Volatile
    private var loaded: Boolean = false

    @Volatile
    private var loadError: String? = null

    @Synchronized
    fun ensureLoaded(): EngineError? {
        if (loaded) return null
        loadError?.let { return EngineError("native_load_failed", it) }
        return try {
            System.loadLibrary("RaavuEngineJNI")
            loaded = true
            null
        } catch (t: UnsatisfiedLinkError) {
            val msg = t.message ?: "Failed to load libRaavuEngineJNI.so."
            loadError = msg
            EngineError("native_load_failed", msg)
        }
    }

    /**
     * Points `TMPDIR` at the app's own cache directory so Foundation's
     * `FileManager.default.temporaryDirectory` resolves to a writable path on Android.
     */
    fun configureTempDirectory(cacheDir: File, overwrite: Boolean = false): Boolean {
        return try {
            Os.setenv("TMPDIR", cacheDir.absolutePath, overwrite)
            true
        } catch (_: ErrnoException) {
            false
        }
    }

    external fun nativeEngineInfo(): String?
    external fun nativeDayScores(dbPath: String, dayIso: String, timeZoneId: String): String?
}

/**
 * Safe typed client around [NativeEngine]. Errors return as [EngineResult.Failure] values
 * rather than throwing across the JNI boundary.
 */
class NativeEngineClient {
    fun engineInfo(): EngineResult<EngineInfo> = callNative(
        invoke = { NativeEngine.nativeEngineInfo() },
        parse = EngineJsonParser::parseEngineInfo
    )

    fun dayScores(
        dbPath: String,
        dayIso: String,
        timeZoneId: String = TimeZone.getDefault().id
    ): EngineResult<DayScores> = callNative(
        invoke = { NativeEngine.nativeDayScores(dbPath, dayIso, timeZoneId) },
        parse = EngineJsonParser::parseDayScores
    )

    internal inline fun <T> callNative(
        invoke: () -> String?,
        parse: (String) -> EngineResult<T>
    ): EngineResult<T> {
        NativeEngine.ensureLoaded()?.let { return EngineResult.Failure(it) }
        val raw = try {
            invoke()
        } catch (t: Throwable) {
            return EngineResult.Failure(
                EngineError("jni_call_failed", t.message ?: "Native bridge call failed.")
            )
        }
        if (raw == null) {
            return EngineResult.Failure(
                EngineError("null_response", "Native bridge returned null.")
            )
        }
        return parse(raw)
    }
}
