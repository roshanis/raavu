import Foundation
import XCTest
@testable import RingDiaryCore

final class DisplayPolishTests: XCTestCase {
    func testUnitsFollowThePhoneUntilThePersonPicks() {
        XCTAssertEqual(UnitSystem.phone(.us), .imperial)
        XCTAssertEqual(UnitSystem.phone(.metric), .metric)
        XCTAssertEqual(UnitSystem.phone(.uk), .metric)
        for phone in UnitSystem.allCases {
            XCTAssertEqual(UnitSystem.from(raw: nil, phone: phone), phone)
            XCTAssertEqual(UnitSystem.from(raw: "unknown", phone: phone), phone)
            XCTAssertEqual(UnitSystem.from(raw: "metric", phone: phone), .metric, "a pick wins over the phone")
            XCTAssertEqual(UnitSystem.from(raw: "imperial", phone: phone), .imperial)
        }
        XCTAssertEqual(UnitSystem.from(raw: nil), UnitSystem.phone(Locale.current.measurementSystem))
    }

    func testDifferenceInBothUnits() {
        XCTAssertEqual(UnitFormatting.differenceInBoth(celsius: 0.2), "0.2 °C (0.36 °F)")
        XCTAssertEqual(UnitFormatting.differenceInBoth(celsius: 0.15, decimals: 2), "0.15 °C (0.27 °F)")
        XCTAssertEqual(UnitFormatting.differenceInBoth(celsius: 1.0), "1.0 °C (1.8 °F)")
        XCTAssertEqual(UnitFormatting.differenceInBoth(celsius: 0.8), "0.8 °C (1.44 °F)")
        XCTAssertEqual(UnitFormatting.differenceInBoth(celsius: 0.1), "0.1 °C (0.18 °F)")
        XCTAssertEqual(UnitFormatting.differenceInBoth(celsius: 5), "5.0 °C (9.0 °F)")
    }

    func testTheCoverageCardNamesTheChosenUnit() throws {
        let day = CoverageDayInput(iso: "2026-11-15", sleepMinutes: nil, hasSleepScore: false, restingHR: nil,
                                   hrv: nil, steps: nil, temperature: 36.2)
        for (units, text) in [(UnitSystem.metric, "36.2 °C"), (.imperial, "97.2 °F")] {
            let grid = DataCoverageCalendar.build(days: [day], throughISO: "2026-11-15", windowDays: 1, units: units)
            let cell = try XCTUnwrap(grid.rows.first { $0.metric == .temperature }?.cells.last)
            XCTAssertTrue(cell.explanation.hasSuffix(": \(text) recorded."), cell.explanation)
        }
    }

    /// A dot tapped before the units change: its line is looked up again and not kept in the old unit.
    func testATappedDaysLineFollowsAChangeOfUnits() throws {
        func grid(_ units: UnitSystem, through: String = "2026-11-15") -> CoverageGrid {
            let day = CoverageDayInput(iso: "2026-11-15", sleepMinutes: nil, hasSleepScore: false, restingHR: nil,
                                       hrv: nil, steps: nil, temperature: 36.2)
            return DataCoverageCalendar.build(days: [day], throughISO: through, windowDays: 1, units: units)
        }
        let tapped = try XCTUnwrap(grid(.metric).rows.first { $0.metric == .temperature }?.cells.last).id
        XCTAssertEqual(grid(.metric).cell(id: tapped)?.explanation.contains("36.2 °C"), true)
        XCTAssertEqual(grid(.imperial).cell(id: tapped)?.explanation.contains("97.2 °F"), true)
        XCTAssertNil(grid(.imperial).cell(id: nil))
        XCTAssertNil(grid(.imperial, through: "2026-11-16").cell(id: tapped))
    }

