package local.example.raavu.engine

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * Immutable Kotlin models for `TodayPageSnapshot` and `CardFoldResult` returned by the Swift
 * engine (`TodayPageBuilder.swift`). Kotlin formats nothing that `RingDiaryCore` already formats.
 */
data class TodayPageSnapshot(
    val snapshotGeneration: Long,
    val emptyState: String?,
    val emptyTitle: String?,
    val emptyMessage: String?,
    val emptyDetail: String?,
    val emptySpinning: Boolean,
    val emptyActionLabel: String?,
    val emptySecondaryActionLabel: String? = null,
    val privacyCover: PrivacyCoverInfo? = null,
    val compactDashboard: Boolean = false,
    val sqliteVersion: String,
    val calibrating: Boolean,
    val readinessNights: Int = 0,
    val use24HourClock: Boolean,
    val momentSleepNeedMinutes: Int?,
    val todayIso: String,
    val selectedIso: String,
    val selectedLongDay: String,
    val isToday: Boolean,
    val hasData: Boolean,
    val availableDays: List<TodayDayChoice>,
    val headerTitle: String,
    val barTitle: String,
    val headerSubtitle: String?,
    val canJumpToToday: Boolean,
    val moment: String?,
    val nightPageDefault: Boolean,
    val momentSymbol: String?,
    val momentGlow: String?,
    val showUpdating: Boolean,
    val syncProblemText: String?,
    val heroFolds: Boolean,
    val morningFoldTitle: String,
    val morningFoldLine: String?,
    val backToNightLabel: String,
    val slots: List<TodaySlot>,
    val hero: TodayHero?,
    val stepsNow: TodayStepsNow?,
    val yourDay: TodayYourDay?,
    val tonight: TodayTonight?,
    val tonightBattery: TodayBatteryRow?,
    val nightPage: TodayNightPage?,
    val nudges: List<TodayNudge>,
    val drift: TodayDrift?,
    val scoreRevision: TodayScoreRevision? = null,
    val scoreCards: Map<String, TodayScoreDetail>,
    val lastNight: TodayLastNight?,
    val vitals: TodayVitals?,
    val activity: TodayActivity?,
    val throughTheDay: TodayThroughTheDay?,
    val ringBattery: RingBatteryInfo? = null,
    val explainers: Map<String, TodayExplainer>,
    val footerLines: List<String>
) {
    /**
     * Derives Part 1/2 `DayScores` directly from this already-loaded snapshot in memory so
     * `MainActivity` never opens the ring database a second time via `dayScores` (Point 6 / C2).
     */
    fun toDayScores(): DayScores = DayScores(
        day = selectedIso,
        hasData = hasData,
        sleep = scoreCards["Sleep"]?.score,
        readiness = scoreCards["Readiness"]?.score,
        activity = scoreCards["Activity"]?.score,
        sleepInsight = scoreCards["Sleep"]?.insight ?: "",
        readinessInsight = scoreCards["Readiness"]?.insight ?: "",
        activityInsight = scoreCards["Activity"]?.insight ?: "",
        calibrating = calibrating,
        nights = readinessNights,
        sqliteVersion = sqliteVersion
    )
}

data class CardFoldResult(
    val cardKey: String,
    val isOpen: Boolean,
    val openCards: List<String>
)

data class TodayDayChoice(
    val iso: String,
    val title: String,
    val longDay: String
)

data class TodaySlot(
    val key: String,
    val title: String,
    val foldable: Boolean,
    val isOpen: Boolean,
    val foldedSummary: String?,
    val foldedSpoken: String?,
    val showLessLabel: String,
    val openHint: String
)

data class TodayHero(
    val heading: String,
    val scores: List<TodayHeroScore>,
    val ambientMood: String?,
    val isPersonalBest: Boolean,
    val personalBestLine: String?,
    val dayLine: String?,
    val leadPoints: TodayScorePoints?,
    val vitalsStrip: List<TodayVital>,
    val noteFirstSentence: String?,
    val noteFullText: String?,
    val noteAuthor: String?,
    val calibratingShort: String?,
    val calibratingFull: String?,
    val spokenLabel: String
)

data class TodayHeroScore(
    val title: String,
    val score: Int?,
    val displayValue: String,
    val colorKey: String,
    val band: String,
    val bandKind: String,
    val inProgress: Boolean,
    val stepsSoFarText: String?,
    val stepsSoFarCaption: String?,
    val leadLine: String?,
    val shortUsualLine: String?,
    val explainerId: String,
    val explainerCurrent: String?,
    val comparisonLines: List<String>,
    val spokenLabel: String
)

