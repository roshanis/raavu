import Foundation
import XCTest
@testable import RingDiaryCore

/// A habit kept every day, against as many days before it. All nights are made up.
final class ExperimentKeptTests: XCTestCase {
    /// The first day of the habit, a Monday.
    private let first = IsoDay.days("2026-11-30")!
    private func day(_ offset: Int) -> String { IsoDay.iso(first + offset)! }
    private func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{a0}", with: " ") }

    /// Nights from two weeks before to the end; `bpm` by the day before the night, 0 is the first day of the habit.
    private func run(_ tag: TagKind, days: Int = 14, today: Int? = nil, ended: Int? = nil, lastNightIn: Bool = true,
                     worn: (Int) -> Bool = { _ in true }, warning: (Int) -> Int = { _ in 0 },
                     bpm: (Int) -> Double = { $0 < 0 ? 60 : 55 }, _ tap: (inout DayTagLog) -> Void) -> ExperimentOutcome {
        var log = DayTagLog()
        tap(&log)
        let nights = (-days - 3...days + 3).filter(worn).map { d in
            ExperimentDay(day: day(d + 1), inBedMinutes: 450 + d % 3, restingHR: bpm(d) + Double((d + 20) % 2), warningNights: warning(d))
        }
        let e = PersonalExperiment(habit: .tag(tag), startDay: day(0), targetDays: days, endedDay: ended.map(day), mode: .habit)
        return ExperimentEvaluator.evaluate(e, log: log, days: nights, today: day(today ?? days), lastNightIn: lastNightIn,
                                            locale: Locale(identifier: "en_GB"))
    }

    private static let weeks = "These are different weeks, so anything else that changed between them can be behind this too."

    func testAHabitTakenEveryDayIsPutNextToTheDaysBefore() throws {
        let out = run(.magnesium) { log in for d in 0..<14 where d != 5 { log.toggle(.magnesium, on: self.day(d)) } }
        XCTAssertEqual(out.experiment.title, "Magnesium every day")
        XCTAssertEqual([out.otherNights, out.habitNights], [14, 13])
        XCTAssertEqual(out.progressLine, "Finished 13 Dec · kept on 13 of 14 days")
        let hr = try XCTUnwrap(out.answer(.restingHR))
        XCTAssertEqual(plain(hr.sentence), "After magnesium, your resting heart rate runs 6 bpm lower than before.")
        XCTAssertEqual(hr.steps.map(\.name), ["14 days before", "Magnesium"])
        XCTAssertEqual(out.headline?.measure, .inBed)
        XCTAssertEqual(out.summaryLine, "After magnesium, your nights are about as long as before.")
        XCTAssertEqual(out.detailNote, Self.weeks)
        XCTAssertEqual(out.confidence, .clear)
    }

    func testGoingWithoutIsKeptOnDaysWithATapThatIsNotTheTag() throws {
        let out = run(.alcohol) { log in
            for d in [-3, -7, -10, -14, -15] { log.toggle(.alcohol, on: self.day(d)) }   // the last one is before the 14 days
            for d in 0..<14 {
                switch d {
                case 3: log.pick(.yes(1), for: .alcohol, on: self.day(d))
                case 6: break   // nothing tapped: not known
                case 0...7: log.pick(.no, for: .alcohol, on: self.day(d))
                default: log.toggle(.workout, on: self.day(d))
                }
            }
        }
        XCTAssertEqual(out.experiment.title, "No alcohol")
        XCTAssertEqual(out.progressLine, "Finished 13 Dec · kept on 12 of 14 days")
        XCTAssertEqual(plain(out.summaryLine), "After a day without alcohol, your resting heart rate runs 5 bpm lower than before.")
        XCTAssertEqual(try XCTUnwrap(out.headline).steps.map(\.name), ["14 days before", "No alcohol"])
        XCTAssertEqual(out.detailNote, Self.weeks + " Alcohol was tagged on 4 of the 14 days before.")
        let none = run(.alcohol) { log in for d in 0..<14 { log.toggleNothing(on: self.day(d)) } }
        XCTAssertEqual(none.detailNote, Self.weeks + " Alcohol was tagged on none of the 14 days before.")
    }

    func testAnAmountMakesSteps() throws {
        let out = run(.magnesium, days: 28, bpm: { $0 < 0 ? 60 : $0 % 2 == 0 ? 60 : 54 }) { log in
            for d in 0..<28 { log.pick(.yes(d % 2 == 0 ? 0 : 2), for: .magnesium, on: self.day(d)) }
        }
        let hr = try XCTUnwrap(out.answer(.restingHR))
        XCTAssertEqual(hr.steps.map(\.name), ["28 days before", "A little", "Some or a lot"])
        XCTAssertEqual(plain(hr.sentence), "After a little, your resting heart rate is about the same as before. After some or a lot, it runs 5 bpm lower.")
    }

