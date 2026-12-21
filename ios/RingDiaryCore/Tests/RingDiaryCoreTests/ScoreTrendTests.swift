import XCTest
@testable import RingDiaryCore

final class ScoreTrendTests: XCTestCase {
    private let labels = ["11 Nov", "12 Nov", "13 Nov", "14 Nov"]

    func testTodayInProgressIsKeptApartFromTheFinishedDays() {
        let row = ScoreTrend(scores: [80, 84, 61, 1], labels: labels, inProgress: true)
        XCTAssertEqual(row.finished, [80, 84, 61, nil])
        XCTAssertEqual(row.today, 1)
        XCTAssertEqual(row.floor, 50, "a morning's 1 must not stretch the row")
        XCTAssertNil(row.todayDot)
        XCTAssertEqual(row.title(chosen: nil), "1 so far")
        XCTAssertEqual(row.spoken, "Lowest 61, highest 84, latest 61. Today 1 so far.")
    }

    /// The owner's screenshot: an earlier finished day near 0 put today's 1 inside the row.
    func testALowFinishedDayPutsTodaysDotInTheRow() {
        let row = ScoreTrend(scores: [80, 5, 70, 1], labels: labels, inProgress: true)
        XCTAssertEqual(row.domain, 0...104)
        XCTAssertEqual(row.todayDot, 1)
        XCTAssertNil(row.finished.last!, "the line ends on yesterday")
    }

    func testAFinishedTodayIsAnOrdinaryDay() {
        let row = ScoreTrend(scores: [80, 84, 61, 72], labels: labels, inProgress: false)
        XCTAssertEqual(row.finished, [80, 84, 61, 72])
        XCTAssertNil(row.today)
        XCTAssertNil(row.todayDot)
        XCTAssertEqual(row.title(chosen: nil), "72")
        XCTAssertEqual(row.title(chosen: "14 Nov"), "14 Nov · 72")
        XCTAssertEqual(row.spoken, "Lowest 61, highest 84, latest 72")
    }

    func testBothEndsOfTheScaleAreLabelled() {
        XCTAssertEqual(ScoreTrend(scores: [79, 33, 90, 79], labels: labels, inProgress: false).ticks, [20, 100])
        XCTAssertEqual(ScoreTrend(scores: [79, 40, 90, 79], labels: labels, inProgress: false).ticks, [30, 100])
        XCTAssertEqual(ScoreTrend(scores: [99, 100, 98, 100], labels: labels, inProgress: false).ticks, [50, 100])
        XCTAssertEqual(ScoreTrend(scores: [3, nil, 98, 100], labels: labels, inProgress: false).ticks, [0, 100])
    }

    func testTheChosenDay() {
        let row = ScoreTrend(scores: [80, nil, 61, 7], labels: labels, inProgress: true)
        XCTAssertEqual(row.title(chosen: "11 Nov"), "11 Nov · 80")
        XCTAssertEqual(row.title(chosen: "12 Nov"), "12 Nov · no score")
        XCTAssertEqual(row.title(chosen: "14 Nov"), "14 Nov · 7 so far")
    }

    func testAMissingLatestDayIsNamed() {
        let row = ScoreTrend(scores: [80, 84, nil, nil], labels: labels, inProgress: false)
        XCTAssertEqual(row.title(chosen: nil), "12 Nov · 84")
        let waiting = ScoreTrend(scores: [80, 84, 61, nil], labels: labels, inProgress: true)
        XCTAssertNil(waiting.today)
        XCTAssertEqual(waiting.title(chosen: nil), "13 Nov · 61")
        XCTAssertEqual(waiting.spoken, "Lowest 61, highest 84, latest 61")
    }

    /// The first morning with a ring: only today's score, so the row makes room for its dot.
    func testOnlyTodayInProgress() {
        let row = ScoreTrend(scores: [nil, nil, nil, 7], labels: labels, inProgress: true)
        XCTAssertEqual(row.todayDot, 7)
        XCTAssertEqual(row.spoken, "Today 7 so far.")
        let empty = ScoreTrend(scores: [], labels: [], inProgress: true)
        XCTAssertNil(empty.title(chosen: nil))
        XCTAssertEqual(empty.spoken, "No readings")
    }

    func testStepsSpeakTodayApart() {
        XCTAssertEqual(DashboardWording.trendSummary(finished: [4000, 9000], today: 120, unit: "steps"),
                       "Lowest 4000 steps, highest 9000 steps, latest 9000 steps. Today 120 steps so far.")
        XCTAssertEqual(DashboardWording.trendSummary(finished: [4000, 9000], today: nil, unit: "steps"),
                       DashboardWording.rangeSummary([4000, 9000], unit: "steps"))
    }
}
