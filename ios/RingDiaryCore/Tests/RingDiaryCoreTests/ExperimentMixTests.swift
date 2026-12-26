import Foundation
import XCTest
@testable import RingDiaryCore

/// What the card says about days that were different in more than the habit. All nights are made up.
final class ExperimentMixTests: XCTestCase {
    private let first = IsoDay.days("2026-11-02")!
    private func day(_ offset: Int) -> String { IsoDay.iso(first + offset)! }

    /// 28 days: alcohol on every third one (10 nights with it, 18 without), and `other` tags on the days it says.
    private func run(_ habit: ExperimentHabit = .tag(.alcohol), other: [TagKind: (Int) -> Bool] = [:],
                     entry: (Int) -> Bool = { _ in true }, bed: (Int) -> Int = { _ in 23 * 60 },
                     warning: (Int) -> Int = { _ in 0 }, steps: (Int) -> Int = { _ in 6_000 },
                     bpm: (Int) -> Double = { 57 + Double($0 % 2) }) -> ExperimentOutcome {
        var log = DayTagLog(), nights: [ExperimentDay] = []
        for d in 0...28 {
            nights.append(ExperimentDay(day: day(d), inBedMinutes: 450 + d % 3, bedtimeMinute: bed(d), restingHR: bpm(d),
                                        steps: steps(d), warningNights: warning(d)))
            guard d < 28 else { break }
            if habit != .tag(.alcohol) || d % 3 != 0 { if entry(d) { log.toggleNothing(on: day(d)) } } else { log.toggle(.alcohol, on: day(d)) }
            for tag in TagKind.allCases where other[tag]?(d) == true { log.toggle(tag, on: day(d)) }
        }
        return ExperimentEvaluator.evaluate(PersonalExperiment(habit: habit, startDay: day(0)), log: log, days: nights,
                                            today: day(28), lastNightIn: true)
    }

    func testATagThatGoesAlongIsNamedWithItsCounts() {
        XCTAssertEqual(run().detailNote, ExperimentEvaluator.caveat, "nothing stands out")
        // Late meal on 7 of the 10 alcohol days, and on 3 of the 18 others.
        let along = run(other: [.lateMeal: { $0 % 3 == 0 ? $0 < 21 : $0 < 5 }])
        XCTAssertEqual(along.habitNights, 10)
        XCTAssertEqual(along.detailNote, "Late meal was also tagged on 7 of the 10 nights after alcohol, so the two can't be told apart.")
        // As common on the other days: it is no reason for a difference.
        XCTAssertEqual(run(other: [.lateMeal: { $0 % 4 != 0 }]).detailNote, ExperimentEvaluator.caveat)
        // On half of the nights: not most of them.
        XCTAssertEqual(run(other: [.lateMeal: { $0 % 6 == 0 }]).detailNote, ExperimentEvaluator.caveat)
        // Of two, the one on more nights; of two as often, the first in the card's order.
        let two = run(other: [.lateMeal: { $0 % 3 == 0 && $0 < 18 }, .highStress: { $0 % 3 == 0 && $0 < 24 }])
        XCTAssertTrue(two.detailNote.hasPrefix("High stress was also tagged on 8 of the 10 nights"), two.detailNote)
        XCTAssertTrue(run(other: [.lateMeal: { $0 % 3 == 0 }, .highStress: { $0 % 3 == 0 }]).detailNote.hasPrefix("Late meal"))
    }

