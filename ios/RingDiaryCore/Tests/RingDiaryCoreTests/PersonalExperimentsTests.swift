import Foundation
import XCTest
@testable import RingDiaryCore

/// The list of experiments: starting, ending, the days they cover, and experiments.json. Its answers are in
/// ExperimentResultsTests.
final class PersonalExperimentsTests: XCTestCase {
    private func day(_ offset: Int) -> String { IsoDay.iso(IsoDay.days("2026-10-01")! + offset)! }

    func testEveryTagStepsAndBedtimeCanBeTested() {
        XCTAssertEqual(ExperimentHabit.all.count, TagKind.allCases.count + 2)
        XCTAssertEqual(Set(ExperimentHabit.all.map(\.key)).count, ExperimentHabit.all.count)
        for habit in ExperimentHabit.all {
            XCTAssertEqual(ExperimentHabit(key: habit.key), habit)
            XCTAssertFalse(habit.symbol.isEmpty)
        }
        // Ids of 0.7.0's files.
        XCTAssertEqual(ExperimentHabit(key: "late_meal"), .tag(.lateMeal))
        XCTAssertNil(ExperimentHabit(key: "something_newer"))
    }

    func testATagExperimentStartsTodayForFourWeeks() throws {
        var log = ExperimentLog()
        let started = try XCTUnwrap(log.start(.tag(.alcohol), today: day(0)))
        XCTAssertEqual([started.startDay, "\(started.targetDays)", started.id], [day(0), "28", "alcohol-2026-10-01"])
        XCTAssertNil(log.start(.tag(.alcohol), today: "not a day"))
        XCTAssertEqual(log.experiments.count, 1)
    }

    /// The first day of the new run was in both runs before.
    func testStartingAgainEndsTheRunningOneTheDayBefore() {
        var log = ExperimentLog()
        log.start(.tag(.alcohol), today: day(0), targetDays: 14)
        log.start(.tag(.lateMeal), today: day(0), targetDays: 14)
        log.start(.tag(.alcohol), today: day(5), targetDays: 14)
        XCTAssertEqual(log.experiments.map(\.endedDay), [nil, nil, day(4)])
        // Twice on one day: nothing to end earlier than its own first day.
        log.start(.tag(.alcohol), today: day(5), targetDays: 14)
        XCTAssertEqual(log.experiments.map(\.endedDay), [nil, day(5), nil, day(4)])
        XCTAssertEqual(Set(log.experiments.map(\.id)).count, 4)
        XCTAssertEqual(log.experiments.map { $0.isRunning(today: day(5)) }, [true, false, true, false])
        // Finished and started again on one day: that day is the new one's.
        log.finish(id: log.experiments[0].id, on: day(8))
        log.start(.tag(.alcohol), today: day(8), targetDays: 14)
        XCTAssertEqual(log.experiments.map(\.endedDay).prefix(2), [nil, day(7)])
        // One that ran to its end keeps its days.
        log.start(.tag(.lateMeal), today: day(40), targetDays: 14)
        XCTAssertNil(log.experiments.first { $0.id == "late_meal-2026-10-01" }?.endedDay)
    }

    /// Steps and bedtime are read by the ring, so the answer is there at once.
    func testStepsLookBackOverTheLastFourWeeks() throws {
        var log = ExperimentLog()
        let first = try XCTUnwrap(log.start(.steps, today: day(30), targetDays: 14))
        XCTAssertEqual([first.startDay, "\(first.targetDays)"], [day(2), "28"])
        XCTAssertTrue(first.isOver(today: day(30), lastNightIn: true))
        XCTAssertFalse(first.isOver(today: day(30), lastNightIn: false), "its last night is last night")
        XCTAssertEqual(log.start(.steps, today: day(30)), first)
        log.start(.steps, today: day(35))
        log.start(.bedtime, today: day(35))
        XCTAssertEqual(log.experiments.count, 3)
        XCTAssertEqual(log.experiments.map(\.endedDay), [nil, nil, nil], "looking again changes no earlier one")
    }

    /// 0.7.0 said "Finished" on the morning of the last day, before that day and its night.
    func testItIsOverOnceItsLastNightIsIn() {
        let planned = PersonalExperiment(habit: .tag(.alcohol), startDay: day(0), targetDays: 14)
        var stopped = planned
        stopped.endedDay = day(5)
        for (e, last) in [(planned, 13), (stopped, 5)] {
            XCTAssertFalse(e.isOver(today: day(last), lastNightIn: true))
            XCTAssertFalse(e.isOver(today: day(last + 1), lastNightIn: false))
            XCTAssertTrue(e.isOver(today: day(last + 1), lastNightIn: true))
            XCTAssertTrue(e.isOver(today: day(last + 2), lastNightIn: false), "a night without the ring")
        }
    }

