import Foundation
import XCTest
@testable import RingDiaryCore

/// How much, how many or how late: what is saved, and how an experiment sorts its nights by it. All days are made up.
final class TagAmountsTests: XCTestCase {
    private let day = "2026-12-01"

    private func saved(_ log: DayTagLog) throws -> DayTagLog { try XCTUnwrap(DayTagFile.decode(DayTagFile.encode(log))) }

    // MARK: what a tap does

    func testATapOnTheTagIsStillAPlainYes() throws {
        var log = DayTagLog()
        log.toggle(.alcohol, on: day)
        XCTAssertEqual(log.taps, [day: ["alcohol"]])
        XCTAssertEqual(log.answer(for: .alcohol, on: day), .yes(nil))
        XCTAssertNil(log.answer(for: .lateMeal, on: day))
        XCTAssertEqual(log.amounts(on: day), [])
        XCTAssertEqual(try saved(log), log)
    }

    func testAnAmountPutsTheTagOnAndASecondTapLeavesAPlainYes() throws {
        var log = DayTagLog()
        log.toggleNothing(on: day)
        log.pick(.yes(1), for: .alcohol, on: day)
        XCTAssertEqual(log.taps, [day: ["alcohol", "alcohol:2"]])
        XCTAssertEqual(try saved(log), log)
        XCTAssertEqual(log.tags(on: day), [.alcohol])
        XCTAssertEqual(log.amounts(on: day), ["Alcohol: 2"])
        XCTAssertEqual(log.names(on: day), ["Alcohol"])
        XCTAssertEqual(log.unknownIDs(on: day), [])
        log.pick(.yes(2), for: .alcohol, on: day)
        XCTAssertEqual(log.taps, [day: ["alcohol", "alcohol:3_or_more"]])
        log.pick(.yes(2), for: .alcohol, on: day)
        XCTAssertEqual(log.taps, [day: ["alcohol"]])
        // Taking the tag off takes its amount with it.
        log.pick(.yes(0), for: .alcohol, on: day)
        log.toggle(.alcohol, on: day)
        XCTAssertEqual(log.days, [:])
    }

    /// "No" is an answer about one habit. The Daily tags comparisons, which count a day once something was tapped for it,
    /// don't take it for an answer about every other tag.
    func testNoIsAnAnswerForThatTagAlone() throws {
        var log = DayTagLog()
        log.pick(.no, for: .alcohol, on: day)
        XCTAssertEqual(log.taps, [day: ["alcohol:no"]])
        XCTAssertEqual(try saved(log), log)
        XCTAssertEqual(log.answer(for: .alcohol, on: day), .no)
        XCTAssertTrue(log.counts(for: .alcohol, on: day))
        XCTAssertFalse(log.counts(for: .lateMeal, on: day))
        XCTAssertFalse(log.hasEntry(day))
        XCTAssertEqual(log.tags(on: day), [])
        XCTAssertEqual(log.unknownIDs(on: day), [])
        XCTAssertEqual(log.amounts(on: day), ["Alcohol: No"])
        log.toggle(.lateMeal, on: day)
        XCTAssertEqual(log.answer(for: .alcohol, on: day), .no)
        log.pick(.yes(0), for: .alcohol, on: day)
        XCTAssertEqual(log.taps, [day: ["late_meal", "alcohol", "alcohol:1"]])
        log.pick(.no, for: .alcohol, on: day)
        XCTAssertEqual(log.taps, [day: ["late_meal", "alcohol:no"]])
        log.pick(.no, for: .alcohol, on: day)
        XCTAssertEqual(log.taps, [day: ["late_meal"]])
        XCTAssertNil(log.answer(for: .alcohol, on: day))
        XCTAssertTrue(log.counts(for: .alcohol, on: day), "another tag counts as a day without it, as before")
    }

    func testNothingToTagIsANoForEveryTag() {
        var log = DayTagLog()
        log.pick(.yes(2), for: .workout, on: day)
        log.pick(.no, for: .alcohol, on: day)
        log.toggleNothing(on: day)
        XCTAssertEqual(log.taps, [day: ["nothing"]])
        XCTAssertEqual(log.answer(for: .workout, on: day), .no)
        log.pick(.no, for: .workout, on: day)
        XCTAssertEqual(log.taps, [day: ["nothing"]])
        XCTAssertEqual(log.amounts(on: day), [])
        log.toggle(.workout, on: day)
        XCTAssertEqual(log.taps, [day: ["workout"]])
    }