    func testDaysWithNothingTappedSayNothingAboutATag() {
        // Only "No" to the question about alcohol on the other days: whether they had a late meal isn't known.
        var log = DayTagLog(), nights: [ExperimentDay] = []
        for d in 0...28 {
            nights.append(ExperimentDay(day: day(d), inBedMinutes: 450 + d % 3, restingHR: 57 + Double(d % 2)))
            guard d < 28 else { break }
            log.pick(d % 3 == 0 ? .yes(nil) : .no, for: .alcohol, on: day(d))
            if d % 3 == 0 { log.toggle(.lateMeal, on: day(d)) }
        }
        let out = ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.alcohol), startDay: day(0)), log: log, days: nights,
                                               today: day(28), lastNightIn: true)
        XCTAssertEqual(out.otherNights, 18)
        XCTAssertEqual(out.detailNote, ExperimentEvaluator.caveat)
    }

    func testALateBedtimeIsNamed() {
        // The night after an alcohol day ends the day after it. Bedtimes on both sides of midnight.
        let late: (Int) -> Int = { ($0 - 1) % 3 == 0 && $0 < 25 ? 30 : 23 * 60 }
        XCTAssertEqual(run(bed: late).detailNote,
                       "On 8 of the 10 nights after alcohol you also went to bed an hour or more later than usual, so the two can't be told apart.")
        XCTAssertEqual(run(bed: { ($0 - 1) % 3 == 0 ? 23 * 60 + 45 : 23 * 60 }).detailNote, ExperimentEvaluator.caveat, "under an hour")
        // Another tag goes first, and there is only one line.
        let both = run(other: [.lateMeal: { $0 % 3 == 0 }], bed: late).detailNote
        XCTAssertTrue(both.hasPrefix("Late meal") && !both.contains("went to bed"), both)
    }

    func testTravelAndAnEarlyWarningAreCounted() {
        XCTAssertEqual(run(other: [.travel: { 4...6 ~= $0 }]).detailNote, "3 of these nights were tagged Travel, which can change them too.")
        XCTAssertEqual(run(other: [.travel: { 4...5 ~= $0 }]).detailNote, ExperimentEvaluator.caveat)
        // An early warning on the mornings of day 9 (3 nights in a row) and 10 (4): nights 7 to 10.
        XCTAssertEqual(run(warning: { $0 == 9 ? 3 : $0 == 10 ? 4 : 0 }).detailNote,
                       "On 4 of these nights your body seemed to be working harder than usual, which can change them too.")
        XCTAssertEqual(run(other: [.travel: { 14...17 ~= $0 }], warning: { $0 == 9 ? 3 : 0 }).detailNote,
                       "4 of these nights were tagged Travel, and on 3 your body seemed to be working harder than usual. Both can change them too.")
    }

    /// The change begins at the second step, so the line is about its nights.
    func testItLooksAtTheStepWhereTheChangeBegins() throws {
        var log = DayTagLog(), nights: [ExperimentDay] = []
        let amount: (Int) -> Int = { $0 / 3 % 2 }   // 1 drink on days 0, 6, 12, 18, 24 and 2 on days 3, 9, 15, 21, 27
        for d in 0...28 {
            let two = d > 0 && (d - 1) % 3 == 0 && amount(d - 1) == 1
            nights.append(ExperimentDay(day: day(d), inBedMinutes: 450, restingHR: (two ? 63 : 57) + Double(d % 2)))
            guard d < 28 else { break }
            if d % 3 == 0 { log.pick(.yes(amount(d)), for: .alcohol, on: day(d)) } else { log.toggleNothing(on: day(d)) }
            if d % 3 == 0, amount(d) == 1, d < 27 { log.toggle(.lateMeal, on: day(d)) }
        }
        let out = ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.alcohol), startDay: day(0)), log: log, days: nights,
                                               today: day(28), lastNightIn: true)
        XCTAssertEqual(try XCTUnwrap(out.headline).steps.map(\.begins), [false, false, true])
        XCTAssertTrue(out.detailNote.hasSuffix(" Late meal was also tagged on 4 of the 5 nights after two or more, so the two can't be told apart."), out.detailNote)
    }

    func testTheRingsOwnExperimentsLookAtTheirTags() {
        let steps: (Int) -> Int = { [4_000, 7_000, 12_000][$0 % 3] + $0 * 10 }
        let bigger = run(.steps, other: [.highStress: { $0 % 3 == 2 }, .workout: { $0 % 3 == 2 }], steps: steps)
        XCTAssertTrue(bigger.detailNote.hasSuffix("High stress was also tagged on 9 of the 9 nights after your bigger days, so the two can't be told apart."),
                      bigger.detailNote + bigger.summaryLine)
        // A workout makes a bigger day: it is the same thing, not another one.
        XCTAssertTrue(run(.steps, other: [.workout: { $0 % 3 == 2 }], steps: steps).detailNote.hasSuffix(ExperimentEvaluator.caveat))
        // Nothing was tagged at all.
        XCTAssertTrue(run(.steps, entry: { _ in false }, steps: steps).detailNote.hasSuffix(ExperimentEvaluator.caveat))
    }
}
