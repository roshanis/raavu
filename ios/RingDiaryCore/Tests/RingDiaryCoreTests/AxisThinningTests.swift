import XCTest
@testable import RingDiaryCore

/// Codex (issue 182): with the wider y column, "00:00" ran into "06:00" at AX3. The labels thin out instead.
final class AxisThinningTests: XCTestCase {
    let sixHours = [0.0, 0.25, 0.5, 0.75]   // 00:00, 06:00, 12:00, 18:00 on a day

    func testEveryLabelWhenThereIsRoom() {
        // Default text: about 30 points a label, 326 points of plot (375 less the inset).
        XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: 30, gap: 8, plotWidth: 326), 1)
    }

    func testCodexsAX3CaseDropsEveryOtherLabel() {
        // 368-point chart, 80-point column at AX3: about 284 points of plot, 71 between lines, "00:00" 79.
        XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: 79, gap: 8, plotWidth: 284), 2)
        XCTAssertEqual(AxisThinning.kept(["00", "06", "12", "18"], step: 2), ["00", "12"])
    }

    func testANarrowScreenAtTheLargestSizeKeepsOneLabel() {
        // Even the first and last lines (150 points apart) are closer than a 160-point label and its gap.
        XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: 160, gap: 8, plotWidth: 200), 4)
        XCTAssertEqual(AxisThinning.kept(["00", "06", "12", "18"], step: 4), ["00"])
    }

    func testKeptLabelsNeverOverlapForAnyWidth() {
        for plot in stride(from: 40.0, through: 400, by: 7) {
            for label in stride(from: 10.0, through: 160, by: 9) {
                let step = AxisThinning.step(positions: sixHours, labelWidth: label, gap: 8, plotWidth: plot)
                let kept = AxisThinning.kept(sixHours, step: step)
                for (a, b) in zip(kept, kept.dropFirst()) {
                    XCTAssertGreaterThanOrEqual((b - a) * plot, label + 8, "\(plot) \(label)")
                }
            }
        }
    }

    func testUnevenLinesAfterAClockChange() {
        // Night lines two hours apart with one an hour short (a clock change): the short gap decides.
        let night = [0.0, 0.25, 0.375, 0.625, 0.875]
        XCTAssertEqual(AxisThinning.step(positions: night, labelWidth: 30, gap: 8, plotWidth: 300), 2)
    }

    func testUnknownOrBadInputs() {
        XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: 30, gap: 8, plotWidth: 0), 1)
        XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: 30, gap: 8, plotWidth: -5), 1)
        XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: 30, gap: 8, plotWidth: .nan), 1)
        XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: 30, gap: 8, plotWidth: .infinity), 1)
        for bad in [Double.nan, .infinity, -.infinity, -1] {
            XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: bad, gap: 8, plotWidth: 300), 4, "\(bad)")
            XCTAssertEqual(AxisThinning.step(positions: sixHours, labelWidth: 30, gap: bad, plotWidth: 300), 4, "\(bad)")
        }
        XCTAssertEqual(AxisThinning.step(positions: [0, .nan, 0.5], labelWidth: 30, gap: 8, plotWidth: 300), 3)
        XCTAssertEqual(AxisThinning.step(positions: [], labelWidth: 30, gap: 8, plotWidth: 300), 1)
        XCTAssertEqual(AxisThinning.step(positions: [0.5], labelWidth: 500, gap: 8, plotWidth: 300), 1)
        XCTAssertEqual(AxisThinning.kept([1, 2, 3], step: 0), [1, 2, 3])
    }

    func testPosition() {
        let start = Date(timeIntervalSince1970: 0)
        let domain = start...start.addingTimeInterval(24 * 3600)
        XCTAssertEqual(AxisThinning.position(start.addingTimeInterval(6 * 3600), in: domain), 0.25)
        XCTAssertEqual(AxisThinning.position(start, in: start...start), 0)
    }
    // Codex (189, 06c9c48): the lone label left at the largest size must be whole and inside the plot.

    func testALabelFromItsLineNeedsItsWidthBeforeTheRightEnd() {
        XCTAssertTrue(AxisThinning.fits(position: 0, labelWidth: 80, plotWidth: 200, placement: .fromLine))
        XCTAssertTrue(AxisThinning.fits(position: 0.6, labelWidth: 80, plotWidth: 200, placement: .fromLine))
        XCTAssertFalse(AxisThinning.fits(position: 0.61, labelWidth: 80, plotWidth: 200, placement: .fromLine))
        XCTAssertFalse(AxisThinning.fits(position: -0.01, labelWidth: 10, plotWidth: 200, placement: .fromLine))
    }

    func testACentredLabelNeedsHalfItsWidthOnEachSide() {
        XCTAssertFalse(AxisThinning.fits(position: 0.1, labelWidth: 60, plotWidth: 200, placement: .centred))
        XCTAssertTrue(AxisThinning.fits(position: 0.15, labelWidth: 60, plotWidth: 200, placement: .centred))
        XCTAssertTrue(AxisThinning.fits(position: 0.85, labelWidth: 60, plotWidth: 200, placement: .centred))
        XCTAssertFalse(AxisThinning.fits(position: 0.9, labelWidth: 60, plotWidth: 200, placement: .centred))
    }

    func testFitsWithUnknownOrBadInputs() {
        XCTAssertTrue(AxisThinning.fits(position: 0.99, labelWidth: 80, plotWidth: 0, placement: .fromLine))
        XCTAssertTrue(AxisThinning.fits(position: 0.99, labelWidth: 80, plotWidth: .nan, placement: .centred))
        for bad in [Double.nan, .infinity, -1] {
            XCTAssertFalse(AxisThinning.fits(position: 0.5, labelWidth: bad, plotWidth: 200, placement: .fromLine), "\(bad)")
        }
        XCTAssertFalse(AxisThinning.fits(position: .nan, labelWidth: 10, plotWidth: 200, placement: .centred))
    }

    func testALoneLabelAtTheEdgeIsLeftOutNotCut() {
        // A week's date 5 % in from the left of a 240-point plot, 70 points wide when centred: it would hang
        // off the left edge, so it is not shown, and the next date that fits is kept.
        XCTAssertEqual(AxisThinning.shown(["Sep 5", "Sep 12"], positions: [0.05, 0.5], labelWidth: 70, gap: 8,
                                          plotWidth: 240, placement: .centred), ["Sep 12"])
        // A night's clock label near the right end runs past it from its line: left out, the earlier one kept.
        XCTAssertEqual(AxisThinning.shown(["00:00", "04:00"], positions: [0.16, 0.9], labelWidth: 90, gap: 8,
                                          plotWidth: 230, placement: .fromLine), ["00:00"])
        // Nothing fits: nothing is shown (the lines still are, in the app).
        XCTAssertEqual(AxisThinning.shown(["a"], positions: [0.99], labelWidth: 90, gap: 8, plotWidth: 230,
                                          placement: .fromLine), [])
    }

    func testShownLabelsAreInsideAndApartForAnyWidth() {
        for plot in stride(from: 40.0, through: 400, by: 7) {
            for label in stride(from: 10.0, through: 160, by: 9) {
                for placement in [AxisThinning.Placement.fromLine, .centred] {
                    let shown = AxisThinning.shown(sixHours, positions: sixHours, labelWidth: label, gap: 8,
                                                   plotWidth: plot, placement: placement)
                    for p in shown {
                        XCTAssertTrue(AxisThinning.fits(position: p, labelWidth: label, plotWidth: plot, placement: placement))
                    }
                    for (a, b) in zip(shown, shown.dropFirst()) {
                        XCTAssertGreaterThanOrEqual((b - a) * plot, label + 8, "\(plot) \(label)")
                    }
                }
            }
        }
    }
}