    // MARK: other versions of the app

    /// What 0.7.0 leaves in the file. It keeps every id it doesn't know, whatever is tapped, so an amount can be left
    /// behind by its tag, and a "No" can stand beside a tag tapped later.
    func testWhatAnOlderVersionLeavesIsReadRight() {
        let left = DayTagLog(days: ["2026-12-01": ["alcohol:2"], "2026-12-02": ["alcohol:2", "nothing"],
                                    "2026-12-03": ["alcohol:no", "alcohol"], "2026-12-04": ["alcohol:2", "late_meal"]])
        XCTAssertNil(left.answer(for: .alcohol, on: "2026-12-01"))
        XCTAssertFalse(left.hasEntry("2026-12-01"))
        XCTAssertFalse(left.counts(for: .alcohol, on: "2026-12-01"))
        XCTAssertEqual(left.answer(for: .alcohol, on: "2026-12-02"), .no)
        XCTAssertEqual(left.answer(for: .alcohol, on: "2026-12-03"), .yes(nil))
        XCTAssertNil(left.answer(for: .alcohol, on: "2026-12-04"))
        XCTAssertTrue(left.counts(for: .alcohol, on: "2026-12-04"))
        for d in ["2026-12-01", "2026-12-02", "2026-12-04"] { XCTAssertEqual(left.amounts(on: d), []) }
        var log = left
        log.toggle(.alcohol, on: "2026-12-01")
        XCTAssertEqual(log.taps["2026-12-01"], ["alcohol"], "an amount left behind doesn't come back")
    }