data class TodayScorePoints(
    val title: String,
    val colorKey: String,
    val score: Int,
    val totalLine: String,
    val summary: String,
    val usualDetail: String?,
    val notComparedDetail: String?,
    val insight: String,
    val footer: String,
    val rows: List<TodayScorePointRow>
)

data class TodayScorePointRow(
    val name: String,
    val label: String,
    val value: Int,
    val available: Int,
    val earned: Int,
    val line: String,
    val spoken: String
)

data class TodayScoreDetail(
    val title: String,
    val score: Int?,
    val colorKey: String,
    val label: String,
    val inProgress: Boolean,
    val confidenceLine: String?,
    val insight: String,
    val shownContributors: List<TodayContributor>,
    val restContributors: List<TodayContributor>,
    val methodTitle: String?,
    val methodParagraphs: List<String>
)

data class TodayContributor(
    val name: String,
    val label: String,
    val value: Int,
    val tone: String,
    val note: String?,
    val spoken: String
)

data class TodayStepsNow(
    val title: String,
    val stepsValue: String,
    val hasReadToday: Boolean,
    val paceLine: String?,
    val trackLine: String?,
    val emptyPaceLine: String?,
    val readLine: String?,
    val activeHoursText: String?,
    val activeHoursLabel: String?,
    val ribbon: TodayDayRibbon?
)

data class TodayDayRibbon(
    val todayPoints: List<TodayChartXY>,
    val usualPoints: List<TodayChartXY>,
    val throughHour: Int,
    val scale: Int,
    val todayPeakHour: Int?,
    val todayPeakLabel: String?,
    val usualPeakAheadHour: Int?,
    val usualAheadLabel: String?,
    val axisLabels: List<TodayAxisTick>,
    val spokenSummary: String
)

data class TodayYourDay(
    val title: String,
    val hasReadToday: Boolean,
    val stepsValue: String,
    val stepsUnit: String?,
    val emptyLine: String?,
    val paceLine: String?,
    val activeHoursText: String?,
    val activeHoursLabel: String?,
    val activityValue: String?,
    val activityLabel: String?,
    val activityInProgress: Boolean
)

data class TodayTonight(
    val title: String,
    val bedWindow: String,
    val caption: String,
    val spoken: String
)

data class TodayBatteryRow(
    val title: String,
    val line: String
)

data class TodayNightPage(
    val title: String,
    val line: String,
    val wakeTitle: String,
    val wakeLine: String,
    val batteryTitle: String,
    val batteryLine: String?,
    val showNumbersLabel: String
)

data class TodayNudge(
    val id: String,
    val symbol: String,
    val message: String
)

data class TodayDrift(
    val title: String,
    val headline: String,
    val whatChangedTitle: String,
    val signals: List<String>,
    val comparisonNote: String,
    val doctorLine: String?,
    val spoken: String
)

data class TodayScoreRevisionRow(
    val label: String,
    val previousValue: String,
    val updatedValue: String
)

data class TodayScoreRevision(
    val day: String,
    val headline: String,
    val reasonLine: String,
    val sheetTitle: String,
    val measurementHeader: String,
    val previousHeader: String,
    val updatedHeader: String,
    val rows: List<TodayScoreRevisionRow>,
    val caption: String,
    val accessibilityHint: String
)

data class TodayLastNight(
    val title: String,
    val inBedLine: String?,
    val hasNight: Boolean,
    val stagesUnreadableLine: String?,
    val partialUnreadableLine: String?,
    val asleepText: String?,
    val hypnogram: TodayHypnogram?,
    val stages: List<TodayStageTotal>,
    val correctedLine: String?,
    val canCorrectSleepTimes: Boolean = false,
    val correctSleepTimesLabel: String = "Correct the sleep times",
    val isCorrected: Boolean = false,
    val emptyNightMessage: String,
    val sleepBalance: TodaySleepBalance?,
    val tonightBedtime: TodayBedtimeModule?,
    val overnightHR: TodayOvernightHR
)

data class TodayHypnogram(
    val domainMinutes: Double,
    val spans: List<TodaySleepSpan>,
    val connectors: List<TodaySleepConnector>,
    val xTicks: List<TodayAxisTick>,
    val caption: String,
    val spokenSummary: String,
    val explainerId: String
)

data class TodaySleepSpan(
    val stage: String,
    val row: Double,
    val startMinute: Double,
    val drawnEndMinute: Double
)

data class TodaySleepConnector(
    val minute: Double,
    val fromRow: Double,
    val toRow: Double
)

data class TodayStageTotal(
    val stage: String,
    val label: String,
    val durationText: String,
    val targetText: String,
    val onTarget: Boolean
)