    func testItNeedsTenNightsBeforeAndMostDaysKept() {
        let every: (inout DayTagLog) -> Void = { log in for d in 0..<14 { log.toggle(.magnesium, on: self.day(d)) } }
        let few = run(.magnesium, worn: { $0 >= -9 }, every)
        XCTAssertNil(few.headline)
        XCTAssertEqual(few.summaryLine, "An answer needs 10 nights from the 14 days before. There are 9.")
        XCTAssertNotNil(run(.magnesium, worn: { $0 >= -10 }, every).headline)
        XCTAssertEqual(few.detailNote, "It ended without an answer.")
        // Kept on 7 of 14 days: not most of them.
        let half = run(.magnesium) { log in for d in 0..<14 where d % 2 == 0 { log.toggle(.magnesium, on: self.day(d)) } }
        XCTAssertNil(half.headline)
        XCTAssertEqual(half.summaryLine, "An answer needs most days, and it was kept on 7 of 14 days.")
        XCTAssertNotNil(run(.magnesium) { log in for d in 0..<14 where d % 2 == 0 || d == 1 { log.toggle(.magnesium, on: self.day(d)) } }.headline)
    }

    func testTheLinesWhileItRuns() {
        let start = run(.coldShower, today: 0) { _ in }
        XCTAssertEqual(start.progressLine, "Day 1 of 14", "today isn't over")
        XCTAssertEqual(start.summaryLine, "Needs at least 7 nights after a cold shower. There are 0.")
        XCTAssertEqual(start.detailNote, "Today asks about it from the evening on. A day counts as kept once you tap Cold shower.")
        let third = run(.lateMeal, today: 2) { log in for d in 0..<2 { log.pick(.no, for: .lateMeal, on: self.day(d)) } }
        XCTAssertEqual(third.progressLine, "Day 3 of 14 · kept on 2 of 2 days")
        XCTAssertEqual(third.summaryLine, "Needs at least 7 nights after a day without a late meal. There are 2.")
        XCTAssertEqual(third.detailNote, "Today asks about it from the evening on. A day counts as kept once you say No, or tap any other tag or Nothing to tag.")
        XCTAssertEqual(run(.lateMeal, today: 2) { log in for d in 0..<3 { log.pick(.no, for: .lateMeal, on: self.day(d)) } }.progressLine,
                       "Day 3 of 14 · kept on 3 of 3 days", "today once it was tapped")
        // An answer can come before the end.
        XCTAssertNotNil(run(.lateMeal, today: 8) { log in for d in 0..<8 { log.pick(.no, for: .lateMeal, on: self.day(d)) } }.headline)
    }

    /// A day that was missed counts from its own tap on, so that an answer doesn't come and go overnight.
    func testAMissTodayCountsAsSoonAsItIsSaid() {
        for tag in [TagKind.alcohol, .magnesium] {
            let without = tag == .alcohol
            func days(_ today: Int) -> ExperimentOutcome {
                run(tag, today: today, lastNightIn: true) { log in
                    for d in 0..<14 { log.pick((d < 7) == without ? .no : .yes(nil), for: tag, on: self.day(d)) }
                }
            }
            for today in [13, 14] {
                XCTAssertNil(days(today).headline, "\(tag), day \(today)")
                XCTAssertEqual(days(today).summaryLine, "An answer needs most days, and it was kept on 7 of 14 days.", "\(tag), day \(today)")
            }
        }
        // Nothing said yet today: today is still open.
        XCTAssertEqual(run(.magnesium, today: 3) { log in for d in 0..<3 { log.toggle(.magnesium, on: self.day(d)) } }.progressLine,
                       "Day 4 of 14 · kept on 3 of 3 days")
    }

