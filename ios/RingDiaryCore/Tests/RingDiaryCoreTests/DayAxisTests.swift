import XCTest
@testable import RingDiaryCore

/// The trend charts' date labels (`DayAxis.labels`): as many as fit, never overlapping, today always.
final class DayAxisTests: XCTestCase {
    let thirty = (1...30).map { "Sep \($0)" }

    /// Each label `w` points wide, whatever it says.
    func even(_ w: Double) -> (String) -> Double { { _ in w } }

    /// The labels' left and right edges on a plot `plotWidth` wide, in order.
    func edges(_ picked: [DayAxis.Placed], of labels: [String], plotWidth: Double,
               width: (String) -> Double) -> [(Double, Double)] {
        let band = plotWidth / Double(labels.count)
        return picked.map { p in
            let c = (Double(labels.firstIndex(of: p.label)!) + 0.5) * band + p.shift
            return (c - width(p.label) / 2, c + width(p.label) / 2)
        }
    }

    /// No two labels closer than the gap, and every label inside the plot plus its room at each end.
    func assertFits(_ picked: [DayAxis.Placed], of labels: [String], plotWidth: Double, width: (String) -> Double,
                    leadingRoom: Double = 20, trailingRoom: Double = 46,
                    file: StaticString = #filePath, line: UInt = #line) {
        let e = edges(picked, of: labels, plotWidth: plotWidth, width: width)
        for (a, b) in zip(e, e.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.0 - a.1, DayAxis.gap - 1e-9, "\(picked)", file: file, line: line)
        }
        guard let first = e.first, let last = e.last,
              width(picked[0].label) <= plotWidth + leadingRoom + trailingRoom else { return }
        XCTAssertGreaterThanOrEqual(first.0, -leadingRoom - 1e-9, "\(picked)", file: file, line: line)
        XCTAssertLessThanOrEqual(last.1, plotWidth + trailingRoom + 1e-9, "\(picked)", file: file, line: line)
    }

    func names(_ p: [DayAxis.Placed]) -> [String] { p.map(\.label) }

    func testThirtyDaysWithRoomGiveFourDates() {
        // A 375-point iPhone: page 16 + card 20 on each side, 46 for the y axis column.
        let picked = DayAxis.labels(thirty, plotWidth: 257, leadingRoom: 20, trailingRoom: 46, width: even(36))
        XCTAssertEqual(names(picked), ["Sep 1", "Sep 11", "Sep 20", "Sep 30"])
        assertFits(picked, of: thirty, plotWidth: 257, width: even(36))
    }

    func testLargeTextDropsTheMiddleDatesButKeepsBothEnds() {
        // Codex's case: about 89 points a date at a large text size, centres about 78 points apart.
        let picked = DayAxis.labels(thirty, plotWidth: 257, leadingRoom: 20, trailingRoom: 46, width: even(89))
        XCTAssertEqual(picked.first?.label, "Sep 1")
        XCTAssertEqual(picked.last?.label, "Sep 30")
        XCTAssertLessThan(picked.count, 4)
        assertFits(picked, of: thirty, plotWidth: 257, width: even(89))
    }

    func testTooWideForBothEndsLeavesToday() {
        let picked = DayAxis.labels(thirty, plotWidth: 120, leadingRoom: 20, trailingRoom: 46, width: even(140))
        XCTAssertEqual(names(picked), ["Sep 30"])
    }

    func testTheEndDatesMoveInsideTheCard() {
        // Centred on its day, the first date would stick out 25 points past a card padding of 4.
        let picked = DayAxis.labels(thirty, plotWidth: 300, leadingRoom: 4, trailingRoom: 0, width: even(60))
        XCTAssertEqual(picked.first?.label, "Sep 1")
        XCTAssertEqual(picked.first?.shift ?? 0, 21, accuracy: 1e-9)   // centre 5 moves to 26 (= -4 + 30)
        XCTAssertEqual(picked.last?.shift ?? 0, -25, accuracy: 1e-9)   // centre 295 moves to 270 (= 300 - 30)
        XCTAssertTrue(picked.dropFirst().dropLast().allSatisfy { $0.shift == 0 })
        assertFits(picked, of: thirty, plotWidth: 300, width: even(60), leadingRoom: 4, trailingRoom: 0)
    }

    func testAShortHistoryLabelsEveryDayOnlyWhenTheyFit() {
        let six = (1...6).map { "\($0) de set." }
        XCTAssertEqual(names(DayAxis.labels(six, plotWidth: 257, leadingRoom: 20, trailingRoom: 46,
                                            width: even(36))), six)
        // Longer Portuguese dates: not all six fit, so fewer, spaced, with the last day kept.
        let wide = DayAxis.labels(six, plotWidth: 257, leadingRoom: 20, trailingRoom: 46, width: even(56))
        XCTAssertLessThan(wide.count, 6)
        XCTAssertEqual(wide.last?.label, "6 de set.")
        assertFits(wide, of: six, plotWidth: 257, width: even(56))
    }

    func testEveryWidthAndPlotGivesLabelsThatDoNotOverlap() {
        for plot in stride(from: 120.0, through: 400, by: 17) {
            for w in stride(from: 20.0, through: 120, by: 7) {
                for n in [1, 2, 5, 6, 7, 14, 30] {
                    let labels = Array(thirty.prefix(n))
                    let picked = DayAxis.labels(labels, plotWidth: plot, leadingRoom: 20, trailingRoom: 46,
                                                width: even(w))
                    XCTAssertEqual(picked.last?.label, labels.last)
                    XCTAssertLessThanOrEqual(picked.count, DayAxis.maxCount(n))
                    assertFits(picked, of: labels, plotWidth: plot, width: even(w))
                }
            }
        }
    }

    func testNoWidthYetPicksByCount() {
        let early = DayAxis.labels(thirty, plotWidth: 0, leadingRoom: 20, trailingRoom: 46, width: even(36))
        XCTAssertEqual(names(early), DashboardWording.axisLabels(thirty, count: 4))
        XCTAssertTrue(early.allSatisfy { $0.shift == 0 })
        XCTAssertEqual(DayAxis.labels([], plotWidth: 300, leadingRoom: 20, trailingRoom: 46, width: even(36)), [])
    }
}
