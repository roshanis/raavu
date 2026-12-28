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
     * Returns `null` on success or an [EngineError] if the directory is invalid or `setenv` fails.
     */
    @Synchronized
    fun configureTempDirectory(cacheDir: File, overwrite: Boolean = false): EngineError? {
        val path = cacheDir.absolutePath
        if (path.isBlank() || path.indexOf('\u0000') >= 0) {
            return EngineError("temp_dir_failed", "Cache directory path is invalid.")
        }
        if (!cacheDir.isDirectory) {
            return EngineError("temp_dir_failed", "Cache directory does not exist.")
        }
        if (!overwrite && Os.getenv("TMPDIR") == path) {
            return null
        }
        return try {
            Os.setenv("TMPDIR", path, overwrite)
            val actual = Os.getenv("TMPDIR")
            if (actual != path) {
                EngineError(
                    "temp_dir_failed",
                    "TMPDIR remained set to a different path instead of the cache directory."
                )
            } else {
                null
            }
        } catch (e: ErrnoException) {
            EngineError("temp_dir_failed", e.message ?: "Failed to set TMPDIR.")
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
