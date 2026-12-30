// RingScoresTests: PR 921 robust overnight resting HR & 5-tier personalized RHR normal range.
import Foundation
import RingTime
import XCTest
@testable import RingScores

final class RobustRHRTests: XCTestCase {
    func testRobustRestingHRRejectsSingleLooseFitDropout() {
        // Normal night + one 36 bpm loose-fit dropout spike: median of lowest 3 [36, 54, 55] -> 54.0
        let night = [62.0, 58.0, 55.0, 36.0, 54.0, 57.0, 60.0]
        XCTAssertEqual(DayMetrics.robustRestingHR(night), 54.0)

        // Two readings average; one reading kept; zeros ignored
        XCTAssertEqual(DayMetrics.robustRestingHR([0.0, 50.0, 52.0]), 51.0)
        XCTAssertEqual(DayMetrics.robustRestingHR([55.0]), 55.0)
        XCTAssertNil(DayMetrics.robustRestingHR([0.0, -5.0]))
    }

    func testFiveTierPersonalizedRHRWordingAndGentleLowTaper() {
        // Constant baseline 60 bpm -> floor half = 1.0, normal range 59..61
        let base = [Double](repeating: 60.0, count: 28)

        // Within (60): 100 pts, "Within your usual range"
        let within = Scores.normalRange(.restingHR, nights: [Double](repeating: 60.0, count: 7) + base)
        XCTAssertEqual(within.points, 100.0)
        XCTAssertTrue(Scores.rangeText(.restingHR, within)?.hasPrefix("Within your usual range") == true)

        // Slightly below (57.5 = 1.5 half-widths below 59): full 100 pts, "Slightly below"
        let slightLow = Scores.normalRange(.restingHR, nights: [Double](repeating: 57.5, count: 7) + base)
        XCTAssertEqual(slightLow.points, 100.0)
        let slightLowText = Scores.rangeText(.restingHR, slightLow) ?? ""
        XCTAssertTrue(slightLowText.hasPrefix("Slightly below your usual range"), slightLowText)
        XCTAssertFalse(slightLowText.contains("Check ring fit"))

        // Notably below (55.0 = 4 half-widths below 59 -> 2 past grace -> 100 - 20 = 80 pts), "Lower than" + fit note
        let deepLow = Scores.normalRange(.restingHR, nights: [Double](repeating: 55.0, count: 7) + base)
        XCTAssertEqual(deepLow.points, 80.0)
        let deepLowText = Scores.rangeText(.restingHR, deepLow) ?? ""
        XCTAssertTrue(deepLowText.hasPrefix("Lower than your usual range"), deepLowText)
        XCTAssertTrue(deepLowText.contains("Check ring fit if unexpected."), deepLowText)
        XCTAssertTrue(Scores.asksAboutRingFit(deepLow))
        XCTAssertFalse(Scores.asksAboutRingFit(slightLow))
        // Just past the grace the points still round to 100, so the points can't say whether the note is there.
        let justPast = Scores.normalRange(.restingHR, nights: [Double](repeating: 56.98, count: 7) + base)
        XCTAssertEqual(justPast.points?.rounded(), 100)
        XCTAssertTrue(Scores.asksAboutRingFit(justPast))
        XCTAssertTrue(Scores.rangeText(.restingHR, justPast)?.contains("Check ring fit") == true)

        // Slightly above (62.5 = 1.5 half-widths above 61): 70 pts, "Slightly above"
        let slightHigh = Scores.normalRange(.restingHR, nights: [Double](repeating: 62.5, count: 7) + base)
        XCTAssertEqual(slightHigh.points, 70.0)
        XCTAssertTrue(Scores.rangeText(.restingHR, slightHigh)?.hasPrefix("Slightly above your usual range") == true)

        // Higher than (64.0 = 3 half-widths above 61): 40 pts, "Higher than"
        let high = Scores.normalRange(.restingHR, nights: [Double](repeating: 64.0, count: 7) + base)
        XCTAssertEqual(high.points, 40.0)
        XCTAssertTrue(Scores.rangeText(.restingHR, high)?.hasPrefix("Higher than your usual range") == true)
    }
}