    /// VoiceOver and the explainer's "Yours" say the unit on the screen.
    func testTheSpokenTemperatureIsInTheUnitsShown() {
        func said(_ units: UnitSystem, mean: Double? = 35.7) -> String {
            VitalComparison.spoken(.temperature, value: 36.2, mean: mean, sd: 0.1, units: units)
        }
        XCTAssertEqual(said(.metric), "Skin temperature 36.2 °C, 0.5 °C above your 14-day average 35.7.")
        XCTAssertEqual(said(.imperial), "Skin temperature 97.2 °F, 0.9 °F above your 14-day average 96.3.")
        XCTAssertEqual(said(.imperial, mean: nil), "Skin temperature 97.2 °F, still learning your 14-day average.")
        XCTAssertEqual(said(.imperial, mean: 36.2), "Skin temperature 97.2 °F, same as your 14-day average 97.2 °F.")
        XCTAssertEqual(VitalComparison.spoken(.temperature, value: nil, mean: 36, sd: nil, units: .imperial),
                       "Skin temperature, no reading yet.")
        XCTAssertEqual(VitalComparison.spoken(.hrv, value: 42, mean: 40, sd: 3, units: .imperial),
                       VitalComparison.spoken(.hrv, value: 42, mean: 40, sd: 3))
    }

    func testDistanceFormatting() {
        XCTAssertEqual(UnitFormatting.distance(meters: 6210, system: .metric), "6.21 km")
        XCTAssertEqual(UnitFormatting.distance(meters: 1609, system: .imperial), "1.00 mi")
        XCTAssertEqual(UnitFormatting.distance(meters: 6210, system: .imperial), "3.86 mi")
    }

    func testTemperatureFormattingAndDeltas() {
        XCTAssertEqual(UnitFormatting.temperature(celsius: 36.2, system: .metric), "36.2 °C")
        XCTAssertEqual(UnitFormatting.temperature(celsius: 36.2, system: .imperial), "97.2 °F")
        XCTAssertEqual(UnitFormatting.temperatureValue(celsius: 0.0, system: .imperial), 32.0, accuracy: 0.001)

        XCTAssertEqual(
            UnitFormatting.temperatureComparisonLine(valueC: 36.7, meanC: 36.2, system: .imperial),
            "0.9 °F above your 14-day average 97.2"
        )
        XCTAssertEqual(
            UnitFormatting.temperatureComparisonLine(valueC: 36.2, meanC: 36.2, system: .imperial),
            "Same as your 14-day average 97.2 °F"
        )
        XCTAssertEqual(
            UnitFormatting.temperatureComparisonLine(valueC: 36.2, meanC: nil, system: .imperial),
            VitalKind.temperature.calibrating
        )
        XCTAssertEqual(
            UnitFormatting.temperatureShortDelta(valueC: 36.7, meanC: 36.2, system: .imperial),
            "↑0.9"
        )
        XCTAssertEqual(
            UnitFormatting.temperatureShortDelta(valueC: 35.9, meanC: 36.2, system: .imperial),
            "↓0.5"
        )
        XCTAssertEqual(
            UnitFormatting.temperatureShortDelta(valueC: 36.2, meanC: 36.2, system: .imperial),
            "same"
        )
    }

    func testActivityDetailsMetricImperialAndHideCalories() {
        XCTAssertEqual(
            UnitFormatting.activityDetails(distanceM: 6210, kcal: 2140, activeHours: 7, system: .metric),
            "6.21 km · about 2,140 kcal (estimate) · 7 active hours"
        )
        XCTAssertEqual(
            UnitFormatting.activityDetails(distanceM: 6210, kcal: 2140, activeHours: 1, system: .imperial),
            "3.86 mi · about 2,140 kcal (estimate) · 1 active hour"
        )
        XCTAssertEqual(
            UnitFormatting.activityDetails(distanceM: 6210, kcal: 2140, activeHours: 7, system: .metric, hideCalories: true),
            "6.21 km · 7 active hours"
        )
    }

