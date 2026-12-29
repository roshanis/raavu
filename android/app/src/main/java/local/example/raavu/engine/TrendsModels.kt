package local.example.raavu.engine

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * Immutable Kotlin models and JSON parser for `TrendsPageSnapshot` and `MarkWeekSeenResult`
 * returned by the Swift engine (`TrendsPageBuilder.swift`). Kotlin formats nothing that
 * `RingDiaryCore` already formats.
 */
data class TrendsPageSnapshot(
    val snapshotGeneration: Long,
    val emptyState: String?,
    val emptyTitle: String?,
    val emptyMessage: String?,
    val emptyDetail: String?,
    val emptySpinning: Boolean,
    val privacyCover: PrivacyCoverInfo? = null,
    val stressAndStepsTitle: String = "Stress and steps",
    val todayIso: String,
    val rangeDays: Int,
    val hasData: Boolean,
    val headerTitle: String,
    val headerSubtitle: String?,
    val showUpdating: Boolean,
    val syncProblemText: String?,
    val weekReview: WeekReviewInfo?,
    val dayLabels: List<String>,
    val scores: TrendsScores?,
    val recovery: List<TrendsMetricChart>,
    val stress: TrendsMetricChart?,
    val steps: TrendsStepsChart?,
    val weekendSleep: WeekendSleepInfo?,
    val dataCoverage: DataCoverageInfo?,
    val ringBattery: RingBatteryInfo?,
    val explainers: Map<String, TodayExplainer>,
    val footerLines: List<String>
)

data class WeekReviewRow(
    val id: String,
    val title: String,
    val value: String,
    val caption: String,
    val spoken: String
)

data class WeekReviewInfo(
    val title: String,
    val rangeLabel: String,
    val weekStart: String,
    val weekEnd: String,
    val settled: Boolean,
    val enoughDays: Boolean,
    val waitingText: String,
    val notEnoughText: String,
    val headline: String,
    val mainRows: List<WeekReviewRow>,
    val moreTitle: String,
    val moreRows: List<WeekReviewRow>,
    val coverage: String,
    val caption: String,
    val shouldMarkSeen: Boolean
)

data class TrendPoint(
    val dayIndex: Int,
    val label: String,
    val value: Double,
    val segment: Int
)

data class TrendBandPoint(
    val dayIndex: Int,
    val label: String,
    val low: Double,
    val high: Double,
    val segment: Int
)

data class TrendsScoreRow(
    val title: String,
    val colorKey: String,
    val explainerId: String,
    val showsXAxis: Boolean,
    val inProgress: Boolean,
    val points: List<TrendPoint>,
    val todayDotIndex: Int?,
    val todayDotValue: Double?,
    val yMin: Double,
    val yMax: Double,
    val yTicks: List<TodayAxisTick>,
    val defaultValueText: String?,
    val scrubValueTexts: List<String>,
    val emptyMessage: String,
    val spokenLabel: String,
    val spokenSummary: String
)

data class TrendsScores(
    val title: String,
    val allEmpty: Boolean,
    val emptyMessage: String,
    val rows: List<TrendsScoreRow>,
    val caption: String
)

data class TrendsMetricChart(
    val title: String,
    val colorKey: String,
    val explainerId: String,
    val points: List<TrendPoint>,
    val bands: List<TrendBandPoint>,
    val yMin: Double,
    val yMax: Double,
    val yTicks: List<TodayAxisTick>,
    val defaultValueText: String?,
    val scrubValueTexts: List<String>,
    val caption: String,
    val emptyMessage: String,
    val spokenLabel: String,
    val spokenSummary: String
)

data class TrendsStepBar(
    val dayIndex: Int,
    val label: String,
    val steps: Int,
    val faded: Boolean
)

