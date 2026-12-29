import Foundation

/// Immutable JSON payload contract returned by `nativeTodayPage(...)`.
/// Every string, card order, fold summary, axis label, and accessibility sentence is pre-formatted
/// in Swift (`RingDiaryCore` + `RingKit` + `android/engine`) so Kotlin lays out values and formats
/// nothing that `RingDiaryCore` already formats.
public struct TodayPageSnapshot: Codable, Equatable, Sendable {
    /// Strictly increasing generation counter so older async responses never replace newer ones.
    public let snapshotGeneration: Int64
    /// Nil for a normal dashboard page; otherwise `"no_ring"`, `"first_sync_running"`, `"no_data_yet"`,
    /// `"newer_version"`, `"cannot_open_data"`, or `"privacy_mode"`.
    public let emptyState: String?
    public let emptyTitle: String?
    public let emptyMessage: String?
    public let emptyDetail: String?
    public let emptySpinning: Bool
    public let emptyActionLabel: String?
    public let emptySecondaryActionLabel: String?
    public let privacyCover: PrivacyCoverPayload?
    public let compactDashboard: Bool

    public let sqliteVersion: String
    public let calibrating: Bool
    public let readinessNights: Int
    public let use24HourClock: Bool
    public let momentSleepNeedMinutes: Int?

    public let todayIso: String
    public let selectedIso: String
    public let selectedLongDay: String
    public let isToday: Bool
    public let hasData: Bool
    public let availableDays: [TodayDayChoicePayload]

    public let headerTitle: String
    public let barTitle: String
    public let headerSubtitle: String?
    public let canJumpToToday: Bool
    /// `"morning"`, `"day"`, `"evening"`, `"night"`, or `nil` for fixed/past-day order.
    public let moment: String?
    public let nightPageDefault: Bool
    public let momentSymbol: String?
    public let momentGlow: String?
    public let showUpdating: Bool
    public let syncProblemText: String?

    public let heroFolds: Bool
    public let morningFoldTitle: String
    public let morningFoldLine: String?
    public let backToNightLabel: String

    /// Ordered card slots for the current moment (left-out 0.7.5 features omitted).
    public let slots: [TodaySlotPayload]

    public let hero: TodayHeroPayload?
    public let stepsNow: TodayStepsNowPayload?
    public let yourDay: TodayYourDayPayload?
    public let tonight: TodayTonightPayload?
    public let tonightBattery: TodayBatteryRowPayload?
    public let nightPage: TodayNightPagePayload?
    public let nudges: [TodayNudgePayload]
    public let drift: TodayDriftPayload?
    public let scoreRevision: TodayScoreRevisionPayload?
    public let scoreCards: [String: TodayScoreDetailPayload]
    public let lastNight: TodayLastNightPayload?
    public let vitals: TodayVitalsPayload?
    public let activity: TodayActivityPayload?
    public let throughTheDay: TodayThroughTheDayPayload?
    public let ringBattery: RingBatteryPayload?
    public let explainers: [String: TodayExplainerPayload]
    public let footerLines: [String]
}

public struct CardFoldPayload: Codable, Equatable, Sendable {
    public let cardKey: String
    public let isOpen: Bool
    public let openCards: [String]
}

public struct TodayDayChoicePayload: Codable, Equatable, Sendable {
    public let iso: String
    public let title: String
    public let longDay: String
}

public struct TodaySlotPayload: Codable, Equatable, Sendable {
    /// Slot identifier matching `TodayMoment.Slot.rawValue` (`hero`, `stepsNow`, `yourDay`,
    /// `lightsOut`, `battery`, `nudges`, `drift`, `Readiness`, `Sleep`, `Activity`, `night`,
    /// `vitals`, `activity`, `day`).
    public let key: String
    public let title: String
    public let foldable: Bool
    public let isOpen: Bool
    public let foldedSummary: String?
    public let foldedSpoken: String?
    public let showLessLabel: String
    public let openHint: String
}

// MARK: - Hero & Scores

