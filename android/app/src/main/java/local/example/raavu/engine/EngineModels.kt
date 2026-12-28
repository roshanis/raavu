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

data class LastSyncInfo(
    val atUnixSeconds: Double,
    val battery: Int?,
    val batteryAtUnixSeconds: Double?,
    val rows: Int
)

data class LoggingPrefsInfo(
    val hrIntervalMinutes: Int,
    val spo2Enabled: Boolean,
    val stressEnabled: Boolean
)

data class SyncCandidate(
    val peripheralId: String,
    val displayName: String,
    val rssi: Int,
    val pairedToThisPhone: Boolean,
    val subtitle: String?,
    val isChosenRing: Boolean?,
    val needsConfirmation: Boolean,
    val mustBeAlone: Boolean
)

data class SyncStatus(
    val revision: Long = 0L,
    val hasRing: Boolean,
    val ringName: String?,
    val pairedToThisPhone: Boolean,
    val isFinding: Boolean,
    val connectingToName: String?,
    val connectingMessage: String?,
    val isSyncing: Boolean,
    val syncFraction: Double?,
    val syncStageLabel: String?,
    val syncProblemCode: String?,
    val syncProblemText: String?,
    val searched: Boolean,
    val nothingFoundText: String?,
    val tapYourRingText: String,
    val candidates: List<SyncCandidate>,
    val confirmingPeripheralId: String?,
    val confirmTitle: String?,
    val confirmMessage: String?,
    val confirmActionLabel: String?,
    val choiceMessage: String?,
    val message: String?,
    val lastSync: LastSyncInfo?,
    val loggingSummary: String?,
    val loggingIsOn: Boolean?,
    val loggingPrefs: LoggingPrefsInfo,
    val hasData: Boolean,
    val dataGeneration: Int,
    val pretendRingEnabled: Boolean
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

    fun parseSyncStatus(rawJson: String): EngineResult<SyncStatus> = parseEnvelope(rawJson) { data ->
        val candidatesArr = data.optJSONArray("candidates")
        val candidates = ArrayList<SyncCandidate>()
        if (candidatesArr != null) {
            for (i in 0 until candidatesArr.length()) {
                val c = candidatesArr.getJSONObject(i)
                candidates.add(
                    SyncCandidate(
                        peripheralId = c.getString("peripheralID"),
                        displayName = c.getString("displayName"),
                        rssi = c.getInt("rssi"),
                        pairedToThisPhone = c.getBoolean("pairedToThisPhone"),
                        subtitle = optionalString(c, "subtitle"),
                        isChosenRing = optionalBoolean(c, "isChosenRing"),
                        needsConfirmation = c.getBoolean("needsConfirmation"),
                        mustBeAlone = c.getBoolean("mustBeAlone")
                    )
                )
            }
        }

        val lastSyncObj = data.optJSONObject("lastSync")
        val lastSync = lastSyncObj?.let {
            LastSyncInfo(
                atUnixSeconds = it.getDouble("atUnixSeconds"),
                battery = optionalInt(it, "battery"),
                batteryAtUnixSeconds = optionalDouble(it, "batteryAtUnixSeconds"),
                rows = it.getInt("rows")
            )
        }

        val prefsObj = data.getJSONObject("loggingPrefs")
        val prefs = LoggingPrefsInfo(
            hrIntervalMinutes = prefsObj.getInt("hrIntervalMinutes"),
            spo2Enabled = prefsObj.getBoolean("spo2Enabled"),
            stressEnabled = prefsObj.getBoolean("stressEnabled")
        )

        SyncStatus(
            revision = data.optLong("revision", 0L),
            hasRing = data.getBoolean("hasRing"),
            ringName = optionalString(data, "ringName"),
            pairedToThisPhone = data.getBoolean("pairedToThisPhone"),
            isFinding = data.getBoolean("isFinding"),
            connectingToName = optionalString(data, "connectingToName"),
            connectingMessage = optionalString(data, "connectingMessage"),
            isSyncing = data.getBoolean("isSyncing"),
            syncFraction = optionalDouble(data, "syncFraction"),
            syncStageLabel = optionalString(data, "syncStageLabel"),
            syncProblemCode = optionalString(data, "syncProblemCode"),
            syncProblemText = optionalString(data, "syncProblemText"),
            searched = data.getBoolean("searched"),
            nothingFoundText = optionalString(data, "nothingFoundText"),
            tapYourRingText = data.optString("tapYourRingText", ""),
            candidates = candidates,
            confirmingPeripheralId = optionalString(data, "confirmingPeripheralID"),
            confirmTitle = optionalString(data, "confirmTitle"),
            confirmMessage = optionalString(data, "confirmMessage"),
            confirmActionLabel = optionalString(data, "confirmActionLabel"),
            choiceMessage = optionalString(data, "choiceMessage"),
            message = optionalString(data, "message"),
            lastSync = lastSync,
            loggingSummary = optionalString(data, "loggingSummary"),
            loggingIsOn = optionalBoolean(data, "loggingIsOn"),
            loggingPrefs = prefs,
            hasData = data.getBoolean("hasData"),
            dataGeneration = data.optInt("dataGeneration", 0),
            pretendRingEnabled = data.getBoolean("pretendRingEnabled")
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

    private fun optionalDouble(obj: JSONObject, key: String): Double? =
        if (!obj.has(key) || obj.isNull(key)) null else obj.getDouble(key)

    private fun optionalBoolean(obj: JSONObject, key: String): Boolean? =
        if (!obj.has(key) || obj.isNull(key)) null else obj.getBoolean(key)

    private fun optionalString(obj: JSONObject, key: String): String? =
        if (!obj.has(key) || obj.isNull(key)) null else obj.getString(key)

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
