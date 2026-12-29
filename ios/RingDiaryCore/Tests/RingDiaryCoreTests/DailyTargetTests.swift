import Foundation
import XCTest
@testable import RingDiaryCore

final class DailyTargetTests: XCTestCase {
    func testDynamicDailyTargetScalesWithReadinessAndFlags() {
        let push = DynamicDailyTarget.forDay(readiness: 90, flagged: false, baselineSteps: 9_000)
        XCTAssertEqual(push.tier, .push)
        XCTAssertEqual(push.stepGoal, 11_000)

        let steadyBecauseFlagged = DynamicDailyTarget.forDay(readiness: 88, flagged: true, baselineSteps: 9_000)
        XCTAssertEqual(steadyBecauseFlagged.tier, .steady)
        XCTAssertEqual(steadyBecauseFlagged.stepGoal, 9_000)

        let recovery = DynamicDailyTarget.forDay(readiness: 62, flagged: false, baselineSteps: 9_000)
        XCTAssertEqual(recovery.tier, .recovery)
        XCTAssertEqual(recovery.stepGoal, 6_000)
    }

    func testTheLineNamesTheStepGoal() {
        let t = DynamicDailyTarget.forDay(readiness: 94, flagged: true)
        XCTAssertEqual(t.tier, .steady)
        XCTAssertEqual(DailyTargetWording.line(raised: nil, target: t), "Steady day target: 9,000 steps.")
        XCTAssertEqual(DailyTargetWording.line(raised: RaisedHeartRate(minutes: 40, highMinutes: 20), target: .forDay(readiness: 90)),
                       "Heart rate raised for 40\u{00A0}m, high for 20\u{00A0}m of it. Push day target: 11,000 steps. "
                       + "The minutes are a rough estimate from the day's heart rate readings.")
    }

    /// Issue 23 (0.5.2): a day with no Readiness score has no target at all, so nothing shows 9,000.
    func testNoReadinessMeansNoTarget() {
        XCTAssertNil(DynamicDailyTarget.forDayIfReady(readiness: nil))
        XCTAssertNil(DynamicDailyTarget.forDayIfReady(readiness: nil, flagged: true, earlyWarning: true))
        XCTAssertEqual(DynamicDailyTarget.forDayIfReady(readiness: 90), DynamicDailyTarget.forDay(readiness: 90))
        XCTAssertEqual(DailyTargetWording.line(raised: nil, target: nil), DailyTargetWording.noTargetLine)
        let line = DailyTargetWording.line(raised: RaisedHeartRate(minutes: 60, highMinutes: 60), target: nil)
        XCTAssertTrue(line.hasPrefix("Heart rate raised for "), line)
        XCTAssertTrue(line.contains(DailyTargetWording.noTargetLine), line)
        XCTAssertFalse(line.contains("9,000") || line.contains("target:"), line)
        XCTAssertFalse(DailyTargetWording.noTargetLine.contains(where: \.isNumber))
    }

    /// Issue 23: the Activity card's bar is measured against the day's own target, below, at and above it.
    func testStepsBarUsesTheDaysTarget() {
        let recovery = DynamicDailyTarget.forDay(readiness: 60)
        XCTAssertEqual(recovery.stepGoal, 6_000)
        XCTAssertEqual(recovery.barPercent(steps: 3_000), 50)
        XCTAssertEqual(recovery.barPercent(steps: 6_000), 100)
        XCTAssertEqual(recovery.barPercent(steps: 9_000), 100)   // capped; the count keeps 9,000
        let push = DynamicDailyTarget.forDay(readiness: 95)
        XCTAssertEqual(push.barPercent(steps: 5_500), 50)
        XCTAssertEqual(push.barPercent(steps: 0), 0)
        XCTAssertEqual(push.barPercent(steps: -5), 0)
        XCTAssertEqual(DynamicDailyTarget(tier: .steady, stepGoal: 0, title: "")
            .barPercent(steps: 100), 0)
    }

    /// Issue 168: the small sparkle, from 120% of the day's own target up.
    func testSparkleFrom120PercentOfTheDaysTarget() {
        let steady = DynamicDailyTarget.forDay(readiness: 78)
        XCTAssertEqual(steady.stepGoal, 9_000)
        XCTAssertFalse(steady.isWellPast(steps: 9_000))
        XCTAssertFalse(steady.isWellPast(steps: 10_799))
        XCTAssertTrue(steady.isWellPast(steps: 10_800))
        XCTAssertTrue(steady.isWellPast(steps: 30_000))
        let push = DynamicDailyTarget.forDay(readiness: 90)
        XCTAssertFalse(push.isWellPast(steps: push.stepGoal))
        XCTAssertTrue(push.isWellPast(steps: push.stepGoal * 6 / 5))
        // A recovery day says "Take it a bit easier today.", so far more steps than its low target are no "nice".
        XCTAssertFalse(DynamicDailyTarget.forDay(readiness: 60).isWellPast(steps: 30_000))
        XCTAssertFalse(DynamicDailyTarget(tier: .recovery, stepGoal: 6_000, title: "Recovery day").isWellPast(steps: 7_200))
        // No steps, an impossible count, or no target: nothing.
        XCTAssertFalse(steady.isWellPast(steps: nil))
        XCTAssertFalse(steady.isWellPast(steps: 0))
        XCTAssertFalse(steady.isWellPast(steps: -5))
        XCTAssertFalse(DynamicDailyTarget(tier: .steady, stepGoal: 0, title: "")
            .isWellPast(steps: 100))
        // A line without a number, so it never becomes something to beat.
        XCTAssertFalse(DailyTargetWording.wellPastLine.contains(where: \.isNumber))
    }
}