public struct TodayHeroPayload: Codable, Equatable, Sendable {
    public let heading: String
    public let scores: [TodayHeroScorePayload]
    /// Ambient mood (`"warm"`, `"calm"`, `"soft"`, `"evening"`, or `nil`).
    public let ambientMood: String?
    public let isPersonalBest: Bool
    public let personalBestLine: String?
    public let dayLine: String?
    public let leadPoints: TodayScorePointsPayload?
    public let vitalsStrip: [TodayVitalPayload]
    public let noteFirstSentence: String?
    public let noteFullText: String?
    public let noteAuthor: String?
    public let calibratingShort: String?
    public let calibratingFull: String?
    public let spokenLabel: String
}

public struct TodayHeroScorePayload: Codable, Equatable, Sendable {
    public let title: String
    public let score: Int?
    public let displayValue: String
    public let colorKey: String
    public let band: String
    /// `"good"`, `"fair"`, `"low"`, or `"none"`.
    public let bandKind: String
    public let inProgress: Bool
    public let stepsSoFarText: String?
    public let stepsSoFarCaption: String?
    public let leadLine: String?
    public let shortUsualLine: String?
    public let explainerId: String
    public let explainerCurrent: String?
    public let comparisonLines: [String]
    public let spokenLabel: String
}

public struct TodayScorePointsPayload: Codable, Equatable, Sendable {
    public let title: String
    public let colorKey: String
    public let score: Int
    public let totalLine: String
    public let summary: String
    public let usualDetail: String?
    public let notComparedDetail: String?
    public let insight: String
    public let footer: String
    public let rows: [TodayScorePointRowPayload]
}

public struct TodayScorePointRowPayload: Codable, Equatable, Sendable {
    public let name: String
    public let label: String
    public let value: Int
    public let available: Int
    public let earned: Int
    public let line: String
    public let spoken: String
}

public struct TodayScoreDetailPayload: Codable, Equatable, Sendable {
    public let title: String
    public let score: Int?
    public let colorKey: String
    public let label: String
    public let inProgress: Bool
    public let confidenceLine: String?
    public let insight: String
    public let shownContributors: [TodayContributorPayload]
    public let restContributors: [TodayContributorPayload]
    public let methodTitle: String?
    public let methodParagraphs: [String]
}

public struct TodayContributorPayload: Codable, Equatable, Sendable {
    public let name: String
    public let label: String
    public let value: Int
    /// `"good"`, `"fair"`, or `"low"`.
    public let tone: String
    public let note: String?
    public let spoken: String
}

// MARK: - Moment Cards

public struct TodayStepsNowPayload: Codable, Equatable, Sendable {
    public let title: String
    public let stepsValue: String
    public let hasReadToday: Bool
    public let paceLine: String?
    public let trackLine: String?
    public let emptyPaceLine: String?
    public let readLine: String?
    public let activeHoursText: String?
    public let activeHoursLabel: String?
    public let ribbon: TodayDayRibbonPayload?
}

public struct TodayDayRibbonPayload: Codable, Equatable, Sendable {
    public let todayPoints: [TodayChartXYPayload]
    public let usualPoints: [TodayChartXYPayload]
    public let throughHour: Int
    public let scale: Int
    public let todayPeakHour: Int?
    public let todayPeakLabel: String?
    public let usualPeakAheadHour: Int?
    public let usualAheadLabel: String?
    public let axisLabels: [TodayAxisTickPayload]
    public let spokenSummary: String
}

public struct TodayYourDayPayload: Codable, Equatable, Sendable {
    public let title: String
    public let hasReadToday: Bool
    public let stepsValue: String
    public let stepsUnit: String?
    public let emptyLine: String?
    public let paceLine: String?
    public let activeHoursText: String?
    public let activeHoursLabel: String?
    public let activityValue: String?
    public let activityLabel: String?
    public let activityInProgress: Bool
}

public struct TodayTonightPayload: Codable, Equatable, Sendable {
    public let title: String
    public let bedWindow: String
    public let caption: String
    public let spoken: String
}

public struct TodayBatteryRowPayload: Codable, Equatable, Sendable {
    public let title: String
    public let line: String
}

