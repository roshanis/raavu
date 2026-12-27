package local.example.raavu.engine

import org.json.JSONException
import org.json.JSONObject

data class EngineError(
    val code: String,
    val message: String
)

sealed class EngineResult<out T> {
    data class Success<T>(val data: T) : EngineResult<T>()
    data class Failure(val error: EngineError) : EngineResult<Nothing>()
}

data class EngineInfo(
    val engineVersion: String,
    val sqliteVersion: String,
    val sampleDataEnabled: Boolean
)

data class DayScores(
    val day: String,
    val hasData: Boolean,
    val sleep: Int?,
    val readiness: Int?,
    val activity: Int?,
    val sleepInsight: String,
    val readinessInsight: String,
    val activityInsight: String,
    val calibrating: Boolean,
    val nights: Int,
    val sqliteVersion: String
)

data class RuntimeProbe(
    val sqliteVersion: String,
    val timeZoneIdentifier: String,
    val timeZoneOffsetSeconds: Int,
    val temporaryDirectoryWritable: Boolean,
    val storageDirectoryWritable: Boolean,
    val userDefaultsRoundTrip: Boolean,
    val userDefaultsSawPriorSentinel: Boolean,
    val backgroundTaskCompleted: Boolean,
    val backgroundRanOffCallerThread: Boolean,
    val swiftConcurrencyActorCompleted: Boolean,
    val swiftConcurrencyRanOffCallerThread: Boolean
)

data class SampleSeedResult(
    val day: String,
    val daysPopulated: Int
)

/**
 * Pure JSON envelope decoder for the Swift engine bridge.
 * Contains no scoring, decoding, or wording rules — those stay exclusively in Swift.
 */
object EngineJsonParser {
    fun parseEngineInfo(rawJson: String): EngineResult<EngineInfo> = parseEnvelope(rawJson) { data ->
        EngineInfo(
            engineVersion = data.getString("engineVersion"),
            sqliteVersion = data.getString("sqliteVersion"),
            sampleDataEnabled = data.getBoolean("sampleDataEnabled")
        )
    }

    fun parseDayScores(rawJson: String): EngineResult<DayScores> = parseEnvelope(rawJson) { data ->
        DayScores(
            day = data.getString("day"),
            hasData = data.getBoolean("hasData"),
            sleep = optionalInt(data, "sleep"),
            readiness = optionalInt(data, "readiness"),
            activity = optionalInt(data, "activity"),
            sleepInsight = data.getString("sleepInsight"),
            readinessInsight = data.getString("readinessInsight"),
            activityInsight = data.getString("activityInsight"),
            calibrating = data.getBoolean("calibrating"),
            nights = data.getInt("nights"),
            sqliteVersion = data.getString("sqliteVersion")
        )
    }

    fun parseRuntimeProbe(rawJson: String): EngineResult<RuntimeProbe> = parseEnvelope(rawJson) { data ->
        RuntimeProbe(
            sqliteVersion = data.getString("sqliteVersion"),
            timeZoneIdentifier = data.getString("timeZoneIdentifier"),
            timeZoneOffsetSeconds = data.getInt("timeZoneOffsetSeconds"),
            temporaryDirectoryWritable = data.getBoolean("temporaryDirectoryWritable"),
            storageDirectoryWritable = data.getBoolean("storageDirectoryWritable"),
            userDefaultsRoundTrip = data.getBoolean("userDefaultsRoundTrip"),
            userDefaultsSawPriorSentinel = data.getBoolean("userDefaultsSawPriorSentinel"),
            backgroundTaskCompleted = data.getBoolean("backgroundTaskCompleted"),
            backgroundRanOffCallerThread = data.getBoolean("backgroundRanOffCallerThread"),
            swiftConcurrencyActorCompleted = data.getBoolean("swiftConcurrencyActorCompleted"),
            swiftConcurrencyRanOffCallerThread = data.getBoolean("swiftConcurrencyRanOffCallerThread")
        )
    }

    fun parseSampleSeed(rawJson: String): EngineResult<SampleSeedResult> = parseEnvelope(rawJson) { data ->
        SampleSeedResult(
            day = data.getString("day"),
            daysPopulated = data.getInt("daysPopulated")
        )
    }

    private fun optionalInt(obj: JSONObject, key: String): Int? =
        if (!obj.has(key) || obj.isNull(key)) null else obj.getInt(key)

    private inline fun <T> parseEnvelope(
        rawJson: String,
        parseData: (JSONObject) -> T
    ): EngineResult<T> {
        if (rawJson.isBlank()) {
            return EngineResult.Failure(EngineError("empty_response", "Engine returned an empty response."))
        }
        return try {
            val root = JSONObject(rawJson)
            if (root.optBoolean("ok", false)) {
                val data = root.optJSONObject("data")
                    ?: return EngineResult.Failure(
                        EngineError("missing_data", "Engine response succeeded without a data object.")
                    )
                EngineResult.Success(parseData(data))
            } else {
                val err = root.optJSONObject("error")
                val code = err?.optString("code", "engine_error")?.ifBlank { "engine_error" } ?: "engine_error"
                val message = err?.optString("message", "Engine returned an error.")
                    ?.ifBlank { "Engine returned an error." }
                    ?: "Engine returned an error."
                EngineResult.Failure(EngineError(code, message))
            }
        } catch (e: JSONException) {
            EngineResult.Failure(EngineError("invalid_json", e.message ?: "Could not parse engine JSON."))
        }
    }
}