    /// Past its planned days it counts on, and a stop in tapping doesn't take the answer away. A miss that is said does count.
    func testTheAnswerStaysWhenNothingIsTappedAnyMore() {
        func after(_ today: Int, _ more: (inout DayTagLog) -> Void = { _ in }) -> ExperimentOutcome {
            var log = DayTagLog()
            for d in 0..<14 { log.pick(.no, for: .alcohol, on: day(d)) }
            more(&log)
            let nights = (-14...50).map { ExperimentDay(day: day($0 + 1), inBedMinutes: 450 + $0 % 3, restingHR: ($0 < 0 ? 60 : 55) + Double(($0 + 20) % 2)) }
            let e = PersonalExperiment(habit: .tag(.alcohol), startDay: day(0), targetDays: 14, mode: .habit, goesOn: true)
            return ExperimentEvaluator.evaluate(e, log: log, days: nights, today: day(today), lastNightIn: true, locale: Locale(identifier: "en_GB"))
        }
        let end = after(14)
        XCTAssertNotNil(end.headline)
        for today in [28, 45] {
            XCTAssertEqual(after(today).headline, end.headline)
            XCTAssertEqual(after(today).progressLine, "Day \(today + 1) · counts on until you finish it · kept on 14 of 14 days")
        }
        // Of 28 planned days, all count: stopping after 14 is keeping it on half of them.
        XCTAssertEqual(run(.alcohol, days: 28, today: 28) { log in for d in 0..<14 { log.pick(.no, for: .alcohol, on: self.day(d)) } }.summaryLine,
                       "An answer needs most days, and it was kept on 14 of 28 days.")
        let drinks = after(40) { log in for d in 20..<34 { log.toggle(.alcohol, on: self.day(d)) } }
        XCTAssertNil(drinks.headline)
        XCTAssertEqual(drinks.summaryLine, "An answer needs most days, and it was kept on 14 of 28 days.")
        // Within the planned days a day with nothing tapped is a day it wasn't kept.
        XCTAssertEqual(run(.alcohol, today: 14) { log in for d in 0..<7 { log.pick(.no, for: .alcohol, on: self.day(d)) } }.summaryLine,
                       "An answer needs most days, and it was kept on 7 of 14 days.")
    }

    func testTheNightBetweenTheTwoBelongsToTheDaysBefore() {
        // The night from the day before the start into its first morning: 90 bpm only there.
        let out = run(.magnesium, bpm: { $0 == -1 ? 90 : 60 }) { log in for d in 0..<14 { log.toggle(.magnesium, on: self.day(d)) } }
        let hr = out.answer(.restingHR)!
        XCTAssertEqual(hr.steps.map(\.nights), [14, 14])
        XCTAssertEqual(plain(hr.steps[0].value), "63 bpm")
        XCTAssertEqual(plain(hr.steps[1].value), "61 bpm")
    }

    func testWhatWasUnusualIsCountedForEachPeriod() {
        let out = run(.magnesium, warning: { $0 == -8 ? 3 : $0 == 10 ? 4 : 0 }) { log in
            for d in 0..<14 { log.toggle(.magnesium, on: self.day(d)) }
            for d in [-5, -4, 3] { log.toggle(.travel, on: self.day(d)) }
            for d in [-1, -2, -3] { log.toggle(.magnesium, on: self.day(d)) }
        }
        XCTAssertEqual(out.detailNote, Self.weeks + " Magnesium was tagged on 3 of the 14 days before. 2 nights before and 1 during were tagged Travel. "
                       + "On 3 nights before and 4 during, your body seemed to be working harder than usual.")
        XCTAssertTrue(run(.magnesium) { log in
            for d in 0..<14 { log.toggle(.magnesium, on: self.day(d)) }
            log.toggle(.travel, on: self.day(4))
        }.detailNote.hasSuffix(" 1 night during was tagged Travel."))
        // Away for most of it: one line about that, not two.
        XCTAssertEqual(run(.magnesium) { log in
            for d in -14..<0 { log.toggle(.workout, on: self.day(d)) }
            for d in 0..<14 { log.toggle(.magnesium, on: self.day(d)) }
            for d in 0..<10 { log.toggle(.travel, on: self.day(d)) }
            for d in [-9, -8, -7] { log.toggle(.travel, on: self.day(d)) }
        }.detailNote, Self.weeks + " Travel was also tagged on 10 of the 14 nights after magnesium (3 nights before and 10 during in all), "
                       + "so the two can't be told apart.")
    }