public struct TodayNightPagePayload: Codable, Equatable, Sendable {
    public let title: String
    public let line: String
    public let wakeTitle: String
    public let wakeLine: String
    public let batteryTitle: String
    public let batteryLine: String?
    public let showNumbersLabel: String
}

public struct TodayNudgePayload: Codable, Equatable, Sendable {
    public let id: String
    public let symbol: String
    public let message: String
}

public struct TodayDriftPayload: Codable, Equatable, Sendable {
    public let title: String
    public let headline: String
    public let whatChangedTitle: String
    public let signals: [String]
    public let doctorLine: String?
    public let comparisonNote: String
    public let spoken: String
}

public struct TodayScoreRevisionRowPayload: Codable, Equatable, Sendable {
    public let label: String
    public let previousValue: String
    public let updatedValue: String
}

public struct TodayScoreRevisionPayload: Codable, Equatable, Sendable {
    public let day: String
    public let headline: String
    public let reasonLine: String
    public let sheetTitle: String
    public let measurementHeader: String
    public let previousHeader: String
    public let updatedHeader: String
    public let rows: [TodayScoreRevisionRowPayload]
    public let caption: String
    public let accessibilityHint: String
}

// MARK: - Last Night

public struct TodayLastNightPayload: Codable, Equatable, Sendable {
    public let title: String
    public let inBedLine: String?
    public let hasNight: Bool
    public let stagesUnreadableLine: String?
    public let partialUnreadableLine: String?
    public let asleepText: String?
    public let hypnogram: TodayHypnogramPayload?
    public let stages: [TodayStageTotalPayload]
    public let correctedLine: String?
    public let canCorrectSleepTimes: Bool
    public let correctSleepTimesLabel: String
    public let isCorrected: Bool
    public let emptyNightMessage: String
    public let sleepBalance: TodaySleepBalancePayload?
    public let tonightBedtime: TodayBedtimeModulePayload?
    public let overnightHR: TodayOvernightHRPayload
}

public struct TodayHypnogramPayload: Codable, Equatable, Sendable {
    /// Domain in fractional minutes since the night's domain start (`0 ... domainMinutes`).
    public let domainMinutes: Double
    public let spans: [TodaySleepSpanPayload]
    public let connectors: [TodaySleepConnectorPayload]
    public let xTicks: [TodayAxisTickPayload]
    public let caption: String
    public let spokenSummary: String
    public let explainerId: String
}

public struct TodaySleepSpanPayload: Codable, Equatable, Sendable {
    /// `"deep"`, `"rem"`, `"light"`, or `"awake"`.
    public let stage: String
    /// Row index: Deep=0, Light=1, REM=2, Awake=3.
    public let row: Double
    public let startMinute: Double
    public let drawnEndMinute: Double
}

public struct TodaySleepConnectorPayload: Codable, Equatable, Sendable {
    public let minute: Double
    public let fromRow: Double
    public let toRow: Double
}

public struct TodayStageTotalPayload: Codable, Equatable, Sendable {
    public let stage: String
    public let label: String
    public let durationText: String
    public let targetText: String
    public let onTarget: Bool
}

public struct TodaySleepBalancePayload: Codable, Equatable, Sendable {
    public let debtTitle: String
    public let debtValue: String?
    public let debtCaption: String
    public let regularityTitle: String
    public let regularityValue: String?
    public let regularityCaption: String
    public let spokenSummary: String
    public let picture: TodaySleepNightsPicturePayload?
    public let shortUsualHint: String?
}

public struct TodaySleepNightsPicturePayload: Codable, Equatable, Sendable {
    public let title: String
    public let barsHours: [Double?]
    public let needHours: Double
    public let topHours: Double
    public let yTicks: [TodayAxisTickPayload]
    public let caption: String
    public let spokenSummary: String
}

public struct TodayBedtimeModulePayload: Codable, Equatable, Sendable {
    public let title: String
    public let value: String
    public let caption: String
    public let spoken: String
}

