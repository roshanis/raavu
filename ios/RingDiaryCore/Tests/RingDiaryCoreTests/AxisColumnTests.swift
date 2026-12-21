import XCTest
@testable import RingDiaryCore

/// Issue 182: at the largest text sizes the 40-point label column cut "36.5" to "3…".
final class AxisColumnTests: XCTestCase {
    /// About 7.5 points a character, roughly caption2 at the default size.
    private func small(_ s: String) -> Double { Double(s.count) * 7.5 }
    /// About 19 points a character, roughly caption2 at the largest accessibility size.
    private func largest(_ s: String) -> Double { Double(s.count) * 19 }

    func testTheDefaultSizeKeepsFortyPoints() {
        XCTAssertEqual(AxisColumn.base, 40)
        XCTAssertEqual(AxisColumn.width(samples: AxisColumn.samples, measure: small), 40)
    }

    func testTheLargestSizeGrowsToTheWidestSampleWithRoomForItsLastDigit() {
        let w = AxisColumn.width(samples: AxisColumn.samples, measure: largest)
        XCTAssertEqual(w, 4 * 19 + 2)   // "36.5", "98.6" and "100%" are 4 characters
        for s in AxisColumn.samples { XCTAssertGreaterThanOrEqual(w, largest(s) + 2, s) }
    }

    func testTheSamplesUseTheChartNumberFormat() {
        XCTAssertTrue(AxisColumn.samples.contains(DashboardWording.number(36.5, decimals: 1)))
        XCTAssertTrue(AxisColumn.samples.contains("36.5"))
        XCTAssertTrue(AxisColumn.samples.contains("15k"))
    }

    func testAWidthThatIsNotANumberIsIgnored() {
        XCTAssertEqual(AxisColumn.width(samples: ["a", "b"], measure: { $0 == "a" ? .nan : 60 }), 62)
        XCTAssertEqual(AxisColumn.width(samples: ["a"], measure: { _ in .infinity }), 40)
        XCTAssertEqual(AxisColumn.width(samples: [], measure: { _ in 99 }), 40)
    }

    func testDayAxisTreatsAPlotWidthThatIsNotANumberAsUnknown() {
        let labels = (1...30).map { "D\($0)" }
        for bad in [Double.nan, .infinity, -.infinity] {
            let placed = DayAxis.labels(labels, plotWidth: bad, width: { _ in 20 })
            XCTAssertEqual(placed.count, 4, "\(bad)")
            XCTAssertTrue(placed.allSatisfy { $0.shift == 0 }, "\(bad)")
        }
    }

    func testDayAxisNeverDrawsALabelOfUnknownWidthOverAnother() {
        let labels = (1...30).map { "D\($0)" }
        let placed = DayAxis.labels(labels, plotWidth: 300, width: { $0 == "D30" ? .nan : 20 })
        XCTAssertTrue(placed.allSatisfy { $0.width.isFinite }, "\(placed)")
        // Today (the last label) is always kept; an unknown width takes the whole room, so it stands alone.
        XCTAssertEqual(placed.map(\.label), ["D30"])
        let unknownAtStart = DayAxis.labels(labels, plotWidth: .nan, width: { _ in .nan })
        XCTAssertTrue(unknownAtStart.allSatisfy { $0.width == 0 })
    }

    func testDayAxisTreatsNegativeAndInfiniteWidthsSafely() {
        let labels = (1...30).map { "D\($0)" }
        for bad in [-25.0, Double.infinity, -.infinity] {
            let placed = DayAxis.labels(labels, plotWidth: 300, width: { $0 == "D30" ? bad : 20 })
            XCTAssertFalse(placed.isEmpty, "\(bad)")
            XCTAssertEqual(placed.last?.label, "D30", "\(bad)")
            XCTAssertTrue(placed.allSatisfy { $0.width.isFinite && $0.width >= 0 && $0.shift.isFinite }, "\(bad)")
            let unknown = DayAxis.labels(labels, plotWidth: .nan, width: { _ in bad })
            XCTAssertTrue(unknown.allSatisfy { $0.width == 0 }, "\(bad)")
        }
    }

    func testDayAxisTreatsARoomThatIsNotANumberAsNoRoom() {
        let labels = (1...30).map { "D\($0)" }
        let plain = DayAxis.labels(labels, plotWidth: 300, leadingRoom: 0, trailingRoom: 0, width: { _ in 30 })
        for bad in [Double.nan, .infinity, -.infinity] {
            let placed = DayAxis.labels(labels, plotWidth: 300, leadingRoom: bad, trailingRoom: bad, width: { _ in 30 })
            XCTAssertTrue(placed.allSatisfy { $0.width.isFinite && $0.shift.isFinite }, "\(bad)")
            XCTAssertEqual(placed, plain, "\(bad)")
        }
    }

    func testDayAxisTreatsANegativeRoomAsNoRoom() {
        // Codex: a 100-point plot with a trailing room of -120 gave a label width of -20.
        let labels = ["Mon 1", "Tue 2"]
        let plain = DayAxis.labels(labels, plotWidth: 100, leadingRoom: 0, trailingRoom: 0, width: { _ in 30 })
        let placed = DayAxis.labels(labels, plotWidth: 100, leadingRoom: 0, trailingRoom: -120, width: { _ in 30 })
        XCTAssertTrue(placed.allSatisfy { $0.width >= 0 })
        XCTAssertEqual(placed, plain)
    }
}