    func testScoreComparisonYesterdaySevenAndThirtyDay() {
        var pts: [TrendScorePoint] = []
        // 15 days from 2026-11-01 to 2026-11-15
        for day in 1...15 {
            let iso = String(format: "2026-11-%02d", day)
            // Older days (1..8) = 70, recent 7 days (9..15) = 84, yesterday (15) = 88
            let score = day == 15 ? 88 : (day >= 9 ? 84 : 70)
            pts.append(TrendScorePoint(iso: iso, score: score))
        }
        // Include today itself to confirm it is excluded from prior averages
        pts.append(TrendScorePoint(iso: "2026-11-16", score: 95))

        let comp = ScoreComparison.compute(day: "2026-11-16", points: pts)
        XCTAssertNotNil(comp)
        XCTAssertEqual(comp?.yesterday, 88)
        // Last 7 prior days (9..15): six 84s + one 88 -> 592 / 7 = 84.57 -> 85
        XCTAssertEqual(comp?.last7Average, 85)
        // All 15 prior days: eight 70s + six 84s + one 88 = 560 + 504 + 88 = 1152 / 15 = 76.8 -> 77
        XCTAssertEqual(comp?.last30Average, 77)
        XCTAssertEqual(comp?.lines, ["Yesterday: 88", "7-day average: 85", "30-day average: 77"])
    }

    func testScoreComparisonOmitsDuplicateMonthWhenHistoryShort() {
        let pts = [
            TrendScorePoint(iso: "2026-11-13", score: 78),
            TrendScorePoint(iso: "2026-11-14", score: 80),
            TrendScorePoint(iso: "2026-11-15", score: 82),
        ]
        let comp = ScoreComparison.compute(day: "2026-11-16", points: pts)
        XCTAssertEqual(comp?.yesterday, 82)
        XCTAssertEqual(comp?.last7Average, 80)
        XCTAssertNil(comp?.last30Average)
        XCTAssertEqual(comp?.lines, ["Yesterday: 82", "7-day average: 80"])
    }

    func testScoreComparisonHandlesMissingYesterdayAndEmptyHistory() {
        XCTAssertNil(ScoreComparison.compute(day: "2026-11-16", points: []))
        let pts = [
            TrendScorePoint(iso: "2026-11-12", score: 76),
            TrendScorePoint(iso: "2026-11-13", score: 80),
            TrendScorePoint(iso: "2026-11-14", score: 84),
        ]
        let comp = ScoreComparison.compute(day: "2026-11-16", points: pts)
        XCTAssertNil(comp?.yesterday)
        XCTAssertEqual(comp?.last7Average, 80)
        XCTAssertEqual(comp?.lines, ["7-day average: 80"])
    }

    func testSyncStageWordingHasCleanCalmLabels() {
        for kind in SyncStageKind.allCases {
            XCTAssertFalse(kind.label.isEmpty)
            XCTAssertFalse(kind.label.contains("—"))
            XCTAssertTrue(kind.label.hasSuffix("…"), kind.label)
        }
        XCTAssertEqual(SyncStageKind.connecting.label, "Connecting…")
        XCTAssertEqual(SyncStageKind.sleep.label, "Reading sleep…")
        XCTAssertEqual(SyncStageKind.updating.label, "Updating scores…")
    }

    func testProgressLabelCountsTheRequestBeingRead() {
        // Eleven requests done of 33: the twelfth is being read.
        XCTAssertEqual(SyncStageKind.progressLabel(.hrv, done: 11, of: 33), "Reading HRV… 12 of 33")
        XCTAssertEqual(SyncStageKind.progressLabel(.sleep, done: 0, of: 33), "Reading sleep… 1 of 33")
        // The last request: never "34 of 33".
        XCTAssertEqual(SyncStageKind.progressLabel(.battery, done: 33, of: 33), "Reading battery… 33 of 33")
    }

    func testProgressLabelKeepsThePlainLabelWhereACountMeansNothing() {
        for kind in [SyncStageKind.connecting, .discovering, .updating] {
            XCTAssertEqual(SyncStageKind.progressLabel(kind, done: 5, of: 33), kind.label)
        }
        XCTAssertEqual(SyncStageKind.progressLabel(.steps, done: 0, of: 0), "Reading steps…")
        XCTAssertEqual(SyncStageKind.progressLabel(.steps, done: 40, of: 33), "Reading steps…")
        XCTAssertEqual(SyncStageKind.progressLabel(.steps, done: -1, of: 33), "Reading steps…")
    }
}