public struct TodayOvernightHRPayload: Codable, Equatable, Sendable {
    public let title: String
    public let valueText: String?
    public let curveSentence: String?
    public let emptyMessage: String
    public let domainMinutes: Double
    public let yMin: Double
    public let yMax: Double
    public let yTicks: [TodayAxisTickPayload]
    public let xTicks: [TodayAxisTickPayload]
    public let points: [TodaySeriesPointPayload]
    public let lowestPoint: TodaySeriesPointPayload?
    public let lowestLabel: String?
    public let usualMean: Double?
    public let usualKeyText: String?
    public let usualKeySpoken: String?
    public let caption: String
    public let spokenSummary: String
    public let explainerId: String
}

// MARK: - Vitals

public struct TodayVitalsPayload: Codable, Equatable, Sendable {
    public let title: String
    public let allMissing: Bool
    public let allCalibrating: Bool
    public let calibratingBanner: String?
    public let emptyMessage: String
    public let rows: [TodayVitalPayload]
    public let caption: String
}

public struct TodayVitalPayload: Codable, Equatable, Sendable {
    public let kind: String
    public let label: String
    public let shortLabel: String
    public let valueText: String?
    public let unitText: String
    public let missingText: String
    public let comparisonText: String
    /// `"better"`, `"notable"`, `"steady"`, or `"none"`.
    public let tone: String
    public let arrowDirection: String?
    public let shortDelta: String?
    public let why: String
    public let isCalibrating: Bool
    public let spoken: String
    public let explainerId: String
}

// MARK: - Activity

public struct TodayActivityPayload: Codable, Equatable, Sendable {
    public let title: String
    public let hasSteps: Bool
    public let stepsText: String?
    public let targetSuffix: String?
    public let barPercent: Int?
    public let isWellPast: Bool
    public let wellPastLine: String?
    public let detailsLine: String?
    public let stepPaceLine: String?
    public let cardioOrTargetLine: String?
    public let asOfLine: String?
    public let emptyMessage: String
    public let hourlyChart: TodayHourlyStepsPayload?
}

public struct TodayHourlyStepsPayload: Codable, Equatable, Sendable {
    public let title: String
    public let busiestTitle: String?
    public let hourlySteps: [Int]
    public let yMax: Double
    public let yTicks: [TodayAxisTickPayload]
    public let xTicks: [TodayAxisTickPayload]
    public let nowHour: Double?
    public let unsyncedStartHour: Double?
    public let unsyncedEndHour: Double?
    public let caption: String
    public let spokenSummary: String
    public let explainerId: String
}

// MARK: - Through the Day

public struct TodayThroughTheDayPayload: Codable, Equatable, Sendable {
    public let title: String
    public let emptyMessage: String
    public let series: [TodayIntradaySeriesPayload]
}

public struct TodayIntradaySeriesPayload: Codable, Equatable, Sendable {
    public let title: String
    public let colorKey: String
    public let unit: String
    public let decimals: Int
    public let latestText: String
    public let yMin: Double
    public let yMax: Double
    public let yTicks: [TodayAxisTickPayload]
    public let xTicks: [TodayAxisTickPayload]
    /// Each point has `x` in hours (`0.0 ... 24.0`), `y` in display units, `segment`, and pre-formatted `clock` & `valueText`.
    public let points: [TodaySeriesPointPayload]
    public let caption: String
    public let spokenSummary: String
    public let explainerId: String
}

// MARK: - Shared Chart Primitives & Explainers

public struct TodayChartXYPayload: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
}

public struct TodaySeriesPointPayload: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let segment: Int
    public let clock: String
    public let valueText: String
}

public struct TodayAxisTickPayload: Codable, Equatable, Sendable {
    public let position: Double
    public let label: String
}

public struct TodayExplainerPayload: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let colorKey: String
    public let sections: [TodayExplainerSectionPayload]
    public let footer: String
}

public struct TodayExplainerSectionPayload: Codable, Equatable, Sendable {
    public let heading: String
    public let lines: [TodayExplainerLinePayload]
}

public struct TodayExplainerLinePayload: Codable, Equatable, Sendable {
    public let text: String
    public let isBullet: Bool
}
