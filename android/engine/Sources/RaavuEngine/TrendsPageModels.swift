import Foundation

/// Immutable JSON payload contract returned by `nativeTrendsPage(...)`.
/// Every word, trend scale, band, scrub readout, Last-week summary, weekend sleep comparison,
/// data-coverage cell explanation, and TalkBack sentence is pre-formatted in Swift
/// (`RingDiaryCore` + `RingKit` + `android/engine`) so Kotlin only lays out charts and cards.
public struct TrendsPageSnapshot: Codable, Equatable, Sendable {
    public let snapshotGeneration: Int64
    /// Nil for a normal Trends page; otherwise `"no_data_yet"`, `"first_sync_running"`,
    /// `"newer_version"`, `"cannot_open_data"`, or `"privacy_mode"`.
    public let emptyState: String?
    public let emptyTitle: String?
    public let emptyMessage: String?
    public let emptyDetail: String?
    public let emptySpinning: Bool
    public let privacyCover: PrivacyCoverPayload?
    public let stressAndStepsTitle: String

    public let todayIso: String
    public let rangeDays: Int
    public let hasData: Bool
    public let headerTitle: String
    public let headerSubtitle: String?
    public let showUpdating: Bool
    public let syncProblemText: String?

    public let weekReview: WeekReviewPayload?
    public let dayLabels: [String]
    public let scores: TrendsScoresPayload?
    public let recovery: [TrendsMetricChartPayload]
    public let stress: TrendsMetricChartPayload?
    public let steps: TrendsStepsChartPayload?
    public let weekendSleep: WeekendSleepPayload?
    public let dataCoverage: DataCoveragePayload?
    public let ringBattery: RingBatteryPayload?
    public let explainers: [String: TodayExplainerPayload]
    public let footerLines: [String]
}

// MARK: - Last Week (WeekReviewCard)

public struct WeekReviewRowPayload: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let value: String
    public let caption: String
    public let spoken: String
}

public struct WeekReviewPayload: Codable, Equatable, Sendable {
    public let title: String
    public let rangeLabel: String
    public let weekStart: String
    public let weekEnd: String
    public let settled: Bool
    public let enoughDays: Bool
    public let waitingText: String
    public let notEnoughText: String
    public let headline: String
    public let mainRows: [WeekReviewRowPayload]
    public let moreTitle: String
    public let moreRows: [WeekReviewRowPayload]
    public let coverage: String
    public let caption: String
    public let shouldMarkSeen: Bool
}

// MARK: - Trends Charts (Scores, Recovery, Stress, Steps)

public struct TrendPointPayload: Codable, Equatable, Sendable {
    public let dayIndex: Int
    public let label: String
    public let value: Double
    public let segment: Int
}

public struct TrendBandPointPayload: Codable, Equatable, Sendable {
    public let dayIndex: Int
    public let label: String
    public let low: Double
    public let high: Double
    public let segment: Int
}

public struct TrendsScoreRowPayload: Codable, Equatable, Sendable {
    public let title: String
    public let colorKey: String
    public let explainerId: String
    public let showsXAxis: Bool
    public let inProgress: Bool
    public let points: [TrendPointPayload]
    public let todayDotIndex: Int?
    public let todayDotValue: Double?
    public let yMin: Double
    public let yMax: Double
    public let yTicks: [TodayAxisTickPayload]
    public let defaultValueText: String?
    /// Pre-formatted scrub header value for each index in `dayLabels` (e.g. `"14 Nov · 82"` or `"16 Nov · 7 so far"`).
    public let scrubValueTexts: [String]
    public let emptyMessage: String
    public let spokenLabel: String
    public let spokenSummary: String
}

public struct TrendsScoresPayload: Codable, Equatable, Sendable {
    public let title: String
    public let allEmpty: Bool
    public let emptyMessage: String
    public let rows: [TrendsScoreRowPayload]
    public let caption: String
}

public struct TrendsMetricChartPayload: Codable, Equatable, Sendable {
    public let title: String
    public let colorKey: String
    public let explainerId: String
    public let points: [TrendPointPayload]
    public let bands: [TrendBandPointPayload]
    public let yMin: Double
    public let yMax: Double
    public let yTicks: [TodayAxisTickPayload]
    public let defaultValueText: String?
    /// Pre-formatted scrub header value for each index in `dayLabels`.
    public let scrubValueTexts: [String]
    public let caption: String
    public let emptyMessage: String
    public let spokenLabel: String
    public let spokenSummary: String
}

public struct TrendsStepBarPayload: Codable, Equatable, Sendable {
    public let dayIndex: Int
    public let label: String
    public let steps: Int
    public let faded: Bool
}

public struct TrendsStepsChartPayload: Codable, Equatable, Sendable {
    public let title: String
    public let explainerId: String
    public let bars: [TrendsStepBarPayload]
    public let goalSteps: Double
    public let yMax: Double
    public let yTicks: [TodayAxisTickPayload]
    public let defaultValueText: String?
    /// Pre-formatted scrub header value for each index in `dayLabels`.
    public let scrubValueTexts: [String]
    public let caption: String
    public let emptyMessage: String
    public let spokenLabel: String
    public let spokenSummary: String
}

// MARK: - Weekend vs Weekday Sleep & Data Coverage

public struct WeekendSleepPayload: Codable, Equatable, Sendable {
    public let title: String
    public let summaryLine: String
    public let weekdayBedtime: String
    public let weekendBedtime: String
    public let weekdayWake: String
    public let weekendWake: String
    public let durationLabel: String
    public let weekdayDuration: String
    public let weekendDuration: String
    public let caption: String
}

public struct DataCoverageDayHeaderPayload: Codable, Equatable, Sendable {
    public let iso: String
    public let weekdayShort: String
}

public struct DataCoverageCellPayload: Codable, Equatable, Sendable {
    public let id: String
    /// `"recorded"`, `"partial"`, or `"missing"`.
    public let state: String
    public let accessibilityLabel: String
    public let explanation: String
}

public struct DataCoverageRowPayload: Codable, Equatable, Sendable {
    public let metricLabel: String
    public let cells: [DataCoverageCellPayload]
}

public struct DataCoveragePayload: Codable, Equatable, Sendable {
    public let title: String
    public let summaryLine: String
    public let dayHeaders: [DataCoverageDayHeaderPayload]
    public let rows: [DataCoverageRowPayload]
    public let defaultCaption: String
}

/// Response payload for `nativeMarkWeekSeen(...)`.
public struct MarkWeekSeenPayload: Codable, Equatable, Sendable {
    public let weekEnd: String
    public let saved: Bool
}