    func testOlderDaysCoverEveryNightOnceAndAMonthAtMost() {
        let base = IsoDay.days(day(0))!
        // `before` is the oldest trend day: 29 days before today.
        func ranges(_ e: [PersonalExperiment], before: Int) -> [ClosedRange<Int>] {
            ExperimentLog(experiments: e).olderDays(today: day(before + 29)).map { IsoDay.days($0.first)! - base...IsoDay.days($0.last)! - base }
        }
        let a = PersonalExperiment(habit: .tag(.alcohol), startDay: day(0), targetDays: 14)
        let b = PersonalExperiment(habit: .tag(.workout), startDay: day(10), targetDays: 60)
        let inside = PersonalExperiment(habit: .tag(.lateMeal), startDay: day(20), targetDays: 14)
        let new = PersonalExperiment(habit: .tag(.travel), startDay: day(95), targetDays: 28)
        XCTAssertEqual(ranges([new, inside, b, a], before: 90), [0...14, 15...44, 45...70])
        XCTAssertEqual(ranges([new, inside, b, a], before: 50), [0...14, 15...44, 45...49])
        XCTAssertEqual(ranges([new], before: 90), [])
        XCTAssertEqual(ranges([], before: 90), [])
        XCTAssertEqual(ranges([a], before: 0), [])

        let read = ExperimentLog(experiments: [a, inside]).olderDays(today: day(119))
        XCTAssertEqual([a, b, inside, new].map { ExperimentLog.isRead($0, today: day(119), read: read) }, [true, false, true, true])
        XCTAssertEqual([a, new].map { ExperimentLog.isRead($0, today: day(119), read: []) }, [false, true])
    }

    func testExperimentFileRoundTripAndDamagedPreservation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent(ExperimentFile.name)
        XCTAssertEqual(ExperimentFile.read(file), .none)

        var log = ExperimentLog()
        let started = try XCTUnwrap(log.start(.tag(.lateCaffeine), today: "2026-11-01", targetDays: 14))
        XCTAssertEqual(log.experiments.count, 1)

        try ExperimentFile.save(log, to: file, was: .none)
        let loaded = ExperimentFile.read(file)
        XCTAssertEqual(loaded, .log(log))

        // Finish, look back and save again
        log.finish(id: started.id, on: "2026-11-10")
        log.start(.bedtime, today: "2026-11-11")
        try ExperimentFile.save(log, to: file, was: loaded)
        XCTAssertEqual(ExperimentFile.read(file), .log(log))

        // Corrupt bytes -> read as .damaged, next save preserves original bytes in .damaged copy
        let bad = Data("not json".utf8)
        try bad.write(to: file)
        let damaged = ExperimentFile.read(file)
        XCTAssertEqual(damaged, .damaged(bad))
        try ExperimentFile.save(ExperimentLog(), to: file, was: damaged)
        XCTAssertEqual(try Data(contentsOf: ExperimentFile.damagedCopyURL(for: file)), bad)

        // Unreadable refuses to overwrite
        XCTAssertThrowsError(try ExperimentFile.save(log, to: file, was: .unreadable)) { err in
            XCTAssertEqual(err as? ExperimentFile.SaveError, .unreadableAtLoad)
        }
    }

    /// The bytes 0.7.0 wrote, and what 0.7.0 makes of ours: it reads schema 1 only, and drops a tag it doesn't know.
    func testFilesGoBothWaysBetweenThisVersionAnd070() throws {
        let old = Data(#"{"experiments":[{"ended_day":"2026-11-20","id":"alcohol-2026-11-07","start_day":"2026-11-07","tag":"alcohol","target_days":14,"title":"Alcohol & overnight recovery"}],"kind":"ring-diary-experiments","schema":1}"#.utf8)
        let log = try XCTUnwrap(ExperimentFile.decode(old))
        XCTAssertEqual(log.experiments, [PersonalExperiment(habit: .tag(.alcohol), startDay: "2026-11-07", targetDays: 14, endedDay: "2026-11-20")])
        XCTAssertEqual(ExperimentFile.encode(log), old, "tags alone stay readable for 0.7.0, byte for byte")

        var more = log
        more.start(.steps, today: "2026-12-20")
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: ExperimentFile.encode(more)) as? [String: Any])
        XCTAssertEqual(object["schema"] as? Int, 2, "0.7.0 keeps this file aside whole instead of dropping the steps")
        XCTAssertNil(ExperimentFile.decode(Data(#"{"experiments":[],"kind":"ring-diary-experiments","schema":3}"#.utf8)))
    }
}
