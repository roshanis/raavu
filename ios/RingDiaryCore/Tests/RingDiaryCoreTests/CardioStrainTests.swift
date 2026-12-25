import Foundation
import XCTest
@testable import RingDiaryCore

final class CardioStrainTests: XCTestCase {
    func testEmptySamplesYieldRestZero() {
        let s = CardioStrain.compute(samples: [])
        XCTAssertEqual(s.score, 0.0)
        XCTAssertEqual(s.band, "Rest")
        XCTAssertEqual(s.cardioMinutes, 0)
        XCTAssertNil(s.peakBPM)
    }

    func testWorkoutRaisesStrainIntoHighBandLogarithmically() {
        // 45 minutes of tempo/threshold effort (9 five-minute samples at 155 bpm, RHR 60, max 185)
        // %HRR = (155 - 60) / 125 = 0.76 -> Zone 3 Tempo (2.1/min * 45 = 94.5 impulse -> ~13.3 strain)
        // Plus 20 minutes at 168 bpm -> %HRR = 0.864 -> Zone 4 Threshold (3.6/min * 20 = 72 impulse)
        var samples: [CardioHRSample] = []
        for i in 0..<9 {
            samples.append(CardioHRSample(minuteOfDay: 10 * 60 + i * 5, bpm: 155))
        }
        for i in 0..<4 {
            samples.append(CardioHRSample(minuteOfDay: 11 * 60 + i * 5, bpm: 168))
        }
        let s = CardioStrain.compute(samples: samples, restingHR: 60, maxHR: 185)
        XCTAssertGreaterThan(s.score, 16.0)
        XCTAssertLessThanOrEqual(s.score, 21.0)
        XCTAssertEqual(s.cardioMinutes, 65)
        XCTAssertEqual(s.peakBPM, 168)
        XCTAssertEqual(s.band, "High")
    }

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
        XCTAssertLessThan(recovery.strainHigh, steadyBecauseFlagged.strainLow)
    }

    func testWordingIsCleanWellnessLanguage() {
        let s = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 145, durationMinutes: 30)])
        let t = DynamicDailyTarget.forDay(readiness: 86)
        let line = CardioStrainWording.summaryLine(strain: s, target: t)
        XCTAssertTrue(line.contains("Cardio load"))
        XCTAssertTrue(line.contains("Push day"))
        XCTAssertTrue(line.contains("load 14 to 17.5."))
        XCTAssertFalse(line.contains("\u{2014}"))
        XCTAssertTrue(line.hasSuffix(CardioStrainWording.howMade), line)   // says how it is made, where it is shown

        let rec = DynamicDailyTarget.forDay(readiness: 62)
        XCTAssertTrue(CardioStrainWording.summaryLine(strain: s, target: rec).contains("load 4 to 8.5."))
        let steady = DynamicDailyTarget.forDay(readiness: 78)
        XCTAssertTrue(CardioStrainWording.summaryLine(strain: s, target: steady).contains("load 10 to 13.5."))
    }

    func testNonFiniteInputsAreGuarded() {
        XCTAssertNil(CardioStrain.zone(bpm: .nan, restingHR: 60, maxHR: 185))
        XCTAssertNil(CardioStrain.zone(bpm: 150, restingHR: .nan, maxHR: 185))
        XCTAssertNil(CardioStrain.zone(bpm: 150, restingHR: 60, maxHR: .infinity))
        let inf = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 150, durationMinutes: .infinity)])
        XCTAssertEqual(inf.score, 0.0)
        XCTAssertEqual(inf.band, "Rest")
        let nanResting = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 150, durationMinutes: 10)],
                                              restingHR: .nan, maxHR: 185)
        XCTAssertEqual(nanResting.score, 0.0)
    }

    func testThirtyMinuteLoggingSuppressesMisleadingMinuteClaims() {
        // Codex reproduction: 1 hour at 140 bpm sampled every 30 minutes vs every 5 minutes.
        let denseSamples = (0..<12).map { CardioHRSample(minuteOfDay: 600 + $0 * 5, bpm: 140) }
        let dense = CardioStrain.compute(samples: denseSamples, restingHR: 60, maxHR: 185)
        XCTAssertEqual(dense.samplingCadence, .dense)
        XCTAssertEqual(dense.typicalIntervalMinutes, 5)
        XCTAssertTrue(dense.hasMinuteCoverage)
        XCTAssertEqual(dense.cardioMinutes, 60)
        XCTAssertEqual(dense.elevatedReadingCount, 12)
        let denseLine = CardioStrainWording.summaryLine(strain: dense, target: .forDay(readiness: 88))
        XCTAssertTrue(denseLine.contains("60\u{00A0}m aerobic+"), denseLine)

        let sparseSamples = (0..<6).map { i in
            // 30-min logging across 3 hours, two readings at 140 bpm (1 hour elevated)
            CardioHRSample(minuteOfDay: 540 + i * 30, bpm: (i == 2 || i == 3) ? 140 : 72)
        }
        let sparse = CardioStrain.compute(samples: sparseSamples, restingHR: 60, maxHR: 185)
        XCTAssertEqual(sparse.samplingCadence, .sparse)
        XCTAssertEqual(sparse.typicalIntervalMinutes, 30)
        XCTAssertFalse(sparse.hasMinuteCoverage)
        XCTAssertEqual(sparse.cardioMinutes, 0)
        XCTAssertEqual(sparse.elevatedReadingCount, 2)
        let sparseLine = CardioStrainWording.summaryLine(strain: sparse, target: .forDay(readiness: 94, flagged: true))
        XCTAssertEqual(sparseLine, "Steady day target: 9,000 steps.")
    }

    func testSingleDefaultSnapshotIsInsufficientCoverage() {
        let one = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 142)])
        XCTAssertEqual(one.samplingCadence, .insufficient)
        XCTAssertFalse(one.hasMinuteCoverage)
        XCTAssertEqual(one.elevatedReadingCount, 1)
        let line = CardioStrainWording.summaryLine(strain: one, target: .forDay(readiness: 80))
        XCTAssertEqual(line, CardioStrainWording.targetOnlyLine(target: .forDay(readiness: 80)))
    }

    func testTargetOnlyLineMatchesStepGoal() {
        let t = DynamicDailyTarget.forDay(readiness: 94, flagged: true)
        XCTAssertEqual(t.tier, .steady)
        XCTAssertEqual(CardioStrainWording.targetOnlyLine(target: t), "Steady day target: 9,000 steps.")
    }

    /// Issue 23 (0.5.2): a day with no Readiness score has no target at all, so nothing shows 9,000.
    func testNoReadinessMeansNoTarget() {
        XCTAssertNil(DynamicDailyTarget.forDayIfReady(readiness: nil))
        XCTAssertNil(DynamicDailyTarget.forDayIfReady(readiness: nil, flagged: true, earlyWarning: true))
        XCTAssertEqual(DynamicDailyTarget.forDayIfReady(readiness: 90), DynamicDailyTarget.forDay(readiness: 90))
        let one = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 142)])
        XCTAssertEqual(CardioStrainWording.summaryLine(strain: one, target: nil), CardioStrainWording.noTargetLine)
        let denseSamples = (0..<120).map { CardioHRSample(minuteOfDay: 480 + $0 * 5, bpm: $0 < 12 ? 150 : 72) }
        let dense = CardioStrain.compute(samples: denseSamples, restingHR: 60, maxHR: 185)
        let line = CardioStrainWording.summaryLine(strain: dense, target: nil)
        XCTAssertTrue(line.hasPrefix("Cardio load "), line)
        XCTAssertTrue(line.contains(CardioStrainWording.noTargetLine), line)
        XCTAssertFalse(line.contains("9,000") || line.contains("target:") || line.contains("follows this morning"), line)
        XCTAssertFalse(CardioStrainWording.noTargetLine.contains(where: \.isNumber))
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
        XCTAssertEqual(DynamicDailyTarget(tier: .steady, stepGoal: 0, strainLow: 0, strainHigh: 0, title: "")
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
        XCTAssertFalse(DynamicDailyTarget(tier: .recovery, stepGoal: 6_000, strainLow: 4, strainHigh: 8.5, title: "Recovery day").isWellPast(steps: 7_200))
        // No steps, an impossible count, or no target: nothing.
        XCTAssertFalse(steady.isWellPast(steps: nil))
        XCTAssertFalse(steady.isWellPast(steps: 0))
        XCTAssertFalse(steady.isWellPast(steps: -5))
        XCTAssertFalse(DynamicDailyTarget(tier: .steady, stepGoal: 0, strainLow: 0, strainHigh: 0, title: "")
            .isWellPast(steps: 100))
        // A line without a number, so it never becomes something to beat.
        XCTAssertFalse(CardioStrainWording.wellPastLine.contains(where: \.isNumber))
    }
}