data class TrendsStepsChart(
    val title: String,
    val explainerId: String,
    val bars: List<TrendsStepBar>,
    val goalSteps: Double,
    val yMax: Double,
    val yTicks: List<TodayAxisTick>,
    val defaultValueText: String?,
    val scrubValueTexts: List<String>,
    val caption: String,
    val emptyMessage: String,
    val spokenLabel: String,
    val spokenSummary: String
)

data class WeekendSleepInfo(
    val title: String,
    val summaryLine: String,
    val weekdayBedtime: String,
    val weekendBedtime: String,
    val weekdayWake: String,
    val weekendWake: String,
    val durationLabel: String,
    val weekdayDuration: String,
    val weekendDuration: String,
    val caption: String
)

data class DataCoverageDayHeader(
    val iso: String,
    val weekdayShort: String
)

data class DataCoverageCell(
    val id: String,
    val state: String,
    val accessibilityLabel: String,
    val explanation: String
)

data class DataCoverageRow(
    val metricLabel: String,
    val cells: List<DataCoverageCell>
)

data class DataCoverageInfo(
    val title: String,
    val summaryLine: String,
    val dayHeaders: List<DataCoverageDayHeader>,
    val rows: List<DataCoverageRow>,
    val defaultCaption: String
)

data class MarkWeekSeenResult(
    val weekEnd: String,
    val saved: Boolean
)

object TrendsJsonParser {
    fun parseMarkWeekSeen(rawJson: String): EngineResult<MarkWeekSeenResult> = parseEnvelope(rawJson) { d ->
        MarkWeekSeenResult(
            weekEnd = d.getString("weekEnd"),
            saved = d.getBoolean("saved")
        )
    }