data class TodaySleepBalance(
    val debtTitle: String,
    val debtValue: String?,
    val debtCaption: String,
    val regularityTitle: String,
    val regularityValue: String?,
    val regularityCaption: String,
    val spokenSummary: String,
    val picture: TodaySleepNightsPicture?,
    val shortUsualHint: String?
)

data class TodaySleepNightsPicture(
    val title: String,
    val barsHours: List<Double?>,
    val needHours: Double,
    val topHours: Double,
    val yTicks: List<TodayAxisTick>,
    val caption: String,
    val spokenSummary: String
)

data class TodayBedtimeModule(
    val title: String,
    val value: String,
    val caption: String,
    val spoken: String
)

data class TodayOvernightHR(
    val title: String,
    val valueText: String?,
    val curveSentence: String?,
    val emptyMessage: String,
    val domainMinutes: Double,
    val yMin: Double,
    val yMax: Double,
    val yTicks: List<TodayAxisTick>,
    val xTicks: List<TodayAxisTick>,
    val points: List<TodaySeriesPoint>,
    val lowestPoint: TodaySeriesPoint?,
    val lowestLabel: String?,
    val usualMean: Double?,
    val usualKeyText: String?,
    val usualKeySpoken: String?,
    val caption: String,
    val spokenSummary: String,
    val explainerId: String
)

data class TodayVitals(
    val title: String,
    val allMissing: Boolean,
    val allCalibrating: Boolean,
    val calibratingBanner: String?,
    val emptyMessage: String,
    val rows: List<TodayVital>,
    val caption: String
)

data class TodayVital(
    val kind: String,
    val label: String,
    val shortLabel: String,
    val valueText: String?,
    val unitText: String,
    val missingText: String,
    val comparisonText: String,
    val tone: String,
    val arrowDirection: String?,
    val shortDelta: String?,
    val why: String,
    val isCalibrating: Boolean,
    val spoken: String,
    val explainerId: String
)

data class TodayActivity(
    val title: String,
    val hasSteps: Boolean,
    val stepsText: String?,
    val targetSuffix: String?,
    val barPercent: Int?,
    val isWellPast: Boolean,
    val wellPastLine: String?,
    val detailsLine: String?,
    val stepPaceLine: String?,
    val cardioOrTargetLine: String?,
    val asOfLine: String?,
    val emptyMessage: String,
    val hourlyChart: TodayHourlySteps?
)

data class TodayHourlySteps(
    val title: String,
    val busiestTitle: String?,
    val hourlySteps: List<Int>,
    val yMax: Double,
    val yTicks: List<TodayAxisTick>,
    val xTicks: List<TodayAxisTick>,
    val nowHour: Double?,
    val unsyncedStartHour: Double?,
    val unsyncedEndHour: Double?,
    val caption: String,
    val spokenSummary: String,
    val explainerId: String
)

data class TodayThroughTheDay(
    val title: String,
    val emptyMessage: String,
    val series: List<TodayIntradaySeries>
)

data class TodayIntradaySeries(
    val title: String,
    val colorKey: String,
    val unit: String,
    val decimals: Int,
    val latestText: String,
    val yMin: Double,
    val yMax: Double,
    val yTicks: List<TodayAxisTick>,
    val xTicks: List<TodayAxisTick>,
    val points: List<TodaySeriesPoint>,
    val caption: String,
    val spokenSummary: String,
    val explainerId: String
)

data class TodayChartXY(
    val x: Double,
    val y: Double
)

data class TodaySeriesPoint(
    val x: Double,
    val y: Double,
    val segment: Int,
    val clock: String,
    val valueText: String
)

data class TodayAxisTick(
    val position: Double,
    val label: String
)

data class TodayExplainer(
    val id: String,
    val title: String,
    val colorKey: String,
    val sections: List<TodayExplainerSection>,
    val footer: String
)

data class TodayExplainerSection(
    val heading: String,
    val lines: List<TodayExplainerLine>
)

data class TodayExplainerLine(
    val text: String,
    val isBullet: Boolean
)

/**
 * Pure JSON decoder for `TodayPageSnapshot` and `CardFoldResult`.
 * Contains no formatting, scoring, or wording rules.
 */
object TodayJsonParser {
    fun parseCardFold(rawJson: String): EngineResult<CardFoldResult> = parseEnvelope(rawJson) { d ->
        CardFoldResult(
            cardKey = d.getString("cardKey"),
            isOpen = d.getBoolean("isOpen"),
            openCards = stringList(d.optJSONArray("openCards"))
        )
    }