    /// In steps, the line is about the step where the change begins: as many trips before and during say nothing by themselves.
    func testTravelOnTheNightsOfOneStep() throws {
        func note(_ trips: [Int]) -> String {
            var log = DayTagLog()
            for d in -14..<0 { log.toggle(.workout, on: day(d)) }
            for d in 0..<14 { log.pick(.yes([3, 6, 9, 12].contains(d) ? 1 + d % 2 : 0), for: .magnesium, on: day(d)) }
            for d in trips { log.toggle(.travel, on: day(d)) }
            let nights = (-14..<14).map { d in
                ExperimentDay(day: day(d + 1), inBedMinutes: ([3, 6, 9, 12].contains(d) ? 480 : 420) + (d + 20) % 2, restingHR: 57)
            }
            let out = ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.magnesium), startDay: day(0), targetDays: 14, mode: .habit),
                                                   log: log, days: nights, today: day(14), lastNightIn: true)
            XCTAssertEqual(out.headline?.steps.map(\.begins), [false, false, true])
            return out.detailNote
        }
        XCTAssertTrue(note([-9, -8, -7, -6, 3, 4, 6, 9, 12]).hasSuffix(Self.weeks + " Travel was also tagged on 4 of the 4 nights after some or a lot "
                                                                      + "(4 nights before and 5 during in all), so the two can't be told apart."))
        XCTAssertTrue(note([3, 6, 9, 12]).hasSuffix(" (none before and 4 during in all), so the two can't be told apart."))
        XCTAssertTrue(note([-9, 3, 6, 9, 12]).hasSuffix(" (1 night before and 4 during in all), so the two can't be told apart."))
        XCTAssertTrue(note([-9, -8, -7, -6, 1, 2, 4, 5]).hasSuffix(Self.weeks + " 4 nights before and 4 during were tagged Travel."))
    }

    /// Only nights with the reading the card is about, resting heart rate here, are in its counts: not 5 trips without one.
    func testOnlyTheNightsBehindTheAnswerAreCounted() {
        var log = DayTagLog()
        for d in 0..<14 { log.pick(.no, for: .alcohol, on: day(d)) }
        for d in [-6, -5, -4, 2, 3, 4, 5] { log.toggle(.travel, on: day(d)) }
        let nights = (-14..<14).map { d in
            ExperimentDay(day: day(d + 1), inBedMinutes: 450, restingHR: [-6, -5, -4, 2, 3].contains(d) ? nil : 57 + Double((d + 20) % 2))
        }
        let out = ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.alcohol), startDay: day(0), targetDays: 14, mode: .habit),
                                               log: log, days: nights, today: day(14), lastNightIn: true)
        XCTAssertEqual(out.headline?.measure, .restingHR)
        XCTAssertTrue(out.detailNote.hasSuffix(" 2 nights during were tagged Travel."), out.detailNote)
    }

    func testStartingOneAndItsDaysToRead() throws {
        var log = ExperimentLog()
        XCTAssertNil(log.start(.tag(.travel), today: day(0), mode: .habit), "nobody travels every day for a test")
        XCTAssertNil(log.start(.steps, today: day(0), mode: .habit))
        log.start(.tag(.alcohol), today: day(-20))
        let e = try XCTUnwrap(log.start(.tag(.alcohol), today: day(0), targetDays: 14, mode: .habit))
        XCTAssertEqual(log.experiments.map(\.endedDay), [nil, day(-1)], "the one for the same tag ends the day before")
        XCTAssertTrue(e.isRunning(today: day(13)) && e.isRunning(today: day(14)), "until it is finished")
        XCTAssertEqual(ExperimentAsk.all(log, on: day(5)).map(\.line), ["No alcohol · day 6 of 14"])
        // Its days and as many before them are read from the ring's history once the trend days have left them.
        var alone = ExperimentLog(experiments: [e])
        alone.finish(id: e.id, on: day(13))
        XCTAssertEqual(alone.olderDays(today: day(60)), [.init(first: day(-14), last: day(14))])
        XCTAssertTrue(alone.canKeepGoing(alone.experiments[0], today: day(13)))
        XCTAssertEqual(TagKind.allCases.filter { $0.daily == nil }, [.travel, .highStress, .restDay])
    }

    func testTheFileKeepsTheMode() throws {
        var log = ExperimentLog()
        log.start(.tag(.magnesium), today: day(0), targetDays: 14, mode: .habit)
        let data = ExperimentFile.encode(log)
        XCTAssertEqual(ExperimentFile.decode(data), log)
        // 0.7.0 would show it as days with against days without: it keeps a file of schema 2 aside.
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schema"] as? Int, 2)
        var plain = ExperimentLog()
        plain.start(.tag(.magnesium), today: day(0), targetDays: 14)
        XCTAssertFalse(String(decoding: ExperimentFile.encode(plain), as: UTF8.self).contains("mode"))
        // A mode this version doesn't know, or on a tag it can't be for, is left out.
        for (tag, mode) in [("magnesium", "swap"), ("travel", "habit"), ("ring_steps", "habit")] {
            let text = #"{"experiments":[{"id":"a","mode":"\#(mode)","start_day":"2026-12-01","tag":"\#(tag)","target_days":14,"title":"t"}],"kind":"ring-diary-experiments","schema":2}"#
            XCTAssertEqual(ExperimentFile.decode(Data(text.utf8)), ExperimentLog(), tag + mode)
        }
    }

    func testEveryHabitReadsAsASentence() throws {
        for tag in TagKind.allCases where tag.daily != nil {
            let out = run(tag) { log in
                for d in 0..<14 { if tag.daily!.goesWithout { log.toggleNothing(on: self.day(d)) } else { log.toggle(tag, on: self.day(d)) } }
            }
            let answers = [try XCTUnwrap(out.headline)] + out.others
            XCTAssertTrue(answers.contains { plain($0.sentence).hasSuffix("your resting heart rate runs 5 bpm lower than before.") }, tag.label)
            for text in answers.map(\.sentence) + [out.detailNote, out.experiment.title] {
                XCTAssertFalse(text.contains("  ") || text.contains("\u{2014}") || text.contains(".."), text)
            }
        }
    }
}