    fun parseTrendsPage(rawJson: String): EngineResult<TrendsPageSnapshot> = parseEnvelope(rawJson) { d ->
        val explainersMap = LinkedHashMap<String, TodayExplainer>()
        d.optJSONObject("explainers")?.let { obj ->
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                explainersMap[k] = parseExplainer(obj.getJSONObject(k))
            }
        }
        TrendsPageSnapshot(
            snapshotGeneration = d.optLong("snapshotGeneration", 0L),
            emptyState = optStr(d, "emptyState"),
            emptyTitle = optStr(d, "emptyTitle"),
            emptyMessage = optStr(d, "emptyMessage"),
            emptyDetail = optStr(d, "emptyDetail"),
            emptySpinning = d.optBoolean("emptySpinning", false),
            privacyCover = optObj(d, "privacyCover")?.let(SettingsJsonParser::parsePrivacyCover),
            stressAndStepsTitle = d.optString("stressAndStepsTitle", "Stress and steps"),
            todayIso = d.getString("todayIso"),
            rangeDays = d.getInt("rangeDays"),
            hasData = d.getBoolean("hasData"),
            headerTitle = d.getString("headerTitle"),
            headerSubtitle = optStr(d, "headerSubtitle"),
            showUpdating = d.optBoolean("showUpdating", false),
            syncProblemText = optStr(d, "syncProblemText"),
            weekReview = optObj(d, "weekReview")?.let(::parseWeekReview),
            dayLabels = stringList(d.optJSONArray("dayLabels")),
            scores = optObj(d, "scores")?.let(::parseScores),
            recovery = mapObjects(d.optJSONArray("recovery"), ::parseMetricChart),
            stress = optObj(d, "stress")?.let(::parseMetricChart),
            steps = optObj(d, "steps")?.let(::parseStepsChart),
            weekendSleep = optObj(d, "weekendSleep")?.let(::parseWeekendSleep),
            dataCoverage = optObj(d, "dataCoverage")?.let(::parseDataCoverage),
            ringBattery = optObj(d, "ringBattery")?.let(EngineJsonParser::parseRingBattery),
            explainers = explainersMap,
            footerLines = stringList(d.optJSONArray("footerLines"))
        )
    }

    private fun parseWeekReview(o: JSONObject) = WeekReviewInfo(
        title = o.getString("title"),
        rangeLabel = o.getString("rangeLabel"),
        weekStart = o.getString("weekStart"),
        weekEnd = o.getString("weekEnd"),
        settled = o.getBoolean("settled"),
        enoughDays = o.getBoolean("enoughDays"),
        waitingText = o.getString("waitingText"),
        notEnoughText = o.getString("notEnoughText"),
        headline = o.getString("headline"),
        mainRows = mapObjects(o.optJSONArray("mainRows"), ::parseWeekRow),
        moreTitle = o.getString("moreTitle"),
        moreRows = mapObjects(o.optJSONArray("moreRows"), ::parseWeekRow),
        coverage = o.getString("coverage"),
        caption = o.getString("caption"),
        shouldMarkSeen = o.optBoolean("shouldMarkSeen", false)
    )

    private fun parseWeekRow(o: JSONObject) = WeekReviewRow(
        id = o.getString("id"),
        title = o.getString("title"),
        value = o.getString("value"),
        caption = o.getString("caption"),
        spoken = o.getString("spoken")
    )

    private fun parseScores(o: JSONObject) = TrendsScores(
        title = o.getString("title"),
        allEmpty = o.getBoolean("allEmpty"),
        emptyMessage = o.getString("emptyMessage"),
        rows = mapObjects(o.optJSONArray("rows")) { r ->
            TrendsScoreRow(
                title = r.getString("title"),
                colorKey = r.getString("colorKey"),
                explainerId = r.getString("explainerId"),
                showsXAxis = r.getBoolean("showsXAxis"),
                inProgress = r.getBoolean("inProgress"),
                points = mapObjects(r.optJSONArray("points"), ::parsePoint),
                todayDotIndex = optInt(r, "todayDotIndex"),
                todayDotValue = optDouble(r, "todayDotValue"),
                yMin = r.getDouble("yMin"),
                yMax = r.getDouble("yMax"),
                yTicks = parseTicks(r.optJSONArray("yTicks")),
                defaultValueText = optStr(r, "defaultValueText"),
                scrubValueTexts = stringList(r.optJSONArray("scrubValueTexts")),
                emptyMessage = r.getString("emptyMessage"),
                spokenLabel = r.getString("spokenLabel"),
                spokenSummary = r.getString("spokenSummary")
            )
        },
        caption = o.getString("caption")
    )

    private fun parseMetricChart(o: JSONObject) = TrendsMetricChart(
        title = o.getString("title"),
        colorKey = o.getString("colorKey"),
        explainerId = o.getString("explainerId"),
        points = mapObjects(o.optJSONArray("points"), ::parsePoint),
        bands = mapObjects(o.optJSONArray("bands")) { b ->
            TrendBandPoint(
                dayIndex = b.getInt("dayIndex"),
                label = b.getString("label"),
                low = b.getDouble("low"),
                high = b.getDouble("high"),
                segment = b.getInt("segment")
            )
        },
        yMin = o.getDouble("yMin"),
        yMax = o.getDouble("yMax"),
        yTicks = parseTicks(o.optJSONArray("yTicks")),
        defaultValueText = optStr(o, "defaultValueText"),
        scrubValueTexts = stringList(o.optJSONArray("scrubValueTexts")),
        caption = o.getString("caption"),
        emptyMessage = o.getString("emptyMessage"),
        spokenLabel = o.getString("spokenLabel"),
        spokenSummary = o.getString("spokenSummary")
    )

    private fun parseStepsChart(o: JSONObject) = TrendsStepsChart(
        title = o.getString("title"),
        explainerId = o.getString("explainerId"),
        bars = mapObjects(o.optJSONArray("bars")) { b ->
            TrendsStepBar(
                dayIndex = b.getInt("dayIndex"),
                label = b.getString("label"),
                steps = b.getInt("steps"),
                faded = b.getBoolean("faded")
            )
        },
        goalSteps = o.getDouble("goalSteps"),
        yMax = o.getDouble("yMax"),
        yTicks = parseTicks(o.optJSONArray("yTicks")),
        defaultValueText = optStr(o, "defaultValueText"),
        scrubValueTexts = stringList(o.optJSONArray("scrubValueTexts")),
        caption = o.getString("caption"),
        emptyMessage = o.getString("emptyMessage"),
        spokenLabel = o.getString("spokenLabel"),
        spokenSummary = o.getString("spokenSummary")
    )

    private fun parseWeekendSleep(o: JSONObject) = WeekendSleepInfo(
        title = o.getString("title"),
        summaryLine = o.getString("summaryLine"),
        weekdayBedtime = o.getString("weekdayBedtime"),
        weekendBedtime = o.getString("weekendBedtime"),
        weekdayWake = o.getString("weekdayWake"),
        weekendWake = o.getString("weekendWake"),
        durationLabel = o.getString("durationLabel"),
        weekdayDuration = o.getString("weekdayDuration"),
        weekendDuration = o.getString("weekendDuration"),
        caption = o.getString("caption")
    )

    private fun parseDataCoverage(o: JSONObject) = DataCoverageInfo(
        title = o.getString("title"),
        summaryLine = o.getString("summaryLine"),
        dayHeaders = mapObjects(o.optJSONArray("dayHeaders")) { h ->
            DataCoverageDayHeader(
                iso = h.getString("iso"),
                weekdayShort = h.getString("weekdayShort")
            )
        },
        rows = mapObjects(o.optJSONArray("rows")) { r ->
            DataCoverageRow(
                metricLabel = r.getString("metricLabel"),
                cells = mapObjects(r.optJSONArray("cells")) { c ->
                    DataCoverageCell(
                        id = c.getString("id"),
                        state = c.getString("state"),
                        accessibilityLabel = c.getString("accessibilityLabel"),
                        explanation = c.getString("explanation")
                    )
                }
            )
        },
        defaultCaption = o.getString("defaultCaption")
    )

    private fun parsePoint(o: JSONObject) = TrendPoint(
        dayIndex = o.getInt("dayIndex"),
        label = o.getString("label"),
        value = o.getDouble("value"),
        segment = o.getInt("segment")
    )

    private fun parseTicks(arr: JSONArray?): List<TodayAxisTick> = mapObjects(arr) { t ->
        TodayAxisTick(position = t.getDouble("position"), label = t.getString("label"))
    }

    private fun parseExplainer(o: JSONObject) = TodayExplainer(
        id = o.getString("id"),
        title = o.getString("title"),
        colorKey = o.getString("colorKey"),
        sections = mapObjects(o.optJSONArray("sections")) { s ->
            TodayExplainerSection(
                heading = s.getString("heading"),
                lines = mapObjects(s.optJSONArray("lines")) { l ->
                    TodayExplainerLine(
                        text = l.getString("text"),
                        isBullet = l.getBoolean("isBullet")
                    )
                }
            )
        },
        footer = o.getString("footer")
    )

    private fun optObj(o: JSONObject, key: String): JSONObject? =
        if (!o.has(key) || o.isNull(key)) null else o.optJSONObject(key)

    private fun optStr(o: JSONObject, key: String): String? =
        if (!o.has(key) || o.isNull(key)) null else o.getString(key)

    private fun optInt(o: JSONObject, key: String): Int? =
        if (!o.has(key) || o.isNull(key)) null else o.getInt(key)

    private fun optDouble(o: JSONObject, key: String): Double? =
        if (!o.has(key) || o.isNull(key)) null else o.getDouble(key)

    private fun stringList(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        val out = ArrayList<String>(arr.length())
        for (i in 0 until arr.length()) out.add(arr.getString(i))
        return out
    }

    private inline fun <T> mapObjects(arr: JSONArray?, mapper: (JSONObject) -> T): List<T> {
        if (arr == null) return emptyList()
        val out = ArrayList<T>(arr.length())
        for (i in 0 until arr.length()) out.add(mapper(arr.getJSONObject(i)))
        return out
    }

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