    fun parseTodayPage(rawJson: String): EngineResult<TodayPageSnapshot> = parseEnvelope(rawJson) { d ->
        val scoreCardsMap = LinkedHashMap<String, TodayScoreDetail>()
        d.optJSONObject("scoreCards")?.let { obj ->
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                scoreCardsMap[k] = parseScoreDetail(obj.getJSONObject(k))
            }
        }
        val explainersMap = LinkedHashMap<String, TodayExplainer>()
        d.optJSONObject("explainers")?.let { obj ->
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                explainersMap[k] = parseExplainer(obj.getJSONObject(k))
            }
        }
        TodayPageSnapshot(
            snapshotGeneration = d.optLong("snapshotGeneration", 0L),
            emptyState = optStr(d, "emptyState"),
            emptyTitle = optStr(d, "emptyTitle"),
            emptyMessage = optStr(d, "emptyMessage"),
            emptyDetail = optStr(d, "emptyDetail"),
            emptySpinning = d.optBoolean("emptySpinning", false),
            emptyActionLabel = optStr(d, "emptyActionLabel"),
            emptySecondaryActionLabel = optStr(d, "emptySecondaryActionLabel"),
            privacyCover = optObj(d, "privacyCover")?.let(SettingsJsonParser::parsePrivacyCover),
            compactDashboard = d.optBoolean("compactDashboard", false),
            sqliteVersion = d.optString("sqliteVersion", ""),
            calibrating = d.optBoolean("calibrating", false),
            readinessNights = d.optInt("readinessNights", 0),
            use24HourClock = d.optBoolean("use24HourClock", true),
            momentSleepNeedMinutes = optInt(d, "momentSleepNeedMinutes"),
            todayIso = d.getString("todayIso"),
            selectedIso = d.getString("selectedIso"),
            selectedLongDay = d.optString("selectedLongDay", d.getString("selectedIso")),
            isToday = d.getBoolean("isToday"),
            hasData = d.getBoolean("hasData"),
            availableDays = mapObjects(d.optJSONArray("availableDays")) {
                TodayDayChoice(
                    iso = it.getString("iso"),
                    title = it.getString("title"),
                    longDay = it.getString("longDay")
                )
            },
            headerTitle = d.getString("headerTitle"),
            barTitle = d.getString("barTitle"),
            headerSubtitle = optStr(d, "headerSubtitle"),
            canJumpToToday = d.getBoolean("canJumpToToday"),
            moment = optStr(d, "moment"),
            nightPageDefault = d.getBoolean("nightPageDefault"),
            momentSymbol = optStr(d, "momentSymbol"),
            momentGlow = optStr(d, "momentGlow"),
            showUpdating = d.getBoolean("showUpdating"),
            syncProblemText = optStr(d, "syncProblemText"),
            heroFolds = d.getBoolean("heroFolds"),
            morningFoldTitle = d.getString("morningFoldTitle"),
            morningFoldLine = optStr(d, "morningFoldLine"),
            backToNightLabel = d.getString("backToNightLabel"),
            slots = mapObjects(d.optJSONArray("slots")) {
                TodaySlot(
                    key = it.getString("key"),
                    title = it.getString("title"),
                    foldable = it.getBoolean("foldable"),
                    isOpen = it.getBoolean("isOpen"),
                    foldedSummary = optStr(it, "foldedSummary"),
                    foldedSpoken = optStr(it, "foldedSpoken"),
                    showLessLabel = it.getString("showLessLabel"),
                    openHint = it.getString("openHint")
                )
            },
            hero = optObj(d, "hero")?.let(::parseHero),
            stepsNow = optObj(d, "stepsNow")?.let(::parseStepsNow),
            yourDay = optObj(d, "yourDay")?.let(::parseYourDay),
            tonight = optObj(d, "tonight")?.let {
                TodayTonight(
                    title = it.getString("title"),
                    bedWindow = it.getString("bedWindow"),
                    caption = it.getString("caption"),
                    spoken = it.getString("spoken")
                )
            },
            tonightBattery = optObj(d, "tonightBattery")?.let {
                TodayBatteryRow(title = it.getString("title"), line = it.getString("line"))
            },
            nightPage = optObj(d, "nightPage")?.let {
                TodayNightPage(
                    title = it.getString("title"),
                    line = it.getString("line"),
                    wakeTitle = it.getString("wakeTitle"),
                    wakeLine = it.getString("wakeLine"),
                    batteryTitle = it.getString("batteryTitle"),
                    batteryLine = optStr(it, "batteryLine"),
                    showNumbersLabel = it.getString("showNumbersLabel")
                )
            },
            nudges = mapObjects(d.optJSONArray("nudges")) {
                TodayNudge(
                    id = it.getString("id"),
                    symbol = it.getString("symbol"),
                    message = it.getString("message")
                )
            },
            drift = optObj(d, "drift")?.let {
                TodayDrift(
                    title = it.optString("title", "Your last few nights"),
                    headline = it.getString("headline"),
                    whatChangedTitle = it.optString("whatChangedTitle", "What changed"),
                    signals = stringList(it.optJSONArray("signals")),
                    comparisonNote = it.optString(
                        "comparisonNote",
                        "Compared with your own usual from the 4 weeks before. Not a medical device."
                    ),
                    doctorLine = optStr(it, "doctorLine"),
                    spoken = it.getString("spoken")
                )
            },
            scoreRevision = optObj(d, "scoreRevision")?.let { r ->
                TodayScoreRevision(
                    day = r.getString("day"),
                    headline = r.getString("headline"),
                    reasonLine = r.getString("reasonLine"),
                    sheetTitle = r.getString("sheetTitle"),
                    measurementHeader = r.getString("measurementHeader"),
                    previousHeader = r.getString("previousHeader"),
                    updatedHeader = r.getString("updatedHeader"),
                    rows = mapObjects(r.optJSONArray("rows")) { row ->
                        TodayScoreRevisionRow(
                            label = row.getString("label"),
                            previousValue = row.getString("previousValue"),
                            updatedValue = row.getString("updatedValue")
                        )
                    },
                    caption = r.getString("caption"),
                    accessibilityHint = r.getString("accessibilityHint")
                )
            },
            scoreCards = scoreCardsMap,
            lastNight = optObj(d, "lastNight")?.let(::parseLastNight),
            vitals = optObj(d, "vitals")?.let(::parseVitals),
            activity = optObj(d, "activity")?.let(::parseActivity),
            throughTheDay = optObj(d, "throughTheDay")?.let(::parseThroughTheDay),
            ringBattery = optObj(d, "ringBattery")?.let(EngineJsonParser::parseRingBattery),
            explainers = explainersMap,
            footerLines = stringList(d.optJSONArray("footerLines"))
        )
    }

    private fun parseHero(o: JSONObject) = TodayHero(
        heading = o.getString("heading"),
        scores = mapObjects(o.optJSONArray("scores")) { s ->
            TodayHeroScore(
                title = s.getString("title"),
                score = optInt(s, "score"),
                displayValue = s.getString("displayValue"),
                colorKey = s.getString("colorKey"),
                band = s.getString("band"),
                bandKind = s.getString("bandKind"),
                inProgress = s.getBoolean("inProgress"),
                stepsSoFarText = optStr(s, "stepsSoFarText"),
                stepsSoFarCaption = optStr(s, "stepsSoFarCaption"),
                leadLine = optStr(s, "leadLine"),
                shortUsualLine = optStr(s, "shortUsualLine"),
                explainerId = s.getString("explainerId"),
                explainerCurrent = optStr(s, "explainerCurrent"),
                comparisonLines = stringList(s.optJSONArray("comparisonLines")),
                spokenLabel = s.optString("spokenLabel", "${s.getString("title")} ${s.getString("displayValue")}")
            )
        },
        ambientMood = optStr(o, "ambientMood"),
        isPersonalBest = o.getBoolean("isPersonalBest"),
        personalBestLine = optStr(o, "personalBestLine"),
        dayLine = optStr(o, "dayLine"),
        leadPoints = optObj(o, "leadPoints")?.let(::parseScorePoints),
        vitalsStrip = mapObjects(o.optJSONArray("vitalsStrip"), ::parseVital),
        noteFirstSentence = optStr(o, "noteFirstSentence"),
        noteFullText = optStr(o, "noteFullText"),
        noteAuthor = optStr(o, "noteAuthor"),
        calibratingShort = optStr(o, "calibratingShort"),
        calibratingFull = optStr(o, "calibratingFull"),
        spokenLabel = o.getString("spokenLabel")
    )

    private fun parseScorePoints(o: JSONObject) = TodayScorePoints(
        title = o.getString("title"),
        colorKey = o.getString("colorKey"),
        score = o.getInt("score"),
        totalLine = o.getString("totalLine"),
        summary = o.getString("summary"),
        usualDetail = optStr(o, "usualDetail"),
        notComparedDetail = optStr(o, "notComparedDetail"),
        insight = o.getString("insight"),
        footer = o.optString("footer", ""),
        rows = mapObjects(o.optJSONArray("rows")) { r ->
            TodayScorePointRow(
                name = r.getString("name"),
                label = r.getString("label"),
                value = r.getInt("value"),
                available = r.getInt("available"),
                earned = r.getInt("earned"),
                line = r.getString("line"),
                spoken = r.getString("spoken")
            )
        }
    )

    private fun parseScoreDetail(o: JSONObject) = TodayScoreDetail(
        title = o.getString("title"),
        score = optInt(o, "score"),
        colorKey = o.getString("colorKey"),
        label = o.getString("label"),
        inProgress = o.getBoolean("inProgress"),
        confidenceLine = optStr(o, "confidenceLine"),
        insight = o.getString("insight"),
        shownContributors = mapObjects(o.optJSONArray("shownContributors"), ::parseContributor),
        restContributors = mapObjects(o.optJSONArray("restContributors"), ::parseContributor),
        methodTitle = optStr(o, "methodTitle"),
        methodParagraphs = stringList(o.optJSONArray("methodParagraphs"))
    )

    private fun parseContributor(o: JSONObject) = TodayContributor(
        name = o.getString("name"),
        label = o.getString("label"),
        value = o.getInt("value"),
        tone = o.getString("tone"),
        note = optStr(o, "note"),
        spoken = o.getString("spoken")
    )

    private fun parseStepsNow(o: JSONObject) = TodayStepsNow(
        title = o.getString("title"),
        stepsValue = o.getString("stepsValue"),
        hasReadToday = o.getBoolean("hasReadToday"),
        paceLine = optStr(o, "paceLine"),
        trackLine = optStr(o, "trackLine"),
        emptyPaceLine = optStr(o, "emptyPaceLine"),
        readLine = optStr(o, "readLine"),
        activeHoursText = optStr(o, "activeHoursText"),
        activeHoursLabel = optStr(o, "activeHoursLabel"),
        ribbon = optObj(o, "ribbon")?.let { r ->
            TodayDayRibbon(
                todayPoints = mapObjects(r.optJSONArray("todayPoints")) {
                    TodayChartXY(it.getDouble("x"), it.getDouble("y"))
                },
                usualPoints = mapObjects(r.optJSONArray("usualPoints")) {
                    TodayChartXY(it.getDouble("x"), it.getDouble("y"))
                },
                throughHour = r.getInt("throughHour"),
                scale = r.getInt("scale"),
                todayPeakHour = optInt(r, "todayPeakHour"),
                todayPeakLabel = optStr(r, "todayPeakLabel"),
                usualPeakAheadHour = optInt(r, "usualPeakAheadHour"),
                usualAheadLabel = optStr(r, "usualAheadLabel"),
                axisLabels = parseTicks(r.optJSONArray("axisLabels")),
                spokenSummary = r.getString("spokenSummary")
            )
        }
    )

    private fun parseYourDay(o: JSONObject) = TodayYourDay(
        title = o.getString("title"),
        hasReadToday = o.getBoolean("hasReadToday"),
        stepsValue = o.getString("stepsValue"),
        stepsUnit = optStr(o, "stepsUnit"),
        emptyLine = optStr(o, "emptyLine"),
        paceLine = optStr(o, "paceLine"),
        activeHoursText = optStr(o, "activeHoursText"),
        activeHoursLabel = optStr(o, "activeHoursLabel"),
        activityValue = optStr(o, "activityValue"),
        activityLabel = optStr(o, "activityLabel"),
        activityInProgress = o.getBoolean("activityInProgress")
    )

    private fun parseLastNight(o: JSONObject) = TodayLastNight(
        title = o.getString("title"),
        inBedLine = optStr(o, "inBedLine"),
        hasNight = o.getBoolean("hasNight"),
        stagesUnreadableLine = optStr(o, "stagesUnreadableLine"),
        partialUnreadableLine = optStr(o, "partialUnreadableLine"),
        asleepText = optStr(o, "asleepText"),
        hypnogram = optObj(o, "hypnogram")?.let { h ->
            TodayHypnogram(
                domainMinutes = h.getDouble("domainMinutes"),
                spans = mapObjects(h.optJSONArray("spans")) { s ->
                    TodaySleepSpan(
                        stage = s.getString("stage"),
                        row = s.getDouble("row"),
                        startMinute = s.getDouble("startMinute"),
                        drawnEndMinute = s.getDouble("drawnEndMinute")
                    )
                },
                connectors = mapObjects(h.optJSONArray("connectors")) { c ->
                    TodaySleepConnector(
                        minute = c.getDouble("minute"),
                        fromRow = c.getDouble("fromRow"),
                        toRow = c.getDouble("toRow")
                    )
                },
                xTicks = parseTicks(h.optJSONArray("xTicks")),
                caption = h.getString("caption"),
                spokenSummary = h.getString("spokenSummary"),
                explainerId = h.getString("explainerId")
            )
        },
        stages = mapObjects(o.optJSONArray("stages")) { st ->
            TodayStageTotal(
                stage = st.getString("stage"),
                label = st.getString("label"),
                durationText = st.getString("durationText"),
                targetText = st.getString("targetText"),
                onTarget = st.getBoolean("onTarget")
            )
        },
        correctedLine = optStr(o, "correctedLine"),
        canCorrectSleepTimes = o.optBoolean("canCorrectSleepTimes", false),
        correctSleepTimesLabel = o.optString("correctSleepTimesLabel", "Correct the sleep times"),
        isCorrected = o.optBoolean("isCorrected", false),
        emptyNightMessage = o.getString("emptyNightMessage"),
        sleepBalance = optObj(o, "sleepBalance")?.let { b ->
            TodaySleepBalance(
                debtTitle = b.getString("debtTitle"),
                debtValue = optStr(b, "debtValue"),
                debtCaption = b.getString("debtCaption"),
                regularityTitle = b.getString("regularityTitle"),
                regularityValue = optStr(b, "regularityValue"),
                regularityCaption = b.getString("regularityCaption"),
                spokenSummary = b.getString("spokenSummary"),
                picture = optObj(b, "picture")?.let { p ->
                    val arr = p.optJSONArray("barsHours")
                    val bars = ArrayList<Double?>()
                    if (arr != null) {
                        for (i in 0 until arr.length()) {
                            bars.add(if (arr.isNull(i)) null else arr.getDouble(i))
                        }
                    }
                    TodaySleepNightsPicture(
                        title = p.getString("title"),
                        barsHours = bars,
                        needHours = p.getDouble("needHours"),
                        topHours = p.getDouble("topHours"),
                        yTicks = parseTicks(p.optJSONArray("yTicks")),
                        caption = p.getString("caption"),
                        spokenSummary = p.getString("spokenSummary")
                    )
                },
                shortUsualHint = optStr(b, "shortUsualHint")
            )
        },
        tonightBedtime = optObj(o, "tonightBedtime")?.let { bt ->
            TodayBedtimeModule(
                title = bt.getString("title"),
                value = bt.getString("value"),
                caption = bt.getString("caption"),
                spoken = bt.getString("spoken")
            )
        },
        overnightHR = parseOvernightHR(o.getJSONObject("overnightHR"))
    )

    private fun parseOvernightHR(o: JSONObject) = TodayOvernightHR(
        title = o.getString("title"),
        valueText = optStr(o, "valueText"),
        curveSentence = optStr(o, "curveSentence"),
        emptyMessage = o.getString("emptyMessage"),
        domainMinutes = o.getDouble("domainMinutes"),
        yMin = o.getDouble("yMin"),
        yMax = o.getDouble("yMax"),
        yTicks = parseTicks(o.optJSONArray("yTicks")),
        xTicks = parseTicks(o.optJSONArray("xTicks")),
        points = mapObjects(o.optJSONArray("points"), ::parseSeriesPoint),
        lowestPoint = optObj(o, "lowestPoint")?.let(::parseSeriesPoint),
        lowestLabel = optStr(o, "lowestLabel"),
        usualMean = optDouble(o, "usualMean"),
        usualKeyText = optStr(o, "usualKeyText"),
        usualKeySpoken = optStr(o, "usualKeySpoken"),
        caption = o.getString("caption"),
        spokenSummary = o.getString("spokenSummary"),
        explainerId = o.getString("explainerId")
    )

    private fun parseVitals(o: JSONObject) = TodayVitals(
        title = o.getString("title"),
        allMissing = o.getBoolean("allMissing"),
        allCalibrating = o.getBoolean("allCalibrating"),
        calibratingBanner = optStr(o, "calibratingBanner"),
        emptyMessage = o.getString("emptyMessage"),
        rows = mapObjects(o.optJSONArray("rows"), ::parseVital),
        caption = o.getString("caption")
    )

    private fun parseVital(o: JSONObject) = TodayVital(
        kind = o.getString("kind"),
        label = o.getString("label"),
        shortLabel = o.getString("shortLabel"),
        valueText = optStr(o, "valueText"),
        unitText = o.getString("unitText"),
        missingText = o.getString("missingText"),
        comparisonText = o.getString("comparisonText"),
        tone = o.getString("tone"),
        arrowDirection = optStr(o, "arrowDirection"),
        shortDelta = optStr(o, "shortDelta"),
        why = o.getString("why"),
        isCalibrating = o.getBoolean("isCalibrating"),
        spoken = o.getString("spoken"),
        explainerId = o.getString("explainerId")
    )

    private fun parseActivity(o: JSONObject) = TodayActivity(
        title = o.getString("title"),
        hasSteps = o.getBoolean("hasSteps"),
        stepsText = optStr(o, "stepsText"),
        targetSuffix = optStr(o, "targetSuffix"),
        barPercent = optInt(o, "barPercent"),
        isWellPast = o.getBoolean("isWellPast"),
        wellPastLine = optStr(o, "wellPastLine"),
        detailsLine = optStr(o, "detailsLine"),
        stepPaceLine = optStr(o, "stepPaceLine"),
        cardioOrTargetLine = optStr(o, "cardioOrTargetLine"),
        asOfLine = optStr(o, "asOfLine"),
        emptyMessage = o.getString("emptyMessage"),
        hourlyChart = optObj(o, "hourlyChart")?.let { h ->
            val arr = h.optJSONArray("hourlySteps")
            val steps = ArrayList<Int>()
            if (arr != null) {
                for (i in 0 until arr.length()) steps.add(arr.getInt(i))
            }
            TodayHourlySteps(
                title = h.getString("title"),
                busiestTitle = optStr(h, "busiestTitle"),
                hourlySteps = steps,
                yMax = h.getDouble("yMax"),
                yTicks = parseTicks(h.optJSONArray("yTicks")),
                xTicks = parseTicks(h.optJSONArray("xTicks")),
                nowHour = optDouble(h, "nowHour"),
                unsyncedStartHour = optDouble(h, "unsyncedStartHour"),
                unsyncedEndHour = optDouble(h, "unsyncedEndHour"),
                caption = h.getString("caption"),
                spokenSummary = h.getString("spokenSummary"),
                explainerId = h.getString("explainerId")
            )
        }
    )

    private fun parseThroughTheDay(o: JSONObject) = TodayThroughTheDay(
        title = o.getString("title"),
        emptyMessage = o.getString("emptyMessage"),
        series = mapObjects(o.optJSONArray("series")) { s ->
            TodayIntradaySeries(
                title = s.getString("title"),
                colorKey = s.getString("colorKey"),
                unit = s.getString("unit"),
                decimals = s.getInt("decimals"),
                latestText = s.getString("latestText"),
                yMin = s.getDouble("yMin"),
                yMax = s.getDouble("yMax"),
                yTicks = parseTicks(s.optJSONArray("yTicks")),
                xTicks = parseTicks(s.optJSONArray("xTicks")),
                points = mapObjects(s.optJSONArray("points"), ::parseSeriesPoint),
                caption = s.getString("caption"),
                spokenSummary = s.getString("spokenSummary"),
                explainerId = s.getString("explainerId")
            )
        }
    )

    private fun parseSeriesPoint(o: JSONObject) = TodaySeriesPoint(
        x = o.getDouble("x"),
        y = o.getDouble("y"),
        segment = o.getInt("segment"),
        clock = o.getString("clock"),
        valueText = o.getString("valueText")
    )

    private fun parseTicks(arr: JSONArray?): List<TodayAxisTick> = mapObjects(arr) {
        TodayAxisTick(position = it.getDouble("position"), label = it.getString("label"))
    }

    private fun parseExplainer(o: JSONObject) = TodayExplainer(
        id = o.getString("id"),
        title = o.getString("title"),
        colorKey = o.getString("colorKey"),
        sections = mapObjects(o.optJSONArray("sections")) { s ->
            TodayExplainerSection(
                heading = s.getString("heading"),
                lines = mapObjects(s.optJSONArray("lines")) { l ->
                    TodayExplainerLine(text = l.getString("text"), isBullet = l.getBoolean("isBullet"))
                }
            )
        },
        footer = o.getString("footer")
    )

    private inline fun <T> mapObjects(arr: JSONArray?, transform: (JSONObject) -> T): List<T> {
        if (arr == null) return emptyList()
        val out = ArrayList<T>(arr.length())
        for (i in 0 until arr.length()) {
            out.add(transform(arr.getJSONObject(i)))
        }
        return out
    }

    private fun stringList(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        val out = ArrayList<String>(arr.length())
        for (i in 0 until arr.length()) {
            out.add(arr.getString(i))
        }
        return out
    }

    private fun optStr(o: JSONObject, k: String): String? =
        if (!o.has(k) || o.isNull(k)) null else o.getString(k)

    private fun optInt(o: JSONObject, k: String): Int? =
        if (!o.has(k) || o.isNull(k)) null else o.getInt(k)

    private fun optDouble(o: JSONObject, k: String): Double? =
        if (!o.has(k) || o.isNull(k)) null else o.getDouble(k)

    private fun optObj(o: JSONObject, k: String): JSONObject? =
        if (!o.has(k) || o.isNull(k)) null else o.optJSONObject(k)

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
            EngineResult.Failure(EngineError("invalid_json", e.message ?: "Could not parse Today JSON."))
        }
    }
}
