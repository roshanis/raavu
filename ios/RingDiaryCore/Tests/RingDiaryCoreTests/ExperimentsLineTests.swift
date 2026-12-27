import XCTest
@testable import RingDiaryCore

/// The one line on Today and Trends that opens "Experiments and habits".
final class ExperimentsLineTests: XCTestCase {
    private func line(_ log: ExperimentLog, _ today: String, opened: String = "") -> ExperimentsLine {
        ExperimentsLine(log, today: today, opened: opened)
    }

    func testWithNothingRunningItInvites() {
        XCTAssertEqual(line(ExperimentLog(), "2026-03-01").text, "Try one")
        var log = ExperimentLog()
        log.start(.steps, today: "2026-03-01")
        XCTAssertEqual(line(log, "2026-03-01").text, "Try another", "steps look back, so nothing runs")
        XCTAssertFalse(line(log, "2026-03-01").isNew, "its answer was there at once")
    }

    func testOneRunningIsNamedWithItsDay() {
        var log = ExperimentLog()
        log.start(.tag(.lateMeal), today: "2026-03-01")
        XCTAssertEqual(line(log, "2026-03-06").text, "Late meal · day 6 of 28")
        XCTAssertEqual(line(log, "2026-03-06").short, "Day 6 of 28")
        log.start(.tag(.alcohol), today: "2026-03-06", targetDays: 14, mode: .habit)
        XCTAssertEqual(line(log, "2026-03-06").text, "2 running")
        var habit = ExperimentLog()
        habit.start(.tag(.alcohol), today: "2026-03-01", targetDays: 14, mode: .habit)
        XCTAssertEqual(line(habit, "2026-03-02").text, "No alcohol · day 2 of 14")
        habit = ExperimentLog()
        habit.start(.tag(.magnesium), today: "2026-03-01", targetDays: 14, mode: .habit)
        XCTAssertEqual(line(habit, "2026-03-02").text, "Magnesium · day 2 of 14")
    }

    func testPlannedDaysThatAreOverAreNewUntilThePageIsOpened() {
        var log = ExperimentLog()
        log.start(.tag(.lateMeal), today: "2026-03-01", targetDays: 14)
        XCTAssertFalse(line(log, "2026-03-14").isNew, "the night of the last day is still to come")
        let done = line(log, "2026-03-15", opened: "2026-03-14")
        XCTAssertEqual(done, line(log, "2026-03-20", opened: "2026-03-01"))
        XCTAssertEqual([done.text, done.short], ["Late meal · 14 days done", "14 days done"])
        XCTAssertTrue(done.isNew)
        // It counts on, and the line goes back to its day.
        XCTAssertEqual(line(log, "2026-03-16", opened: "2026-03-15").text, "Late meal · day 16")
        XCTAssertFalse(line(log, "2026-03-16", opened: "2026-03-15").isNew)
    }

    func testOneThatWasFinishedOrIsLongOverIsNotNew() {
        var log = ExperimentLog()
        let id = log.start(.tag(.lateMeal), today: "2026-03-01", targetDays: 14)?.id ?? ""
        log.finish(id: id, on: "2026-03-15")
        XCTAssertEqual(line(log, "2026-03-16").text, "Try another")
        // From 0.7.0, which ended them with their planned days.
        let old = ExperimentLog(experiments: [PersonalExperiment(habit: .tag(.workout), startDay: "2026-03-01", targetDays: 14)])
        XCTAssertEqual(line(old, "2026-03-15").text, "Workout · 14 days done")
        XCTAssertFalse(line(old, "2026-03-22").isNew)
    }

    func testTheSampleShowsTheRunningOne() {
        XCTAssertEqual(line(ExperimentSample(today: "2026-03-30").log, "2026-03-30").text, "Late meal · day 24 of 28")
    }
}
