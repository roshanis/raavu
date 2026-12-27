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
                     bpm: (Int) -> Double = { 57 + Double($0 % 2) }, by070: Int = 0) -> ExperimentOutcome {
        var log = DayTagLog(), nights: [ExperimentDay] = []
        for d in 0...28 {
            nights.append(ExperimentDay(day: day(d), inBedMinutes: 450 + d % 3, bedtimeMinute: bed(d), restingHR: bpm(d),
                                        steps: steps(d), warningNights: warning(d)))
            guard d < 28 else { break }
            if habit != .tag(.alcohol) || d % 3 != 0 { if entry(d) { log.toggleNothing(on: day(d)) } } else { log.toggle(.alcohol, on: day(d)) }
            for tag in TagKind.allCases where other[tag]?(d) == true { log.toggle(tag, on: day(d)) }
        }
        return ExperimentEvaluator.evaluate(PersonalExperiment(habit: habit, startDay: day(0)), log: log.savedBy070(before: day(by070)), days: nights,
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
        // On 6 of the 10, it goes along when it is on at most a third of the 18 others.
        for (others, named) in [(6, false), (5, true)] {
            let some = Set((0..<28).filter { $0 % 3 != 0 }.prefix(others))
            XCTAssertEqual(run(other: [.lateMeal: { $0 % 3 == 0 ? $0 < 18 : some.contains($0) }]).detailNote.contains("Late meal"), named, "\(others)")
        }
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

    /// Evening walk came with 0.7.1. Late meals on every other day, then the same with 14 days from before the update.
    func testATagFromBeforeItWasOfferedIsNotCounted() {
        func note(walks: (Int) -> Bool, since: Int, late: (Int) -> Bool = { $0 >= 14 && $0 % 2 == 0 }) -> String {
            var log = DayTagLog(), nights: [ExperimentDay] = []
            for d in 0...28 {
                nights.append(ExperimentDay(day: day(d), inBedMinutes: late(d - 1) ? 480 : 420, restingHR: nil))
                guard d < 28 else { break }
                if late(d) { log.toggle(.lateMeal, on: day(d)) }
                if walks(d) { log.toggle(.eveningWalk, on: day(d)) }
                if !log.hasEntry(day(d)) { log.toggleNothing(on: day(d)) }
            }
            return ExperimentStart(.lateMeal, log: log.savedBy070(before: day(since)), checkIns: MorningCheckInLog(), days: nights, today: day(28), lastNightIn: true).firstLookNote ?? "no answer"
        }
        let other = ExperimentEvaluator.caveat + " An experiment tests it on new days."
        let walked = "Evening walk was also tagged on 7 of the 7 nights after a late meal, so the two can't be told apart. An experiment tests it on new days."
        XCTAssertEqual(note(walks: { $0 >= 14 }, since: 14), other, "on all 7 and on all 7 others since the update")
        XCTAssertEqual(note(walks: { $0 >= 14 }, since: 0), walked, "on all 7 and on 7 of 21")
        XCTAssertEqual(note(walks: { $0 >= 14 && $0 % 2 == 0 || [15, 17].contains($0) }, since: 14), walked, "on 2 of the 7 others")
        // Most of all nights with the habit, not only of those since the update.
        XCTAssertEqual(note(walks: { $0 >= 14 && $0 % 2 == 0 }, since: 14, late: { $0 % 2 == 0 }), other, "on 7 of 14")
    }

    /// Days with nothing tapped since the update can't be made up for by taps from before it.
    func testTapsFromBeforeTheUpdateDontMakeATagKnown() {
        // Magnesium and an evening walk every day from day 14 on. Of the 14 days before, 7 are from 0.7.0.
        func habit(_ tapped: Int) -> String {
            var log = DayTagLog(), nights: [ExperimentDay] = []
            for d in 0...21 {
                nights.append(ExperimentDay(day: day(d), inBedMinutes: d > 14 ? 480 : 420, restingHR: nil))
                if d < 7 + tapped { log.toggleNothing(on: day(d)) }
                if d >= 14, d < 21 { for tag in [TagKind.magnesium, .eveningWalk] { log.toggle(tag, on: day(d)) } }
            }
            return ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.magnesium), startDay: day(14), targetDays: 14, mode: .habit),
                                                log: log.savedBy070(before: day(7)), days: nights, today: day(21), lastNightIn: true).detailNote
        }
        XCTAssertFalse(habit(1).contains("Evening walk"), habit(1))
        XCTAssertTrue(habit(4).contains("Evening walk was also tagged on 7 of the 7 nights"), habit(4))
        // Reading on each of the bigger days, and on each night after a late bedtime.
        let steps: (Int) -> Int = { [4_000, 7_000, 12_000][$0 % 3] + $0 * 10 }, bed: (Int) -> Int = { [23, 21, 22][$0 % 3] * 60 + $0 % 4 }
        for kind in [ExperimentHabit.steps, .bedtime] {
            func named(_ entry: @escaping (Int) -> Bool, by070: Int) -> Bool {
                run(kind, other: [.readingBeforeBed: { $0 % 3 == 2 }], entry: entry, bed: kind == .bedtime ? bed : { _ in 23 * 60 },
                    steps: steps, by070: by070).detailNote.contains("Reading before bed was also tagged on")
            }
            XCTAssertTrue(named({ _ in true }, by070: 0), "\(kind)")
            XCTAssertFalse(named({ $0 < 18 }, by070: 18), "\(kind): nothing tapped since")
        }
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

    /// Not said where it is what the card is about: the headline of late screens is the bedtime, and a trip is a trip.
    func testWhatTheCardIsAboutIsNoOtherReason() {
        func about(_ tag: TagKind) -> ExperimentOutcome {
            var log = DayTagLog(), nights: [ExperimentDay] = []
            for d in 0...28 {
                nights.append(ExperimentDay(day: day(d), inBedMinutes: 450 + d % 3, bedtimeMinute: d > 0 && (d - 1) % 3 == 0 ? 60 : 23 * 60,
                                            restingHR: 57 + Double(d % 2)))
                if d < 28 { if d % 3 == 0 { log.toggle(tag, on: day(d)) } else { log.toggleNothing(on: day(d)) } }
            }
            return ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(tag), startDay: day(0)), log: log, days: nights,
                                                today: day(28), lastNightIn: true)
        }
        XCTAssertEqual(about(.lateScreen).headline?.measure, .bedtime)
        XCTAssertEqual(about(.lateScreen).detailNote, ExperimentEvaluator.caveat)
        XCTAssertTrue(about(.travel).detailNote.hasPrefix("On 10 of the 10 nights after travel you also went to bed"), about(.travel).detailNote)
        XCTAssertFalse(about(.travel).detailNote.contains("tagged Travel"))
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

    /// Nights that the card leaves out of its answer are in none of its counts: here 7 with a plain yes, all on trips.
    func testOnlyTheNightsBehindTheAnswerAreCounted() throws {
        var log = DayTagLog(), nights: [ExperimentDay] = []
        for d in 0...23 {
            // 8 days without, 4 with one drink, 4 with two and 7 with a plain yes.
            let bpm: Double = 1...8 ~= d ? 55 : 60
            nights.append(ExperimentDay(day: day(d), inBedMinutes: 450, restingHR: bpm + Double(d % 2)))
            switch d {
            case 0..<8: log.toggleNothing(on: day(d))
            case 8..<16: log.pick(.yes(d % 2), for: .alcohol, on: day(d))
            case 16..<23:
                log.toggle(.alcohol, on: day(d))
                log.toggle(.travel, on: day(d))
            default: break
            }
        }
        for d in 8..<12 { log.toggle(.travel, on: day(d)) }
        let out = ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.alcohol), startDay: day(0)), log: log, days: nights,
                                               today: day(23), lastNightIn: true)
        XCTAssertEqual(try XCTUnwrap(out.headline).steps.map(\.nights), [8, 4, 4])
        XCTAssertTrue(out.detailNote.hasSuffix(" 7 nights without an amount are left out. 4 of these nights were tagged Travel, which can change them too."),
                      out.detailNote)
    }

    /// Late meals only on nights whose heart rate the ring missed say nothing about the heart rate.
    func testANightWithoutTheReadingIsNotCounted() {
        let out = run(other: [.lateMeal: { $0 % 3 == 0 && $0 < 18 }], bpm: { ($0 - 1) % 3 == 0 && $0 < 19 ? 0 : 57 + Double($0 % 2) })
        XCTAssertEqual(out.headline?.steps.map(\.nights), [18, 4])
        XCTAssertEqual(out.detailNote, ExperimentEvaluator.caveat)
    }

    /// Today's early warning waits for last night, as its night does.
    func testAWarningOfANightThatIsNotInIsNotCounted() {
        var log = DayTagLog(), nights: [ExperimentDay] = []
        for d in 0...16 {
            nights.append(ExperimentDay(day: day(d), inBedMinutes: 450, restingHR: 57 + Double(d % 2), warningNights: d == 16 ? 4 : 0))
            if d < 16 { if d % 2 == 0 { log.toggle(.alcohol, on: day(d)) } else { log.toggleNothing(on: day(d)) } }
        }
        func note(_ lastNightIn: Bool) -> String {
            ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.alcohol), startDay: day(0)), log: log, days: nights,
                                         today: day(16), lastNightIn: lastNightIn).detailNote
        }
        XCTAssertEqual(note(true), "On 4 of these nights your body seemed to be working harder than usual, which can change them too.")
        XCTAssertEqual(note(false), ExperimentEvaluator.caveat)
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
