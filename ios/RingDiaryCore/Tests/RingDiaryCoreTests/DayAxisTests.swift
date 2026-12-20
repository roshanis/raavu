import XCTest
@testable import RingDiaryCore

/// The trend charts' date labels (`DayAxis.labels`): as many as fit, never overlapping, today always,
/// inside the card and never under the y axis column. Plots are the app's: a chart's width less the
/// 46-point y axis column, so 257 on a 375-point iPhone (16 page + 20 card padding a side), 272 at 390
/// and 312 at 430. The rooms are the app's defaults (16 on the left, 0 on the right).
final class DayAxisTests: XCTestCase {
    let thirty = (1...30).map { "Sep \($0)" }

    /// Each label `w` points wide, whatever it says.
    func even(_ w: Double) -> (String) -> Double { { _ in w } }

    /// The labels' left and right edges on a plot `plotWidth` wide, in order, at the width each may take.
    func edges(_ picked: [DayAxis.Placed], of labels: [String], plotWidth: Double) -> [(Double, Double)] {
        let band = plotWidth / Double(labels.count)
        return picked.map { p in
            let c = (Double(labels.firstIndex(of: p.label)!) + 0.5) * band + p.shift
            return (c - p.width / 2, c + p.width / 2)
        }
    }

    /// No two labels closer than the gap, every label inside the card on the left and never past the plot
    /// on the right (where the y axis numbers are), and none wider than it was measured.
    func assertFits(_ picked: [DayAxis.Placed], of labels: [String], plotWidth: Double,
                    width: (String) -> Double, file: StaticString = #filePath, line: UInt = #line) {
        let e = edges(picked, of: labels, plotWidth: plotWidth)
        for (a, b) in zip(e, e.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.0 - a.1, DayAxis.gap - 1e-9, "\(picked)", file: file, line: line)
        }
        for (p, edge) in zip(picked, e) {
            XCTAssertGreaterThanOrEqual(edge.0, -DayAxis.leadingRoom - 1e-9, "\(p)", file: file, line: line)
            XCTAssertLessThanOrEqual(edge.1, plotWidth + DayAxis.trailingRoom + 1e-9, "\(p)", file: file, line: line)
            XCTAssertLessThanOrEqual(p.width, width(p.label) + 1e-9, "\(p)", file: file, line: line)
        }
    }

    func names(_ p: [DayAxis.Placed]) -> [String] { p.map(\.label) }

    func testTheAppsRooms() {
        XCTAssertEqual(DayAxis.leadingRoom, 16)
        XCTAssertEqual(DayAxis.trailingRoom, 0)
    }

    func testThirtyDaysWithRoomGiveFourDates() {
        let picked = DayAxis.labels(thirty, plotWidth: 257, width: even(36))
        XCTAssertEqual(names(picked), ["Sep 1", "Sep 11", "Sep 20", "Sep 30"])
        assertFits(picked, of: thirty, plotWidth: 257, width: even(36))
    }

    func testLargeTextDropsTheMiddleDatesButKeepsBothEnds() {
        // Codex's case: about 89 points a date at a large text size, centres about 78 points apart.
        let picked = DayAxis.labels(thirty, plotWidth: 257, width: even(89))
        XCTAssertEqual(picked.first?.label, "Sep 1")
        XCTAssertEqual(picked.last?.label, "Sep 30")
        XCTAssertLessThan(picked.count, 4)
        assertFits(picked, of: thirty, plotWidth: 257, width: even(89))
    }

    func testTheLastDateNeverReachesTheYAxisColumn() {
        // "Dec 20" at a large size ends at the plot's right edge, left of the bottom y axis number.
        for plot in [257.0, 272, 312] {
            for w in [36.0, 60, 89, 120] {
                for n in [7, 30] {
                    let labels = Array(thirty.prefix(n))
                    let last = DayAxis.labels(labels, plotWidth: plot, width: even(w)).last!
                    let e = edges([last], of: labels, plotWidth: plot)[0]
                    XCTAssertLessThanOrEqual(e.1, plot + 1e-9, "plot \(plot), width \(w), \(n) days")
                }
            }
        }
    }

    func testTooWideForBothEndsLeavesToday() {
        let picked = DayAxis.labels(thirty, plotWidth: 257, width: even(200))
        XCTAssertEqual(names(picked), ["Sep 30"])
        assertFits(picked, of: thirty, plotWidth: 257, width: even(200))
    }

    func testTodayWiderThanTheWholeRoomIsShrunkToIt() {
        // Codex's case: a long month name at the largest text size, 422 points, on a 375-point iPhone
        // (257 + 16 + 0 points of room). The label takes the room and the app shrinks its text.
        let picked = DayAxis.labels(thirty, plotWidth: 257, width: even(422))
        XCTAssertEqual(names(picked), ["Sep 30"])
        XCTAssertEqual(picked[0].width, 257 + DayAxis.leadingRoom + DayAxis.trailingRoom, accuracy: 1e-9)
        assertFits(picked, of: thirty, plotWidth: 257, width: even(422))
    }

    func testTheEndDatesMoveInsideTheCard() {
        // Centred on its day, the first date would stick out 25 points: it moves to 16.
        let picked = DayAxis.labels(thirty, plotWidth: 300, width: even(60))
        XCTAssertEqual(picked.first?.label, "Sep 1")
        XCTAssertEqual(picked.first?.shift ?? 0, 9, accuracy: 1e-9)    // centre 5 moves to 14 (= -16 + 30)
        XCTAssertEqual(picked.last?.shift ?? 0, -25, accuracy: 1e-9)   // centre 295 moves to 270 (= 300 - 30)
        XCTAssertTrue(picked.dropFirst().dropLast().allSatisfy { $0.shift == 0 })
        assertFits(picked, of: thirty, plotWidth: 300, width: even(60))
    }

    func testAShortHistoryLabelsEveryDayOnlyWhenTheyFit() {
        let six = (1...6).map { "\($0) de set." }
        XCTAssertEqual(names(DayAxis.labels(six, plotWidth: 257, width: even(36))), six)
        // Longer Portuguese dates: not all six fit, so fewer, spaced, with the last day kept.
        let wide = DayAxis.labels(six, plotWidth: 257, width: even(56))
        XCTAssertLessThan(wide.count, 6)
        XCTAssertEqual(wide.last?.label, "6 de set.")
        assertFits(wide, of: six, plotWidth: 257, width: even(56))
    }

    func testDifferentWidthsPerDate() {
        // Dates of different lengths ("Sep 1" is narrower than "Sep 30") are each measured on their own.
        let width: (String) -> Double = { Double($0.count) * 9 }
        let picked = DayAxis.labels(thirty, plotWidth: 257, width: width)
        XCTAssertEqual(picked.last?.label, "Sep 30")
        assertFits(picked, of: thirty, plotWidth: 257, width: width)
    }

    func testEveryWidthAndPlotGivesLabelsThatFit() {
        for plot in stride(from: 120.0, through: 400, by: 17) {
            for w in stride(from: 20.0, through: 460, by: 11) {
                for n in [1, 2, 5, 6, 7, 14, 30] {
                    let labels = Array(thirty.prefix(n))
                    let picked = DayAxis.labels(labels, plotWidth: plot, width: even(w))
                    XCTAssertEqual(picked.last?.label, labels.last)
                    XCTAssertLessThanOrEqual(picked.count, DayAxis.maxCount(n))
                    assertFits(picked, of: labels, plotWidth: plot, width: even(w))
                }
            }
        }
    }

    func testNoWidthYetPicksByCount() {
        let early = DayAxis.labels(thirty, plotWidth: 0, width: even(36))
        XCTAssertEqual(names(early), DashboardWording.axisLabels(thirty, count: 4))
        XCTAssertTrue(early.allSatisfy { $0.shift == 0 })
        XCTAssertEqual(DayAxis.labels([], plotWidth: 300, width: even(36)), [])
    }
}
