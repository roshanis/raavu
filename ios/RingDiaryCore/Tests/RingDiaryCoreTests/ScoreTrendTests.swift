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

    func testStepsFromTheDaysThemselves() {
        // Today so far: apart from the finished days, also when it is the day touched.
        let morning = StepsTrendDays(steps: [4000, nil, 9000, 120], labels: labels, inProgress: true)
        XCTAssertEqual(morning.finished, [4000, nil, 9000, nil])
        XCTAssertEqual(morning.today, 120)
        XCTAssertEqual((0..<4).map(morning.isFaded), [false, false, false, true])
        XCTAssertEqual(morning.title(chosen: nil), "120 so far")
        XCTAssertEqual(morning.title(chosen: "14 Nov"), "14 Nov · 120 so far")
        XCTAssertEqual(morning.title(chosen: "13 Nov"), "13 Nov · 9,000")
        XCTAssertEqual(morning.title(chosen: "12 Nov"), "12 Nov · no data")
        XCTAssertEqual(morning.title(chosen: "1 Jan"), "1 Jan · no data")
        XCTAssertEqual(morning.spoken, "Lowest 4000 steps, highest 9000 steps, latest 9000 steps. Today 120 steps so far.")
        // The same day finished.
        let evening = StepsTrendDays(steps: [4000, nil, 9000, 120], labels: labels, inProgress: false)
        XCTAssertNil(evening.today)
        XCTAssertFalse(evening.isFaded(3))
        XCTAssertEqual(evening.title(chosen: nil), "latest 120")
        XCTAssertEqual(evening.title(chosen: "14 Nov"), "14 Nov · 120")
        XCTAssertEqual(evening.spoken, "Lowest 120 steps, highest 9000 steps, latest 120 steps")
        // Today has no reading yet: nothing is faded, and the latest day is named.
        let waiting = StepsTrendDays(steps: [4000, 0, 9000, nil], labels: labels, inProgress: true)
        XCTAssertFalse(waiting.isFaded(3))
        XCTAssertEqual(waiting.title(chosen: nil), "13 Nov · 9,000")
        XCTAssertEqual(waiting.title(chosen: "14 Nov"), "14 Nov · no data")
        XCTAssertEqual(waiting.title(chosen: "12 Nov"), "12 Nov · 0", "0 steps is a count, not a missing day")
        XCTAssertEqual(waiting.spoken, "Lowest 0 steps, highest 9000 steps, latest 9000 steps")
        // 0 so far is a count too.
        XCTAssertEqual(StepsTrendDays(steps: [4000, 9000, 1, 0], labels: labels, inProgress: true).title(chosen: nil), "0 so far")
        let none = StepsTrendDays(steps: [nil, nil], labels: ["1 Nov", "2 Nov"], inProgress: true)
        XCTAssertNil(none.title(chosen: nil))
        XCTAssertEqual(StepsTrendDays(steps: [120], labels: [], inProgress: false).title(chosen: nil), "latest 120")
        XCTAssertEqual(none.spoken, "No readings")
    }

    func testOneStepIsNotOneSteps() {
        XCTAssertEqual(DashboardWording.trendSummary(finished: [], today: 1, unit: "steps"), "Today 1 step so far.")
        XCTAssertEqual(DashboardWording.rangeSummary([1, 2], unit: "steps"), "Lowest 1 step, highest 2 steps, latest 2 steps")
        XCTAssertEqual(DashboardWording.rangeSummary([1], unit: "bpm"), "Lowest 1 bpm, highest 1 bpm, latest 1 bpm")
    }

    func testStepsSpeakTodayApart() {
        XCTAssertEqual(DashboardWording.trendSummary(finished: [4000, 9000], today: 120, unit: "steps"),
                       "Lowest 4000 steps, highest 9000 steps, latest 9000 steps. Today 120 steps so far.")
        XCTAssertEqual(DashboardWording.trendSummary(finished: [4000, 9000], today: nil, unit: "steps"),
                       DashboardWording.rangeSummary([4000, 9000], unit: "steps"))
    }
}
