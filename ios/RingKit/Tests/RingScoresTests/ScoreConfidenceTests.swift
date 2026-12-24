// RingScoresTests: the Readiness data line (docs/SCORES.md "How much data a Readiness score rests on").
import Foundation
import RingStore
import RingTime
import XCTest
@testable import RingScores

final class ScoreConfidenceTests: XCTestCase {
    private func parts(_ names: [String]) -> [ScorePart] { names.map { ScorePart(name: $0, value: 80) } }

    func testNoLineWhenAtLeast85PercentOfTheWeightHadReadings() {
        let all = ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"]
        XCTAssertNil(ScoreConfidence.readiness(score: 80, parts: parts(all), calibrating: false))
        // Without temperature: 85 %. Without activity balance: 90 %.
        XCTAssertNil(ScoreConfidence.readiness(score: 80, parts: parts(all.filter { $0 != "temperature" }),
                                               calibrating: false))
        XCTAssertNil(ScoreConfidence.readiness(score: 80, parts: parts(all.filter { $0 != "activity_balance" }),
                                               calibrating: false))
    }

    func testModerateFrom50To84Percent() throws {
        let c = try XCTUnwrap(ScoreConfidence.readiness(
            score: 84, parts: parts(["resting_hr", "hrv", "sleep"]), calibrating: false))
        XCTAssertEqual(c.coveragePercent, 75)
        XCTAssertEqual(c.level, .moderate)
        XCTAssertEqual(c.line, "Moderate data \u{00B7} Not counted: temperature and activity balance.")
    }

    func testLimitedUnder50Percent() throws {
        let c = try XCTUnwrap(ScoreConfidence.readiness(score: 78, parts: parts(["sleep"]), calibrating: false))
        XCTAssertEqual(c.coveragePercent, 25)
        XCTAssertEqual(c.level, .limited)
        XCTAssertEqual(c.line, "Limited data \u{00B7} Not counted: resting heart rate, HRV, "
                       + "temperature and activity balance.")
    }

    func testNoLineWhileCalibratingOrWithoutAScore() {
        XCTAssertNil(ScoreConfidence.readiness(score: 78, parts: parts(["sleep"]), calibrating: true))
        XCTAssertNil(ScoreConfidence.readiness(score: nil, parts: [], calibrating: false))
    }

    func testTheWeightsAreReadinessOwn() {
        // The names and weights Scores.readinessScore combines, in its order.
        let today = DayMetrics(date: RingDay(year: 2026, month: 11, day: 13)!)
        let base = Baseline(restingHR: 55, hrvNight: 50, tempNight: 36.2, steps: 10_000, nights: 14)
        let r = Scores.readinessScore(today: today, baseline: base, sleep: 80, previousSteps: 10_000)
        XCTAssertEqual(r.parts.map(\.name), ["sleep", "activity_balance"])
        XCTAssertEqual(ScoreConfidence.readinessWeights.map(\.weight).reduce(0, +), 100)
        XCTAssertEqual(ScoreConfidence.readinessWeights.map(\.name),
                       ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"])
    }
}