    /// The file keeps the form 0.7.0 reads: schema 1, and for each day a list of ids.
    func testAnOlderVersionCanReadTheFile() throws {
        var log = DayTagLog()
        log.pick(.yes(0), for: .lateMeal, on: day)
        log.pick(.no, for: .alcohol, on: day)
        XCTAssertEqual(String(decoding: DayTagFile.encode(log), as: UTF8.self),
                       #"{"days":{"2026-12-01":["late_meal","late_meal:before_8","alcohol:no","new_tags_shown"]},"kind":"ring-diary-tags","schema":1}"#)
    }

    func testAnswersOfANewerVersionAreKept() throws {
        var log = try XCTUnwrap(DayTagFile.decode(Data(#"{"days":{"2026-12-01":["alcohol","alcohol:7_or_more"]},"kind":"ring-diary-tags","schema":1}"#.utf8)))
        XCTAssertEqual(log.answer(for: .alcohol, on: day), .yes(nil))
        XCTAssertEqual(log.unknownIDs(on: day), ["alcohol:7_or_more"])
        log.pick(.yes(1), for: .alcohol, on: day)
        log.toggle(.alcohol, on: day)
        log.toggleNothing(on: day)
        XCTAssertEqual(log.taps[day], ["alcohol:7_or_more", "nothing"])
    }

    func testEveryTagHasThreeAmountsAndItsOwnIDs() {
        var ids: Set<String> = []
        for tag in TagKind.allCases {
            XCTAssertEqual(tag.amountChoices.map(\.answer), [.no, .yes(0), .yes(1), .yes(2)])
            XCTAssertEqual(tag.dial.labels.count, 3)
            XCTAssertEqual(Set(tag.dial.labels).count, 3)
            XCTAssertEqual(tag.dial.ids.count, 3)
            XCTAssertTrue(tag.amountQuestion.hasSuffix("?"))
            for id in DayTagLog.answerIDs(for: tag) {
                XCTAssertTrue(ids.insert(id).inserted, id)
                XCTAssertNil(TagKind(rawValue: id))
                XCTAssertTrue(id.hasPrefix(tag.rawValue + ":"))
            }
        }
        XCTAssertEqual(ids, DayTagLog.answerIDs)
        // In saved data for good: a changed id would lose what was answered.
        XCTAssertEqual(ids.sorted().joined(separator: " "), """
            alcohol:1 alcohol:2 alcohol:3_or_more alcohol:no cold_shower:a_lot cold_shower:little \
            cold_shower:no cold_shower:some evening_meditation:a_lot evening_meditation:little \
            evening_meditation:no evening_meditation:some evening_walk:a_lot evening_walk:little \
            evening_walk:no evening_walk:some high_stress:a_lot high_stress:little high_stress:no \
            high_stress:some late_caffeine:afternoon late_caffeine:evening late_caffeine:night \
            late_caffeine:no late_meal:8_to_10 late_meal:after_10 late_meal:before_8 late_meal:no \
            late_screen:hour late_screen:little late_screen:longer late_screen:no magnesium:a_lot \
            magnesium:little magnesium:no magnesium:some morning_sunlight:a_lot morning_sunlight:little \
            morning_sunlight:no morning_sunlight:some morning_walk:a_lot morning_walk:little morning_walk:no \
            morning_walk:some reading_before_bed:a_lot reading_before_bed:little reading_before_bed:no \
            reading_before_bed:some rest_day:a_lot rest_day:little rest_day:no rest_day:some travel:a_lot \
            travel:little travel:no travel:some workout:easy workout:hard workout:medium workout:no
            """)
    }

    /// Any order of taps on a day, also one that 0.7.0 saved: it never says two things about a tag, ids of another version
    /// stay, an answer about one tag changes nothing for another, and the file gives back what was saved.
    func testRandomTapsKeepTheDayInOrder() throws {
        var state: UInt64 = 20_261_225
        func next(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(n))
        }
        let tags: [TagKind] = [.lateMeal, .alcohol, .eveningWalk, .readingBeforeBed]
        let starts = [["gym"], ["nothing"], ["late_meal"], ["gym", "nothing"], []]
        var log = DayTagLog(), start: [String] = []
        for step in 0..<6_000 {
            if step % 12 == 0 {
                start = starts[next(starts.count)]
                log = DayTagLog(days: [day: start])
            }
            let tag = tags[next(tags.count)], was = log, before = log.days[day] ?? []
            let others = TagKind.allCases.filter { $0 != tag }
            switch next(5) {
            case 0: log.toggle(tag, on: day)
            case 1: log.toggleNothing(on: day)
            case 2:
                log.pick(.no, for: tag, on: day)
                XCTAssertEqual(others.map { log.answer(for: $0, on: day) }, others.map { was.answer(for: $0, on: day) }, "step \(step)")
            default:
                log.pick(.yes(next(3)), for: tag, on: day)
                XCTAssertTrue(before.isEmpty || others.allSatisfy { log.offers($0, on: day) == was.offers($0, on: day) }, "step \(step)")
            }
            let ids = log.days[day] ?? []
            XCTAssertEqual(Set(ids).count, ids.count, "step \(step)")
            XCTAssertEqual(ids.contains("gym"), start.contains("gym"), "step \(step)")
            for t in TagKind.allCases {
                let said = ids.filter { DayTagLog.answerIDs(for: t).contains($0) }
                XCTAssertLessThanOrEqual(said.count, 1, "step \(step)")
                if let one = said.first { XCTAssertEqual(one.hasSuffix(":no"), !ids.contains(t.rawValue), "step \(step)") }
                if ids.contains("nothing") {
                    // Beside one that 0.7.0 saved, a "No" for a tag that 0.7.0 didn't offer.
                    let own = ExperimentFile.newTags.contains(t) && !ids.contains(DayTagLog.newTagsShown)
                    XCTAssertTrue((said.isEmpty || own) && !ids.contains(t.rawValue), "step \(step)")
                }
                // Only the row's own two answers take a "No" back, and "Nothing to tag", which then says it.
                if t != tag, before.contains(t.rawValue + ":no") { XCTAssertEqual(log.answer(for: t, on: day), .no, "step \(step)") }
            }
            XCTAssertEqual(try saved(log), log)
        }
    }

    // MARK: the row on Today

    func testTheQuestionIsOpenOnceTheTagIsOnAndFromTheEveningOn() throws {
        var experiments = ExperimentLog()
        experiments.start(.tag(.alcohol), today: "2026-12-01", targetDays: 14)
        experiments.start(.steps, today: "2026-12-03")
        experiments.start(.tag(.lateMeal), today: "2026-12-04", targetDays: 28)
        let asks = ExperimentAsk.all(experiments, on: "2026-12-06")
        XCTAssertEqual(asks.map(\.line), ["Late meal experiment · day 3 of 28", "Alcohol experiment · day 6 of 14"])
        XCTAssertEqual(ExperimentAsk.all(experiments, on: "2026-12-14").map(\.tag), [.lateMeal, .alcohol])
        XCTAssertEqual(ExperimentAsk.all(experiments, on: "2026-12-15").map(\.line), ["Late meal experiment · day 12 of 28", "Alcohol experiment · day 15"])
        XCTAssertEqual(ExperimentAsk.all(experiments, on: "2026-11-30"), [])
        experiments.finish(id: "alcohol-2026-12-01", on: "2026-12-06")
        XCTAssertEqual(ExperimentAsk.all(experiments, on: "2026-12-07").map(\.tag), [.lateMeal])
        XCTAssertEqual(ExperimentAsk.all(experiments, on: "2026-12-06").count, 2, "its last day can still be answered")

        let alcohol = try XCTUnwrap(asks.last)
        var log = DayTagLog()
        XCTAssertFalse(alcohol.isOpen(log, on: day, evening: false))
        XCTAssertTrue(alcohol.isOpen(log, on: day, evening: true))
        log.pick(.no, for: .alcohol, on: day)
        XCTAssertTrue(alcohol.isOpen(log, on: day, evening: false), "an early No stays in sight and can be changed")
        log.toggle(.alcohol, on: day)
        XCTAssertTrue(alcohol.isOpen(log, on: day, evening: false))
        log.toggleNothing(on: day)
        XCTAssertFalse(alcohol.isOpen(log, on: day, evening: false))
        XCTAssertTrue(alcohol.isOpen(log, on: day, evening: true))
        // From 18:00, and for a day that is past (an evening's tags tapped after midnight) at any time.
        XCTAssertFalse(ExperimentAsk.asks(day: day, today: day, minuteOfDay: 17 * 60 + 59))
        XCTAssertTrue(ExperimentAsk.asks(day: day, today: day, minuteOfDay: 18 * 60))
        XCTAssertTrue(ExperimentAsk.asks(day: day, today: "2027-01-01", minuteOfDay: 30))
        XCTAssertFalse(ExperimentAsk.asks(day: "2027-01-01", today: "2026-12-31", minuteOfDay: 20 * 60), "not a day ahead, over the date line")
    }

    // MARK: the steps

    private func nights(_ n: Int, _ bpm: Double) -> [ExperimentEvaluator.Night] {
        (0..<n).map { .init(weekend: false, values: [.restingHR: bpm + ($0 % 2 == 0 ? 0.5 : -0.5)]) }
    }

    private func sorted(_ amounts: [Int], plain: Int = 0) -> ExperimentEvaluator.Sorted {
        let given = amounts.enumerated().flatMap { step, n in nights(n, 57).map { (amount: Optional(step), night: $0) } }
        return ExperimentEvaluator.sort(.alcohol, with: given + nights(plain, 57).map { (nil, $0) }, without: nights(8, 56))
    }

    /// The cut takes the most even numbers of nights, and the lower one when both are as even.
    func testTheCutDependsOnTheNumbersOfNightsAlone() {
        for (amounts, rows, counts) in [
            ([6, 3, 3], ["1 drink", "2 or more"], [6, 6]), ([3, 3, 6], ["1 or 2 drinks", "3 or more"], [6, 6]),
            ([4, 4, 4], ["1 drink", "2 or more"], [4, 8]), ([1, 6, 5], ["1 or 2 drinks", "3 or more"], [7, 5]),
            ([5, 7, 1], ["1 drink", "2 or more"], [5, 8]), ([2, 1, 3], ["1 or 2 drinks", "3 or more"], [3, 3]),
            ([2, 9, 2], [], []), ([12, 1, 1], [], []), ([0, 0, 12], [], []), ([], [], []),
        ] as [([Int], [String], [Int])] {
            let s = sorted(amounts)
            XCTAssertEqual(s.steps.map(\.name.row), rows, "\(amounts)")
            XCTAssertEqual(s.steps.map(\.nights.count), counts, "\(amounts)")
            XCTAssertEqual(s.all.nights.count, amounts.reduce(0, +), "\(amounts)")
        }
    }

    func testStepsNeedAnAmountOnMostNights() {
        XCTAssertEqual(sorted([4, 4, 0], plain: 7).steps.count, 2)
        XCTAssertEqual(sorted([4, 4, 0], plain: 7).unsorted, 7)
        XCTAssertEqual(sorted([4, 4, 0], plain: 7).all.nights.count, 15)
        XCTAssertEqual(sorted([4, 4, 0], plain: 8).steps.count, 0)
        XCTAssertEqual(sorted([4, 4, 0], plain: 8).all.nights.count, 16)
    }

    func testTheAnswerNamesTheAmountWhereTheChangeBegins() throws {
        let first = try XCTUnwrap(IsoDay.days("2026-11-02"))
        func iso(_ d: Int) -> String { IsoDay.iso(first + d)! }
        var log = DayTagLog(), days: [ExperimentDay] = []
        // Over 27 days, nine by nine: none on 0, 3, 4 and 7; one drink on 1 and 5; two or three on 2 and 6; a plain yes on 8.
        let said: [TagAnswer] = [.no, .yes(0), .yes(1), .no, .no, .yes(0), .yes(2), .no, .yes(nil)]
        for d in 0..<27 {
            let answer = said[d % 9]
            if answer == .yes(nil) { log.toggle(.alcohol, on: iso(d)) } else { log.pick(answer, for: .alcohol, on: iso(d)) }
            let more = answer == .yes(1) || answer == .yes(2)
            days.append(ExperimentDay(day: iso(d + 1), inBedMinutes: 450, restingHR: (more ? 61 : 56) + (d % 2 == 0 ? 0.4 : -0.4)))
        }
        let e = PersonalExperiment(habit: .tag(.alcohol), startDay: iso(0), targetDays: 27)
        let o = ExperimentEvaluator.evaluate(e, log: log, days: days, today: iso(27), lastNightIn: true, locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(o.summaryLine.replacingOccurrences(of: "\u{a0}", with: " "),
                       "After one drink, your resting heart rate is about the same as with none. After two or more, it runs 5 bpm higher.")
        XCTAssertEqual(o.headline?.steps.map(\.name), ["Without", "1 drink", "2 or more"])
        XCTAssertEqual(o.headline?.steps.map(\.nights), [12, 6, 6])
        XCTAssertEqual(o.headline?.steps.map(\.begins), [false, false, true])
        XCTAssertEqual(o.progressLine, "Finished 28 Nov · 27 days · 15 nights with, 12 without")
        XCTAssertEqual(o.detailNote, "After two or more, it also holds between like days: 5 weekday nights after and 8 others. "
                       + "3 nights without an amount are left out. " + ExperimentEvaluator.caveat)
        XCTAssertEqual(o.confidence, .moderate)

        // The same taps without amounts: with and without, as before.
        var plain = DayTagLog()
        for d in 0..<27 { if case .yes = said[d % 9] { plain.toggle(.alcohol, on: iso(d)) } else { plain.toggleNothing(on: iso(d)) } }
        let two = ExperimentEvaluator.evaluate(e, log: plain, days: days, today: iso(27), lastNightIn: true)
        XCTAssertEqual(two.headline?.steps.map(\.name), ["Without", "Alcohol"])
        XCTAssertEqual(two.headline?.steps.map(\.nights), [12, 15])
        XCTAssertFalse(two.detailNote.contains("amount"))
    }

    /// The words of each tag's steps, in the two sentences they are used in.
    func testEveryDialReadsAsASentence() throws {
        func bpm(_ n: Int, _ mean: Double) -> [(amount: Int?, night: ExperimentEvaluator.Night)] { nights(n, mean).map { (nil, $0) } }
        func sentence(_ tag: TagKind, low: Bool) throws -> String {
            let counts = low ? [6, 3, 3] : [3, 3, 6]
            let with = counts.enumerated().flatMap { step, n in bpm(n, step >= (low ? 1 : 2) ? 61 : 56).map { (amount: Optional(step), night: $0.night) } }
            let s = ExperimentEvaluator.sort(tag, with: with, without: nights(8, 56))
            return try XCTUnwrap(ExperimentEvaluator.answer(.restingHR, s, center: 0)).sentence.replacingOccurrences(of: "\u{a0}", with: " ")
        }
        let same = ", your resting heart rate is about the same as ", up = ", it runs 5 bpm higher."
        for (tag, a, without, b, c, d) in [
            (.alcohol, "After one drink", "with none", "After two or more", "After one or two drinks", "After three or more"),
            (.lateCaffeine, "After a last cup in the afternoon", "without late caffeine", "After one in the evening or at night",
             "After a last cup in the afternoon or evening", "After one at night"),
            (.lateMeal, "After a late meal before 8", "without one", "After one at 8 or later", "After a late meal up to 10", "After one past 10"),
            (.lateScreen, "After a little late screen time", "with none", "After about an hour or more",
             "After up to about an hour of late screen time", "After more than about an hour"),
            (.workout, "After an easy workout", "without one", "After a medium or hard one", "After an easy or medium workout", "After a hard one"),
            (.magnesium, "After a little", "without it", "After some or a lot", "After a little or some", "After a lot"),
        ] as [(TagKind, String, String, String, String, String)] {
            XCTAssertEqual(try sentence(tag, low: true), "\(a)\(same)\(without). \(b)\(up)")
            XCTAssertEqual(try sentence(tag, low: false), "\(c)\(same)\(without). \(d)\(up)")
        }
        // The rows' own names, where a cut runs through an answer that is itself a guess.
        let screen = TagKind.lateScreen.dial
        XCTAssertEqual([screen.afterFirst.0, screen.afterFirst.1, screen.afterSecond.0, screen.afterSecond.1].map(\.row),
                       ["A little", "About an hour or more", "Up to about an hour", "Longer"])
    }

    // MARK: undo, and days from a backup

    func testUndoPutsBackOneDayAlone() {
        var log = DayTagLog(days: [day: ["alcohol"], "2026-12-02": ["travel"]])
        func tap(_ date: String, _ edit: (inout DayTagLog) -> Void) -> DayTagUndo {
            let before = log
            edit(&log)
            return DayTagUndo(day: date, before: before, after: log)
        }
        let amount = tap(day) { $0.pick(.yes(2), for: .alcohol, on: day) }
        log.toggle(.workout, on: "2026-12-02")
        XCTAssertTrue(amount.holds(in: log))
        amount.apply(to: &log)
        XCTAssertEqual(log.taps, [day: ["alcohol"], "2026-12-02": ["travel", "workout"]])
        XCTAssertEqual(log.days[day], ["alcohol"], "exactly as it was")
        tap("2026-12-03") { $0.toggle(.travel, on: "2026-12-03") }.apply(to: &log)
        XCTAssertNil(log.days["2026-12-03"])
    }

    /// "No" was cleared, and then a backup brought the day back with two drinks: Undo leaves these.
    func testUndoNeverChangesADayThatABackupBroughtBack() {
        var log = DayTagLog(days: [day: ["alcohol:no"]])
        let before = log
        log.pick(.no, for: .alcohol, on: day)
        let undo = DayTagUndo(day: day, before: before, after: log)
        XCTAssertEqual(log.days, [:])
        XCTAssertEqual(log.add(DayTagLog(days: [day: ["alcohol", "alcohol:2"]])).new, 1)
        XCTAssertFalse(undo.holds(in: log))
        undo.apply(to: &log)
        XCTAssertEqual(log.answer(for: .alcohol, on: day), .yes(1))
    }

    func testAddingDaysChangesNoneThatIsThere() {
        var log = DayTagLog(days: ["2026-12-01": ["alcohol"], "2026-12-02": ["travel"]])
        let backup = DayTagLog(days: ["2026-12-01": ["alcohol", "alcohol:2"], "2026-12-02": ["travel"], "2026-12-03": ["nothing"], "2026-12-04": ["gym"]])
        XCTAssertEqual(log.add(backup), AddedEntries(new: 2, same: 1, kept: 1))
        XCTAssertEqual(log.days, ["2026-12-01": ["alcohol"], "2026-12-02": ["travel"], "2026-12-03": ["nothing"], "2026-12-04": ["gym"]])
        XCTAssertEqual(log.add(backup), AddedEntries(new: 0, same: 3, kept: 1))
        XCTAssertEqual(log.days.count, 4)
    }
}
