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
        // Twice on one day, also after Finish: that day is in one run only.
        log.finish(id: log.experiments[0].id, on: day(5))
        log.start(.tag(.alcohol), today: day(5), targetDays: 28)
        XCTAssertEqual(log.experiments.map(\.endedDay), [nil, nil, day(4)])
        XCTAssertEqual(log.experiments.map(\.id), ["alcohol-\(day(5))", "late_meal-\(day(0))", "alcohol-\(day(0))"])
        XCTAssertEqual(log.experiments.map(\.targetDays), [28, 14, 14])
        XCTAssertEqual(log.experiments.map { $0.isRunning(today: day(5)) }, [true, true, false])
        // Finished and started again on one day: that day is the new one's.
        log.finish(id: log.experiments[0].id, on: day(8))
        log.start(.tag(.alcohol), today: day(8), targetDays: 14)
        XCTAssertEqual(log.experiments.map(\.endedDay).prefix(2), [nil, day(7)])
        // One that counted on ends too; one from 0.7.0 that was over keeps its days.
        log.start(.tag(.lateMeal), today: day(40), targetDays: 14)
        XCTAssertEqual(log.experiments.first { $0.id == "late_meal-2026-10-01" }?.endedDay, day(39))
        var old = ExperimentLog(experiments: [PersonalExperiment(habit: .tag(.lateMeal), startDay: day(0), targetDays: 14)])
        old.start(.tag(.lateMeal), today: day(40), targetDays: 14)
        XCTAssertNil(old.experiments[1].endedDay)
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

    func testAnExperimentCountsOnUntilItIsFinished() throws {
        var log = ExperimentLog()
        let id = try XCTUnwrap(log.start(.tag(.alcohol), today: "2026-12-01", targetDays: 14)).id
        for today in ["2026-12-14", "2026-12-15", "2027-03-01", "2029-12-01"] {
            XCTAssertTrue(log.experiments[0].isRunning(today: today), today)
            XCTAssertFalse(log.experiments[0].isOver(today: today, lastNightIn: true) || log.experiments[0].isPast(today: today), today)
            XCTAssertFalse(log.canKeepGoing(log.experiments[0], today: today), "it does")
        }
        XCTAssertEqual(ExperimentAsk.all(log, on: "2026-12-14").map(\.line), ["Alcohol experiment · day 14 of 14"])
        XCTAssertEqual(ExperimentAsk.all(log, on: "2026-12-15").map(\.line), ["Alcohol experiment · day 15"])
        log.finish(id: id, on: "2027-01-05")
        XCTAssertEqual(log.experiments[0].span?.count, 36, "all its days, not only the planned ones")
        XCTAssertTrue(log.experiments[0].isOver(today: "2027-01-06", lastNightIn: true))
        XCTAssertTrue(log.experiments[0].isPast(today: "2027-01-13"))
        // The ones the ring reads look back, so they end with their days.
        log.start(.steps, today: "2026-12-14")
        XCTAssertFalse(log.experiments[0].goesOn || log.canKeepGoing(log.experiments[0], today: "2026-12-14"))
    }

    func testAnExperimentThatIsOverCanKeepGoingForAWeek() throws {
        // One from 0.7.0 ended with its planned days.
        var log = ExperimentLog(experiments: [PersonalExperiment(habit: .tag(.alcohol), startDay: "2026-12-01", targetDays: 14)])
        let id = log.experiments[0].id
        func can(_ today: String) -> Bool { log.canKeepGoing(log.experiments.first { $0.id == id }!, today: today) }
        XCTAssertFalse(can("2026-12-13"))
        XCTAssertTrue(can("2026-12-14"), "its last day")
        XCTAssertTrue(can("2026-12-21"))
        XCTAssertFalse(can("2026-12-22"), "it is among the past ones by then")
        log.keepGoing(id: id, today: "2026-12-22")
        XCTAssertFalse(log.experiments[0].goesOn)
        log.keepGoing(id: id, today: "2026-12-20")
        XCTAssertTrue(log.experiments[0].isRunning(today: "2027-02-01"))
        XCTAssertEqual(log.experiments[0].targetDays, 14, "the plan stays")
        // Finished by hand, and taken up again.
        log.finish(id: id, on: "2027-02-02")
        XCTAssertFalse(log.experiments[0].isRunning(today: "2027-02-02"))
        XCTAssertTrue(can("2027-02-02"))
        log.keepGoing(id: id, today: "2027-02-04")
        XCTAssertTrue(log.experiments[0].isRunning(today: "2027-02-04"))
        // Started again: the first one ended the day before, and stays ended.
        log.start(.tag(.alcohol), today: "2027-02-06")
        XCTAssertFalse(can("2027-02-06"))
        log.start(.tag(.lateMeal), today: "2027-02-06")
        log.finish(id: log.experiments[0].id, on: "2027-02-07")
        XCTAssertTrue(log.canKeepGoing(log.experiments[0], today: "2027-02-08"), "another tag's experiment is not in the way")
    }

    /// 0.7.0 would drop an experiment on a tag it doesn't know, so it gets a schema it keeps aside whole.
    func testATagThatIsNewIn071IsWrittenAsSchema2() throws {
        for tag in TagKind.allCases {
            var log = ExperimentLog()
            log.start(.tag(tag), today: day(0))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: ExperimentFile.encode(log)) as? [String: Any])
            let new = ["morning_sunlight", "evening_walk", "reading_before_bed", "evening_meditation"].contains(tag.rawValue)
            XCTAssertEqual(object["schema"] as? Int, new ? 2 : 1, tag.rawValue)
        }
    }

    func testTheFileKeepsWhetherItGoesOn() throws {
        var log = ExperimentLog()
        log.start(.tag(.alcohol), today: day(0), targetDays: 14)
        let data = ExperimentFile.encode(log), text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(ExperimentFile.decode(data), log)
        // 0.7.0 reads schema 1 and passes over what it doesn't know: there the experiment ends with its 14 days.
        XCTAssertTrue(text.contains("\"goes_on\":true") && text.contains("\"schema\":1"), text)
        XCTAssertEqual(ExperimentFile.decode(Data(text.replacingOccurrences(of: "true", with: "\"yes\"").utf8))?.experiments, [])
    }

    func testAnExperimentIsPastAWeekAfterItsLastDay() {
        var e = PersonalExperiment(habit: .tag(.alcohol), startDay: "2026-12-01", targetDays: 14)
        XCTAssertFalse(e.isPast(today: "2026-12-21"))
        XCTAssertTrue(e.isPast(today: "2026-12-22"))
        e.endedDay = "2026-12-03"
        XCTAssertTrue(e.isPast(today: "2026-12-11"))
        XCTAssertFalse(e.isPast(today: "2026-12-10"))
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
        XCTAssertEqual(ranges([new, inside, b, a], before: 90), [0...29, 30...59, 60...70])
        XCTAssertEqual(ranges([new, inside, b, a], before: 50), [0...29, 30...49])
        // Steps looked back on day after day are one stretch: 40 days in two reads, not 12.
        let daily = (0..<12).map { PersonalExperiment(habit: .steps, startDay: day($0)) }
        XCTAssertEqual(ranges(daily, before: 90), [0...29, 30...39])
        let apart = PersonalExperiment(habit: .tag(.travel), startDay: day(40), targetDays: 7)
        XCTAssertEqual(ranges([a, apart], before: 90), [0...14, 40...47])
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

    /// One damaged entry is not dropped for good at the next save, and a stopped run does not start again.
    func testOneDamagedEntryIsKeptAside() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(ExperimentFile.name)
        var log = ExperimentLog()
        log.start(.tag(.alcohol), today: "2026-11-01")
        log.finish(id: "alcohol-2026-11-01", on: "2026-11-10")
        log.start(.steps, today: "2026-12-20")
        let whole = String(decoding: ExperimentFile.encode(log), as: UTF8.self)
        for (good, bad, left) in [("ring_steps\"", "ring_stops\"", "alcohol-2026-11-01"), ("2026-11-10", "2026-11-1x", "ring_steps-2026-11-22"),
                                  (":28,", ":2800,", nil), ("\"title\":\"Steps & sleep\"}", "\"title\":\"Steps & sleep\"},7", "both")] as [(String, String, String?)] {
            let text = whole.replacingOccurrences(of: good, with: bad)
            XCTAssertNotEqual(text, whole)
            try Data(text.utf8).write(to: file)
            let read = ExperimentFile.read(file)
            let entries = try XCTUnwrap(read.shownLog)
            XCTAssertEqual(entries.experiments.map(\.id), left == "both" ? log.experiments.map(\.id) : left.map { [$0] } ?? [])
            XCTAssertEqual(read, .partly(entries, Data(text.utf8)))
            XCTAssertEqual(read.notice, ExperimentEvaluator.someDamagedNotice)
            var next = entries
            next.start(.tag(.magnesium), today: "2026-12-21")
            try ExperimentFile.save(next, to: file, was: read)
            XCTAssertEqual(ExperimentFile.read(file), .log(next))
            XCTAssertNil(ExperimentFile.read(file).notice)
            let copy = ExperimentFile.damagedCopyURL(for: file)
            XCTAssertEqual(try Data(contentsOf: copy), Data(text.utf8))
            try FileManager.default.removeItem(at: copy)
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

    /// A tag has one experiment at a time, so the list says which of the two kinds runs.
    func testTheListSaysWhichKindRuns() {
        XCTAssertEqual(ExperimentMode.habit.runningLabel(chosen: .habit), "Running")
        XCTAssertEqual(ExperimentMode.days.runningLabel(chosen: .habit), "Compare days is running")
        XCTAssertEqual(ExperimentMode.habit.runningLabel(chosen: .days), "Try a habit is running")
    }
}
