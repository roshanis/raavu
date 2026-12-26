import Foundation
import XCTest
@testable import RingDiaryCore

/// What an experiment answers. All nights are made up.
final class ExperimentResultsTests: XCTestCase {
    private typealias Night = ExperimentEvaluator.Night
    private typealias Group = ExperimentEvaluator.Group
    /// 28 days from a Monday, so the nights end on 20 weekdays and 8 weekend days.
    private let first = IsoDay.days("2026-11-02")!

    private func day(_ offset: Int) -> String { IsoDay.iso(first + offset)! }
    private func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{a0}", with: " ") }

    /// An experiment over 28 days on `tag`, tapped on the days `with` says, each night as `night` says.
    private func run(_ habit: ExperimentHabit, days: Int = 28, checkIns: MorningCheckInLog = MorningCheckInLog(),
                     with: (Int) -> Bool = { $0 % 2 == 0 }, today: Int? = nil, lastNightIn: Bool = true,
                     night: (Int) -> ExperimentDay) -> ExperimentOutcome {
        var log = DayTagLog(), read: [ExperimentDay] = []
        for d in 0...days { read.append(night(d)) }
        if let tag = habit.tag {
            for d in 0..<days { if with(d) { log.toggle(tag, on: day(d)) } else { log.toggleNothing(on: day(d)) } }
        }
        return ExperimentEvaluator.evaluate(PersonalExperiment(habit: habit, startDay: day(0), targetDays: days), log: log,
                                            checkIns: checkIns, days: read, today: day(today ?? days),
                                            lastNightIn: lastNightIn, locale: Locale(identifier: "en_GB"))
    }

    /// The night that ended on day `d`.
    private func night(_ d: Int, _ minutes: Int = 450, asleep: Int? = nil, bed: Int? = 23 * 60, bpm: Double? = 57,
                       hrv: Double? = 45, steps: Int? = nil) -> ExperimentDay {
        ExperimentDay(day: day(d), inBedMinutes: minutes, asleepMinutes: asleep, bedtimeMinute: bed, restingHR: bpm, hrv: hrv, steps: steps)
    }

    /// Nights with one reading each, a mix of weekdays and weekends.
    private func nights(_ values: [Double], _ measure: ExperimentMeasure = .restingHR, weekend: ((Int) -> Bool)? = nil) -> [Night] {
        values.enumerated().map { Night(weekend: weekend?($0.offset) ?? false, values: [measure: $0.element]) }
    }

    /// None, 1 drink, 2 or more.
    private func drinks(_ none: [Night], _ one: [Night], _ two: [Night], more: String = "The more, the bigger the change.") -> ExperimentEvaluator.Sorted {
        .init(base: Group(name: .init(row: "None", phrase: "after no drinks"), nights: none),
              all: Group(name: .init(row: "Any", phrase: "after a drink or more"), nights: one + two),
              steps: [Group(name: .init(row: "1", phrase: "after 1 drink"), nights: one),
                      Group(name: .init(row: "2 or more", phrase: "after 2 or more"), nights: two)], more: more)
    }

    private func answer(_ none: [Double], _ one: [Double], _ two: [Double], _ measure: ExperimentMeasure = .restingHR) throws -> ExperimentAnswer {
        try XCTUnwrap(ExperimentEvaluator.answer(measure, drinks(nights(none, measure), nights(one, measure), nights(two, measure)), center: 0))
    }

    private func around(_ mean: Double, _ n: Int, by jitter: Double = 0.5) -> [Double] {
        (0..<n).map { mean + (n % 2 == 1 && $0 == n - 1 ? 0 : $0 % 2 == 0 ? jitter : -jitter) }
    }

    // MARK: the ladder

    func testItSaysWhereTheChangeBegins() throws {
        let a = try answer(around(56, 8), around(56, 6), around(61, 6))
        XCTAssertEqual(plain(a.sentence), "After 1 drink, your resting heart rate is about the same as after no drinks. After 2 or more, it runs 5 bpm higher.")
        XCTAssertEqual(a.steps.map(\.name), ["None", "1", "2 or more"])
        XCTAssertEqual(a.steps.map { plain($0.value) }, ["56 bpm", "56 bpm", "61 bpm"])
        XCTAssertEqual(a.steps.map { plain($0.note) }, ["", "about the same", "5 bpm higher"])
        XCTAssertEqual(a.steps.map(\.begins), [false, false, true])
        XCTAssertEqual(a.steps.map(\.nights), [8, 6, 6])
        XCTAssertEqual(a.steps.map(\.dots.count), [8, 6, 6])
        XCTAssertTrue(a.steps.flatMap(\.dots).allSatisfy { (0...1).contains($0) })
    }

    func testMoreDoesMoreOnlyWhenTheStepsLineUp() throws {
        for (one, two, sentence, begins) in [
            (59.0, 62.0, "After 1 drink, your resting heart rate runs 3 bpm higher than after no drinks, and after 2 or more 6 bpm higher. The more, the bigger the change.", 1),
            (61, 62, "After 1 drink, your resting heart rate runs 5 bpm higher than after no drinks. After 2 or more, the change is about as big.", 1),
            (56, 56, "After 1 drink and after 2 or more, your resting heart rate is about the same as after no drinks.", nil),
            (62, 59, "After 1 drink, your resting heart rate runs 6 bpm higher than after no drinks, but after 2 or more the difference is smaller. The steps don't line up, so this is no clear answer.", nil),
            (61, 56, "After 1 drink, your resting heart rate runs 5 bpm higher than after no drinks, but after 2 or more about the same. The steps don't line up, so this is no clear answer.", nil),
            (61, 51, "After 1 drink, your resting heart rate runs 5 bpm higher than after no drinks, but after 2 or more 5 bpm lower. The steps don't line up, so this is no clear answer.", nil),
        ] as [(Double, Double, String, Int?)] {
            let a = try answer(around(56, 8), around(one, 6), around(two, 6))
            XCTAssertEqual(plain(a.sentence), sentence)
            XCTAssertEqual(a.steps.firstIndex { $0.begins }, begins, sentence)
        }
    }

    /// The two later steps are compared with each other too: weekday nights, the only kind they share, go the other way.
    func testMoreIsNotSaidWhenTheLaterStepsDoNotShowIt() throws {
        func side(_ minutes: [Double], _ weekends: Int) -> [Night] {
            nights(minutes, .inBed, weekend: { $0 >= minutes.count - weekends })
        }
        let few = side([Double](repeating: 400, count: 9), 3), some = side([Double](repeating: 440, count: 8), 0)
        let many = side([400, 400, 400] + [Double](repeating: 520, count: 6), 6)
        let a = try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(few, some, many), center: 0))
        XCTAssertEqual(plain(a.sentence), "After 1 drink, your nights run 40 min longer than after no drinks, and after 2 or more 1 h 20 m longer.")
        XCTAssertEqual(a.basis, "After 1 drink, it also holds between like days: 8 weekday nights after and 6 others. "
                       + "Between the last two rows: among weekday nights alone, it looks different, so the day of the week may play a part.")
        XCTAssertEqual(a.steps.map(\.begins), [false, true, false])
        // 440.4 and 459.6 minutes show as 440 and 460, and are 19.2 apart.
        let near = try answer([400, 400, 400, 400, 400], [440, 440, 440, 441, 441], [460, 460, 460, 459, 459], .inBed)
        XCTAssertEqual(plain(near.sentence), "After 1 drink, your nights run 40 min longer than after no drinks. After 2 or more, the change is about as big.")
        let felt = try answer([Double](repeating: 0, count: 8), [100, 100, 100, 100, 100, 100, 0, 0, 0], [Double](repeating: 100, count: 9), .felt)
        XCTAssertEqual(felt.sentence, "After 1 drink and after 2 or more, you feel Good or Great more often than after no drinks.")
    }

    /// The border marks a change only where the step before it is different too.
    func testNoChangeBeginsWhereTheStepBeforeIsAboutTheSame() throws {
        // 58 and 58 bpm on the card, and 7 h 18 m and 7 h 22 m.
        let slope = try answer(around(56, 6), around(57.9, 6), around(58.1, 6))
        XCTAssertEqual(plain(slope.sentence), "After 1 drink, your resting heart rate is about the same as after no drinks. "
                       + "After 2 or more, it runs 2 bpm higher than after no drinks.")
        XCTAssertFalse(slope.steps.contains(where: \.begins))
        let night = try answer(around(420, 6), around(438, 6), around(442, 6), .inBed)
        XCTAssertEqual(plain(night.sentence), "After 1 drink, your nights are about as long as after no drinks. "
                       + "After 2 or more, they run 22 min longer than after no drinks.")
        XCTAssertFalse(night.steps.contains(where: \.begins))
        // On weekdays, the only mornings the last two steps share, the nights get shorter.
        func side(_ weekdays: Int, _ weekday: Double, _ weekends: Int = 0, _ weekend: Double = 0) -> [Night] {
            nights([Double](repeating: weekday, count: weekdays) + [Double](repeating: weekend, count: weekends), .inBed, weekend: { $0 >= weekdays })
        }
        let turned = try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(side(7, 400, 4, 400), side(10, 400), side(4, 380, 8, 500)), center: 0))
        XCTAssertEqual(plain(turned.sentence), "After 1 drink, your nights are about as long as after no drinks. "
                       + "After 2 or more, they run 1 h longer than after no drinks.")
        XCTAssertFalse(turned.steps.contains(where: \.begins))
        let note = "Between the last two rows: among weekday nights alone, it looks different, so the day of the week may play a part."
        XCTAssertEqual(turned.basis, note)
        // Also where the last step is about as the first one: the rows still show a rise that the weekdays don't.
        let back = try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(side(7, 470, 2, 470), side(10, 400), side(3, 380, 6, 500)), center: 0))
        XCTAssertEqual(back.steps.map { plain($0.value) }, ["7 h 50 m", "6 h 40 m", "7 h 40 m"])
        XCTAssertTrue(back.sentence.hasSuffix("but after 2 or more about the same. The steps don't line up, so this is no clear answer."))
        XCTAssertEqual(back.basis, note)
    }

    /// A last step that varies more, or misses the limit by a little, is only less sure: the steps do line up.
    func testStepsThatOnlyVaryMoreStillLineUp() throws {
        let first = "After 1 drink, your nights run 40 min longer than after no drinks, but after 2 or more "
        func said(_ two: [Double]) throws -> String { plain(try answer([400, 400, 400, 400], [440, 440, 440, 440], two, .inBed).sentence) }
        XCTAssertEqual(try said([400, 430, 450, 480]), first + "there is no clear change, so this is no clear answer.")
        XCTAssertEqual(try said([300, 400, 500, 600, 700]), first + "there is no clear change, so this is no clear answer.")
        XCTAssertEqual(try said([300, 400, 450, 530]), first + "there is no clear change. The steps don't line up, so this is no clear answer.")
        let near = try answer([400, 400, 400, 400], [421, 421, 421, 421], [419, 419, 419, 419], .inBed)
        XCTAssertTrue(near.sentence.hasSuffix("but after 2 or more about the same, so this is no clear answer."))
        let almost = try answer([400, 400, 400, 400], [420, 420, 420, 420], [401, 401, 401, 401], .inBed)
        XCTAssertTrue(almost.sentence.hasSuffix("but after 2 or more about the same, so this is no clear answer."))
    }

    /// Like days can turn round a step against the first one without turning the last two rows.
    func testEachStepKeepsItsOwnWeekdayNote() throws {
        func side(_ weekdays: [Double], _ weekend: Double? = nil) -> [Night] {
            nights(weekdays + [weekend].compactMap { $0 }, .inBed, weekend: { $0 >= weekdays.count })
        }
        func basis(_ one: [Night], _ two: [Night]) throws -> String? {
            try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(side([400, 400, 400, 400]), one, two), center: 0)).basis
        }
        let turned = "among weekday nights alone, it looks different, so the day of the week may play a part."
        XCTAssertEqual(try basis(side([380, 380, 380], 500), side([440, 440, 440, 440])), "After 1 drink: \(turned)")
        XCTAssertEqual(try basis(side([350, 350, 350, 350]), side([380, 380, 380], 500)), "After 2 or more: \(turned)")
    }

    /// Every way the three comparisons can come out: each step against the first, and the last one against the middle one.
    func testEveryCombinationOfTheStepsSaysWhatItsRowsShow() {
        typealias Named = (name: ExperimentStepName, change: ExperimentChange)
        let turned = DayTypeCheck(verdict: .reversed, weekdays: .init(tagged: 5, other: 5), weekends: .init(tagged: 0, other: 0))
        /// `clear`: the nights vary little enough. `turns`: like days say the opposite.
        func change(_ gap: Int, clear: Bool, turns: Bool = false) -> ExperimentChange {
            ExperimentChange(difference: gap, limit: 20, direction: turns ? .notClear : abs(gap) < 20 ? .aboutTheSame : !clear ? .notClear
                                 : gap > 0 ? .higher : .lower, dayType: turns ? turned : nil)
        }
        let gaps = [-60, -30, -10, 0, 10, 30, 60], base = ExperimentStepName(row: "None", phrase: "after no drinks"), flags = [true, false]
        var seen = 0
        for one in gaps { for two in gaps { for (a, b, c) in flags.flatMap({ x in flags.flatMap { y in flags.map { (x, y, $0) } } }) {
            for (topTurns, riseTurns) in [(false, false), (false, true), (true, true)] where !riseTurns || one != two {
                let (first, last, rise) = (change(one, clear: a), change(two, clear: b, turns: topTurns), change(two - one, clear: c, turns: riseTurns))
                let steps: [Named] = [(.init(row: "1", phrase: "after 1 drink"), first), (.init(row: "2 or more", phrase: "after 2 or more"), last)]
                let (text, begins) = ExperimentWording.story(.inBed, base: base, steps: steps, rise: rise, values: ["", "", ""], more: "More.")
                let together = last.named && last.direction == first.direction, goesBack = rise.named && rise.direction != first.direction
                let case_ = "\(first.direction) \(last.direction) \(rise.direction) \(one) \(two): \(text)"
                XCTAssertEqual(begins, first.named ? (together && !goesBack ? 0 : nil) : last.named && rise.direction == last.direction ? 1 : nil, case_)
                XCTAssertEqual(text.hasSuffix("More."), first.named && together && rise.direction == first.direction, case_)
                XCTAssertEqual(text.contains("no clear answer"), first.named && begins == nil, case_)
                // The rows don't line up when the last one is back by at least the smallest difference there is.
                XCTAssertEqual(text.contains("don't line up"), first.named && begins == nil && (two - one) * one.signum() <= -20, case_)
                let basis = ExperimentWording.basis(steps, begins: begins, rise: rise) ?? ""
                XCTAssertEqual(basis.contains("Between the last two rows"), riseTurns && !topTurns, case_)
                XCTAssertEqual(basis.contains("After 2 or more: "), topTurns, case_)
                seen += 1
            }
        } } }
        XCTAssertEqual(seen, 7 * 7 * 8 + 7 * 6 * 8 * 2)
    }

    /// One step without a change and one that isn't clear are not the same thing.
    func testTwoStepsWithoutAChangeEachHaveTheirWords() throws {
        let a = try answer(around(56, 8), around(56, 6), [50, 68, 52, 66])
        XCTAssertEqual(plain(a.sentence), "After 1 drink, your resting heart rate is about the same as after no drinks. "
                       + "After 2 or more, there is no clear change in your resting heart rate against nights after no drinks.")
        XCTAssertEqual(a.steps.map { plain($0.note) }, ["", "about the same", "no clear change"])
    }

    /// "The more, the bigger the change" rests on the last two steps, which share 5 pairs of like nights here.
    func testEnoughNightsCountsTheLastTwoStepsToo() throws {
        func side(_ minutes: Double, _ weekdays: Int, _ weekends: Int) -> [Night] {
            nights([Double](repeating: minutes, count: weekdays + weekends), .inBed, weekend: { $0 >= weekdays })
        }
        func sure(_ last: (Int, Int)) throws -> ExperimentConfidence {
            let a = try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(side(400, 7, 2), side(430, 5, 5), side(460, last.0, last.1)), center: 0))
            XCTAssertTrue(a.sentence.hasSuffix("The more, the bigger the change."))
            return ExperimentEvaluator.confidence(a)
        }
        XCTAssertEqual(try sure((8, 1)), .moderate)
        XCTAssertEqual(try sure((7, 2)), .clear)
    }

    /// Longer nights that are all weekend nights, against a base with two of them: without one of the two only weekday nights
    /// are left to compare, and those are the same.
    func testADifferenceThatOneNightDecidesIsNotNamed() throws {
        func side(_ weekdays: Int, _ weekends: Int, _ weekend: Double) -> [Night] {
            nights([Double](repeating: 400, count: weekdays) + [Double](repeating: weekend, count: weekends), .inBed, weekend: { $0 >= weekdays })
        }
        func two(_ others: Int) throws -> ExperimentAnswer {
            let sorted = ExperimentEvaluator.Sorted(base: Group(name: .init(row: "Without", phrase: "without it"), nights: side(6, others, 400)),
                                                    all: Group(name: .init(row: "With", phrase: "after it"), nights: side(3, 5, 520)))
            return try XCTUnwrap(ExperimentEvaluator.answer(.inBed, sorted, center: 0))
        }
        let one = try two(2), more = try two(3)
        XCTAssertEqual(plain(one.sentence), "After it, your nights run 1 h 15 m longer than without it, but a single night decides that.")
        XCTAssertEqual(one.steps.last?.note, "no clear change")
        XCTAssertNil(one.basis)
        XCTAssertEqual(ExperimentEvaluator.confidence(one), .moderate)
        XCTAssertEqual(plain(more.sentence), "After it, your nights run 1 h 15 m longer than without it.")
        // Of three steps, the one it is about.
        let step = try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(side(6, 2, 400), side(6, 2, 400), side(3, 5, 520)), center: 0))
        XCTAssertEqual(step.basis, "After 2 or more, a single night decides the difference.")
        XCTAssertEqual(step.steps.map(\.begins), [false, false, false])
    }

    /// One night can take the only like days that show it: here the weekend's, and the two pairs of weekday nights that are
    /// left are the same. Also when it is neither the lowest nor the highest.
    func testOneNightAlsoDecidesWhenLikeDaysGoWithIt() {
        func readings(_ weekdays: [Double], _ weekends: [Double] = []) -> [DayTypeCheck.Reading] {
            weekdays.map { .init(value: $0, weekend: false) } + weekends.map { .init(value: $0, weekend: true) }
        }
        let meals = readings([400, 400], [520, 520, 520, 520, 520, 520])
        let two = ExperimentEvaluator.compare(.inBed, meals, with: readings([400, 400, 400, 400], [400, 400]))
        XCTAssertEqual([two.difference, two.likePairs], [90, 4])
        XCTAssertFalse(two.named)
        XCTAssertTrue(two.onOneNight)
        let three = ExperimentEvaluator.compare(.inBed, meals, with: readings([400, 400, 400, 400], [400, 400, 400]))
        XCTAssertEqual(three.direction, .higher)
        // Two weekday pairs that show it by themselves are enough.
        XCTAssertEqual(ExperimentEvaluator.compare(.inBed, readings([520, 520], [520, 520]), with: readings([400, 400, 400, 400], [400, 400])).direction, .higher)

        let middle = ExperimentEvaluator.compare(.inBed, readings([420, 450, 470, 470]), with: readings([380, 390, 400, 440]))
        XCTAssertEqual([middle.difference, middle.limit], [50, 38])
        XCTAssertTrue(middle.onOneNight, "without the 390 or the 400")
    }

    /// Of made-up nights, whatever is named is named with any one of them left out too.
    func testANamedDifferenceStandsWithoutAnyOneNight() {
        var rng = Rng(20_261_226), named = 0
        for _ in 0..<400 {
            func readings(_ n: Int, _ mean: Double) -> [DayTypeCheck.Reading] {
                (0..<n).map { _ in .init(value: mean + Double.random(in: -25...25, using: &rng), weekend: Int.random(in: 0..<4, using: &rng) == 0) }
            }
            let step = readings(Int.random(in: 3...16, using: &rng), 450), base = readings(Int.random(in: 4...16, using: &rng), 415)
            let all = ExperimentEvaluator.compare(.inBed, step, with: base)
            guard all.named else { continue }
            named += 1
            for i in 0..<step.count + base.count {
                var step = step, base = base
                if i < step.count { step.remove(at: i) } else { base.remove(at: i - step.count) }
                let left = ExperimentEvaluator.compareOnce(.inBed, step, with: base, side: "after", minPairs: 2).change
                XCTAssertEqual(left.direction, all.direction)
            }
        }
        XCTAssertGreaterThan(named, 100)
    }

    /// A step that the weekday check turns down says so under its own name.
    func testAStepSaysWhyItHasNoClearChange() throws {
        func side(_ weekdays: Int, _ weekends: Int, _ minutes: (weekday: Double, weekend: Double)) -> [Night] {
            nights([Double](repeating: minutes.weekday, count: weekdays) + [Double](repeating: minutes.weekend, count: weekends), .inBed,
                   weekend: { $0 >= weekdays })
        }
        let a = try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(side(8, 2, (420, 520)), side(6, 2, (420, 520)), side(3, 6, (420, 520))), center: 0))
        XCTAssertEqual(a.steps.map { plain($0.note) }, ["", "about the same", "no clear change"])
        XCTAssertEqual(a.basis, "After 2 or more: with weekdays compared to weekdays and weekends to weekends, no clear difference is left.")
        // Longer nights in all, and shorter ones on the weekdays that can be compared.
        let turned = try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(side(9, 0, (440, 0)), side(8, 2, (440, 560)), side(3, 6, (380, 560))), center: 0))
        XCTAssertEqual(turned.basis, "After 2 or more: among weekday nights alone, it looks different, so the day of the week may play a part.")
        XCTAssertEqual(turned.steps.map(\.begins), [false, false, false])
        // The steps don't line up, so nothing is said to hold.
        let zigzag = try XCTUnwrap(ExperimentEvaluator.answer(.inBed, drinks(side(9, 0, (420, 0)), side(5, 4, (460, 460)), side(6, 4, (420, 420))), center: 0))
        XCTAssertTrue(zigzag.sentence.hasSuffix("The steps don't line up, so this is no clear answer."))
        XCTAssertNil(zigzag.basis)
    }

    /// Nights that differ a lot say nothing about a step.
    func testAStepThatVariesTooMuchIsNoClearChange() throws {
        let a = try answer(around(56, 8), [50, 68, 52, 66], around(62, 6))
        XCTAssertEqual(plain(a.sentence), "After 1 drink, there is no clear change in your resting heart rate. After 2 or more, it runs 6 bpm higher than after no drinks.")
        XCTAssertEqual(a.steps[1].note, "no clear change")
        XCTAssertEqual(a.steps.map(\.begins), [false, false, false], "it can as well begin after the first drink")
        let none = try answer(around(56, 8), [50, 68, 52, 66], around(56, 6))
        XCTAssertEqual(none.sentence, "After 1 drink, there is no clear change in your resting heart rate against nights after no drinks. "
                       + "After 2 or more, your resting heart rate is about the same as after no drinks.")
    }

    func testEveryReadingHasItsOwnWords() throws {
        for (measure, none, one, two, sentence) in [
            (.inBed, 440, 441, 415, "After 1 drink, your nights are about as long as after no drinks. After 2 or more, they run 25 min shorter."),
            (.asleep, 400, 401, 335, "After 1 drink, you sleep about as long as after no drinks. After 2 or more, you sleep 1 h 05 m less."),
            (.bedtime, 0, 1, 35, "After 1 drink, you go to bed at about the same time as after no drinks. After 2 or more, you go to bed 35 min later."),
            (.hrv, 45, 45, 38, "After 1 drink, your HRV is about the same as after no drinks. After 2 or more, it runs 7 ms lower."),
        ] as [(ExperimentMeasure, Double, Double, Double, String)] {
            XCTAssertEqual(plain(try answer(around(none, 8), around(one, 6), around(two, 6), measure).sentence), sentence)
        }
        let good = [Double](repeating: 100, count: 8), poor = [Double](repeating: 0, count: 6), half: [Double] = [100, 0, 100, 0, 100, 0]
        let felt = try answer(good, Array(good.prefix(6)), poor, .felt)
        XCTAssertEqual(felt.sentence, "After 1 drink, you feel Good or Great about as often as after no drinks. After 2 or more, you feel Good or Great less often.")
        XCTAssertEqual(felt.steps.map(\.value), ["8 of 8", "6 of 6", "0 of 6"])
        XCTAssertEqual(felt.steps.map(\.dots.count), [0, 0, 0])
        XCTAssertEqual(try answer(good, half, poor, .felt).sentence, "After 1 drink, there is no clear change in how you feel in the morning. After 2 or more, you feel Good or Great less often than after no drinks.")
        XCTAssertEqual(try answer(good, [100, 0, 0, 0, 0, 0, 0, 0], poor + poor, .felt).steps[1].note, "less often")
    }

    // MARK: falling back to two sides

    /// An experiment on a tag new in 0.7.1 that began on the day of the update. What 0.7.0 saved that morning says nothing
    /// about the tag, so the day counts once it is answered.
    func testTheDayOfTheUpdateCountsOnceItIsAnswered() {
        for tag in ExperimentFile.newTags {
            for old in ["nothing", "workout"] {
                var log = DayTagLog(days: [day(0): [old]])
                for d in 1...7 { if d <= 4 { log.toggle(tag, on: day(d)) } else { log.toggleNothing(on: day(d)) } }
                func out() -> ExperimentOutcome {
                    ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(tag), startDay: day(0)), log: log,
                                                 days: (0...8).map { night($0, 2...5 ~= $0 ? 480 : 420) }, today: day(8), lastNightIn: true)
                }
                XCTAssertEqual([out().habitNights, out().otherNights], [4, 3])
                XCTAssertNil(out().headline)
                XCTAssertNil(log.answer(for: tag, on: day(0)))
                log.pick(.no, for: tag, on: day(0))
                XCTAssertEqual(DayTagFile.decode(DayTagFile.encode(log))?.answer(for: tag, on: day(0)), .no)
                XCTAssertEqual(log.days[day(0)], [old, tag.rawValue + ":no"], "the entry stays, and says nothing about the other three")
                XCTAssertEqual([out().habitNights, out().otherNights], [4, 4])
            }
        }
    }

    func testAThinStepIsPutWithItsNeighbour() throws {
        let a = try answer(around(56, 8), around(61, 2), around(61, 6))
        XCTAssertEqual(a.steps.map(\.name), ["None", "Any"])
        XCTAssertEqual(a.steps.map(\.nights), [8, 8])
        XCTAssertEqual(plain(a.sentence), "After a drink or more, your resting heart rate runs 5 bpm higher than after no drinks.")
        XCTAssertEqual(a.steps.map(\.begins), [false, true])
        XCTAssertEqual(try answer(around(56, 8), around(61, 3), around(61, 3)).steps.count, 3, "3 nights make a step")
        // Two sides need 4 nights each, as before.
        XCTAssertNil(ExperimentEvaluator.answer(.restingHR, drinks(nights(around(56, 3)), nights(around(61, 4)), nights(around(61, 4))), center: 0))
        XCTAssertNil(ExperimentEvaluator.answer(.restingHR, drinks(nights(around(56, 8)), nights([61]), nights([61, 61])), center: 0))
    }

    /// Weekend nights alone after 2 or more: that step can't be compared with weekday nights, but the two together can.
    func testAStepOfOtherDaysIsPutWithItsNeighbour() throws {
        let one = nights(around(57, 6)), two = nights(around(61, 5), weekend: { _ in true })
        let a = try XCTUnwrap(ExperimentEvaluator.answer(.restingHR, drinks(nights(around(56, 8)), one, two), center: 0))
        XCTAssertEqual(a.steps.count, 2)
        XCTAssertEqual(a.steps[1].nights, 11)
    }

    /// Each reading falls back by itself: a morning without a check-in thins out only how you felt.
    func testAReadingWithFewerNightsFallsBackAlone() throws {
        func side(_ n: Int, bpm: Double, felt: Int) -> [Night] {
            (0..<n).map { Night(weekend: false, values: $0 < felt ? [.restingHR: bpm, .felt: 100] : [.restingHR: bpm]) }
        }
        let s = drinks(side(8, bpm: 56, felt: 8), side(6, bpm: 56, felt: 2), side(6, bpm: 61, felt: 6))
        XCTAssertEqual(ExperimentEvaluator.answer(.restingHR, s, center: 0)?.steps.count, 3)
        XCTAssertEqual(ExperimentEvaluator.answer(.felt, s, center: 0)?.steps.count, 2)
    }

    // MARK: the rule for a difference

    /// 419.6 and 440.4 minutes are 20.8 apart, shown as 420 and 440. 439.6 and 420.4 are 19.2 apart, also shown as 440 and 420.
    func testTheAveragesAreComparedUnrounded() {
        func change(_ step: [Double], _ base: [Double], _ measure: ExperimentMeasure = .inBed) -> ExperimentChange {
            let r = { (v: [Double]) in v.map { DayTypeCheck.Reading(value: $0, weekend: false) } }
            return ExperimentEvaluator.compare(measure, r(step), with: r(base))
        }
        let near = change([420, 420, 420, 421, 421], [440, 440, 440, 439, 439])
        XCTAssertEqual([near.difference, near.limit], [-20, 20])
        XCTAssertEqual(near.direction, .aboutTheSame, "19.2 minutes")
        let far = change([420, 420, 420, 419, 419], [440, 440, 440, 441, 441])
        XCTAssertEqual([far.difference, far.limit], [-20, 20])
        XCTAssertEqual(far.direction, .lower, "20.8 minutes")
        // The nights of like days are 19.6 minutes apart; one weekend night makes it more in all.
        let r = { (v: [Double], weekend: Bool) in v.map { DayTypeCheck.Reading(value: $0, weekend: weekend) } }
        let like = ExperimentEvaluator.compare(.inBed, r([419, 419, 420, 420, 420], false) + r([440], true), with: r([400, 400, 400, 400, 400], false))
        XCTAssertEqual([like.dayType?.verdict], [.unclear])
        XCTAssertEqual(like.direction, .notClear)
        // Exactly 2 bpm, which comes out as a hair less.
        XCTAssertEqual(change([57.1, 57.1, 57.1], [55.1, 55.1, 55.1], .restingHR).direction, .higher)
    }

    /// 0.7.0 looked only at the spread of the nights without the habit.
    func testTheLargerSpreadDecides() {
        let calm = [440.0, 441, 440, 441, 440, 441], wild = [300.0, 530, 340, 480, 320, 500]
        let r = { (v: [Double]) in v.map { DayTypeCheck.Reading(value: $0, weekend: false) } }
        let a = ExperimentEvaluator.compare(.inBed, r(wild), with: r(calm)), b = ExperimentEvaluator.compare(.inBed, r(calm), with: r(wild))
        XCTAssertEqual([a.limit, a.difference], [b.limit, -b.difference])
        XCTAssertGreaterThan(a.limit, 100)
        XCTAssertEqual(a.direction, .notClear)
    }

    // MARK: whole experiments

    func testLateMealsRaiseTheHeartRateOver28Nights() throws {
        // Late on three weekdays and one weekend day a week: 45 minutes less and 4 bpm more, on both kinds of day.
        let late: (Int) -> Bool = { [0, 2, 4, 5].contains($0 % 7) }
        let out = run(.tag(.lateMeal), with: late) { d in
            let l = d > 0 && late(d - 1), jitter = d % 3 - 1
            return night(d, (l ? 415 : 460) + jitter * 5, asleep: (l ? 380 : 425) + jitter * 5, bpm: (l ? 61 : 57) + Double(jitter) / 2)
        }
        XCTAssertTrue(out.isComplete)
        XCTAssertEqual([out.daysElapsed, out.habitNights, out.otherNights], [28, 16, 12])
        XCTAssertEqual(out.headline?.measure, .restingHR)
        XCTAssertEqual(plain(out.summaryLine), "After a late meal, your resting heart rate runs 4 bpm higher than without one.")
        XCTAssertEqual(out.headline?.steps.map { plain($0.value) }, ["57 bpm", "61 bpm"])
        XCTAssertEqual(out.headline?.steps.map(\.name), ["Without", "Late meal"])
        XCTAssertEqual(plain(try XCTUnwrap(out.answer(.inBed)).sentence), "After a late meal, your nights run 45 min shorter than without one.")
        XCTAssertEqual(plain(try XCTUnwrap(out.answer(.asleep)).sentence), "After a late meal, you sleep 45 min less than without one.")
        XCTAssertEqual(out.others.map(\.measure), [.inBed, .asleep, .bedtime, .hrv])
        XCTAssertEqual(out.confidence, .clear)
        XCTAssertTrue(out.detailNote.hasSuffix(ExperimentEvaluator.caveat))
        XCTAssertEqual(out.progressLine, "Finished 29 Nov · 28 days · 16 nights with, 12 without")
    }

    func testTheProgressLineFollowsTheDays() {
        func line(_ today: Int, _ inYet: Bool) -> String {
            run(.tag(.morningWalk), days: 14, today: today, lastNightIn: inYet) { night($0) }.progressLine
        }
        XCTAssertEqual(line(5, true), "Day 6 of 14 · 3 nights with, 2 without")
        XCTAssertEqual(line(5, false), "Day 6 of 14 · 2 nights with, 2 without")
        XCTAssertEqual(line(13, true), "Day 14 of 14 · ends after tonight · 7 nights with, 6 without")
        XCTAssertEqual(line(14, false), "Day 14 of 14 · waiting for last night · 7 nights with, 6 without")
        XCTAssertEqual(line(14, true), "Finished 15 Nov · 14 days · 7 nights with, 7 without")
        XCTAssertEqual(line(400, true), line(14, true), "a finished experiment stays as it is")
        // One that goes on has no end of its own, and the nights after the plan count.
        var log = DayTagLog()
        for d in 0..<20 { if d % 2 == 0 { log.toggle(.morningWalk, on: day(d)) } else { log.toggleNothing(on: day(d)) } }
        var e = PersonalExperiment(habit: .tag(.morningWalk), startDay: day(0), targetDays: 14, goesOn: true)
        func going(_ today: Int) -> ExperimentOutcome {
            ExperimentEvaluator.evaluate(e, log: log, days: (0...20).map { night($0) }, today: day(today), lastNightIn: true, locale: Locale(identifier: "en_GB"))
        }
        XCTAssertEqual(going(13).progressLine, "Day 14 of 14 · 7 nights with, 6 without")
        XCTAssertEqual(going(20).progressLine, "Day 21 · counts on until you finish it · 10 nights with, 10 without")
        XCTAssertFalse(going(20).isComplete)
        e.endedDay = day(17)
        XCTAssertEqual(going(20).progressLine, "Finished 19 Nov · 18 days · 9 nights with, 9 without")
    }

    func testTooFewNightsSaysWhatIsMissing() {
        let early = run(.tag(.morningWalk), days: 14, today: 5) { night($0) }
        XCTAssertNil(early.headline)
        XCTAssertEqual(early.confidence, .early)
        XCTAssertEqual(early.summaryLine, "Needs at least 4 nights after a morning walk and 4 without one to compare.")
        XCTAssertEqual(early.detailNote, "Still needed: 1 more with it and 2 more without. Today asks about it from the evening on. A day without it also counts once you tap any other tag, or Nothing to tag.")
        // The night before is missing until the ring is read; then there are 4 on each side, of which 2 pairs are alike.
        for (inYet, without, verdict) in [(false, 3, nil), (true, 4, .tooFew)] as [(Bool, Int, DayTypeCheck.Verdict?)] {
            let out = run(.tag(.morningWalk), days: 14, with: { $0 < 4 }, today: 8, lastNightIn: inYet) { night($0) }
            XCTAssertEqual([out.habitNights, out.otherNights], [4, without])
            XCTAssertEqual(out.confidence, inYet ? .moderate : .early)
            XCTAssertEqual(out.answer(.inBed)?.steps.last?.change?.dayType?.verdict, verdict)
            XCTAssertFalse(out.isComplete)
        }
        let late = run(.tag(.morningWalk), days: 14, with: { $0 < 2 }) { night($0) }
        XCTAssertEqual(late.detailNote, "There were too few nights after a morning walk for an answer.")
        XCTAssertEqual(run(.tag(.alcohol), with: { $0 > 1 }) { night($0) }.detailNote, "There were too few nights without it for an answer.")
        XCTAssertEqual(run(.tag(.alcohol), days: 7, with: { $0 > 3 }) { night($0, $0 == 1 ? 90 : 450) }.detailNote,
                       "There were too few nights after alcohol and without it for an answer.")
    }

    func testOnlyTaggedDaysAndWholeNightsInsideItsDaysCount() {
        let log = DayTagLog(days: [day(-1): ["alcohol"], day(0): ["alcohol"], day(1): ["alcohol"], day(2): ["nothing"], day(3): ["magnesium"],
                                   day(5): ["from_a_newer_version"], day(28): ["alcohol"]])
        let out = ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.alcohol), startDay: day(0)), log: log,
                                               days: [night(0), night(1), night(2, 120), night(3), night(4), night(5), night(6), night(29)],
                                               today: day(40), lastNightIn: true)
        XCTAssertEqual([out.habitNights, out.otherNights], [1, 3])
    }

    func testAFinishedExperimentKeepsItsAnswer() {
        let read = { (d: Int) in self.night(d, d % 2 == 1 ? 420 : 460) }
        XCTAssertEqual(run(.tag(.morningWalk), today: 28, night: read), run(.tag(.morningWalk), today: 300, night: read))
    }

    /// The average bedtime is that of the nights that count: 8 other nights gone to bed at noon changed the answer.
    func testNightsThatDoNotCountDoNotMoveTheBedtime() throws {
        var log = DayTagLog()
        for d in 0..<8 { if d % 2 == 0 { log.toggle(.lateScreen, on: day(d)) } else { log.toggleNothing(on: day(d)) } }
        let read = (1...16).map { night($0, bed: $0 > 8 ? 11 * 60 + 30 : $0 % 2 == 1 ? 0 : 23 * 60) }
        let out = ExperimentEvaluator.evaluate(PersonalExperiment(habit: .tag(.lateScreen), startDay: day(0)), log: log, days: read,
                                               today: day(28), lastNightIn: true)
        XCTAssertEqual(out.headline?.measure, .bedtime)
        XCTAssertEqual(out.headline?.steps.last.map { plain($0.note) }, "1 h later")
        // The same for days whose steps the ring hasn't sent whole, or that it wasn't worn on.
        func walked(_ others: Int?) -> ExperimentAnswer? {
            run(.steps) { d in
                let bed: Int = 23 * 60 + [40, 0, 20][d % 3], steps: Int = [4_000, 7_000, 10_000][d % 3]
                return night(d, bed: d > 18 ? 11 * 60 + 20 : bed, steps: d < 18 ? steps : others)
            }.answer(.bedtime)
        }
        XCTAssertEqual(walked(nil)?.steps.map(\.value).map(plain), ["23:00", "23:20", "23:40"])
        XCTAssertEqual(walked(0), walked(nil))
    }

    func testHowYouFeltComesFromTheMorningCheckIn() throws {
        var checkIns = MorningCheckInLog()
        for d in 1...28 { checkIns.select(d % 2 == 1 ? .low : d % 4 == 0 ? .great : .good, on: day(d)) }
        let out = run(.tag(.alcohol), checkIns: checkIns) { night($0) }
        let felt = try XCTUnwrap(out.answer(.felt))
        XCTAssertEqual(felt.steps.map(\.value), ["14 of 14", "0 of 14"])
        XCTAssertEqual(felt.sentence, "After alcohol, you feel Good or Great less often than without it.")
        XCTAssertEqual(out.headline?.measure, .restingHR)
        XCTAssertNil(run(.tag(.alcohol)) { night($0) }.answer(.felt))
    }

    /// The headline is the first reading of the habit's own list with enough nights, whatever moved.
    func testTheHeadlineIsNeverPickedByWhatMoved() {
        for habit in ExperimentHabit.all {
            let order = ExperimentMeasure.order(for: habit)
            XCTAssertEqual(Set(order).count, order.count)
            XCTAssertEqual(order.count, habit == .bedtime ? 5 : 6)
        }
        for swing in [0, 90] {
            let moved = run(.tag(.alcohol)) { night($0, $0 % 2 == 1 ? 450 - swing : 450) }
            XCTAssertEqual(moved.headline?.measure, .restingHR)
            XCTAssertEqual(moved.summaryLine, "After alcohol, your resting heart rate is about the same as without it.")
            XCTAssertEqual(moved.answer(.inBed)?.steps[1].change?.named, swing > 0)
            XCTAssertEqual(run(.tag(.alcohol)) { night($0, $0 % 2 == 1 ? 450 - swing : 450, bpm: nil) }.headline?.measure, .inBed)
        }
        XCTAssertEqual(ExperimentMeasure.order(for: .tag(.lateScreen)).first, .bedtime)
        XCTAssertEqual(ExperimentMeasure.order(for: .tag(.alcohol)).prefix(3), [.restingHR, .felt, .inBed])
    }

    func testReadingsThatCannotBeRightAreLeftOut() {
        let v = ExperimentEvaluator.values(ExperimentDay(day: day(0), inBedMinutes: 400, asleepMinutes: 430, bedtimeMinute: 1440, restingHR: 0, hrv: .nan),
                                           feeling: nil, center: 0)
        XCTAssertEqual(v, [.inBed: 400])
    }

    // MARK: what the ring reads

    func testStepsAreSortedByThePersonsOwnDays() throws {
        // 28 days: a third each of about 4,000, 7,000 and 11,000 steps; 30 minutes more after the biggest.
        func level(_ d: Int) -> Int { [0, 1, 2, 1, 2, 0, 2, 0, 1][d % 9] }
        func steps(_ d: Int) -> Int { [4_010, 7_020, 11_030][level(d)] + d }
        let out = run(.steps) { d in night(d, 440 + (d > 0 && level(d - 1) == 2 ? 30 : 0) + d % 3, steps: steps(d)) }
        XCTAssertEqual(out.headline?.steps.map(\.name), ["Lighter days", "Usual days", "Bigger days"])
        XCTAssertEqual(plain(out.summaryLine), "After your usual days, your nights are about as long as after lighter ones. "
                       + "After your bigger days, they run 30 min longer.")
        XCTAssertEqual(out.headline?.steps.map { $0.detail.map(plain) }, ["up to 4,100 steps", nil, "from 11,000 steps"])
        XCTAssertEqual(out.headline?.steps.last?.begins, true)
        XCTAssertEqual(out.progressLine, "The 28 days to 29 Nov · 28 nights")
        XCTAssertEqual(out.otherNights + out.habitNights, 28)
    }

    func testDaysTooMuchAlikeOrTooFewGiveNoAnswer() {
        let alike = run(.steps) { night($0, steps: 7_000 + $0 * 10) }
        XCTAssertNil(alike.headline)
        XCTAssertEqual(alike.summaryLine, "Most of your days were too much alike to compare lighter with bigger ones.")
        // A day the ring hasn't sent whole, or wasn't worn, has no steps to sort by.
        let few = run(.steps) { night($0, steps: $0 < 11 ? 4_000 + $0 * 1_000 : $0 % 2 == 0 ? 0 : nil) }
        XCTAssertEqual(few.summaryLine, "Needs at least 12 days with steps in the 28 days. There are 11.")
        XCTAssertEqual(few.confidence, .early)
        XCTAssertEqual(few.detailNote, "This looks back over what the ring recorded, so there is nothing to tag.")
    }

    /// Equal values never end up in two steps, and every night is in one.
    func testThirdsKeepEqualDaysTogether() {
        for values in [[1000, 5000, 5000, 5000, 5000, 5000, 5000, 5000, 5000, 5000, 5000, 9000],
                       [1000, 1000, 1000, 1000, 1000, 1000, 1000, 9000, 9000, 9000, 9000, 9000],
                       (0..<28).map { 2_000 + $0 * 431 }] {
            let s = ExperimentEvaluator.sortBySteps(values.map { ($0, Night(weekend: false, values: [.inBed: Double($0)])) })
            let groups = ([s.base] + s.steps).map { Set($0.nights.map { $0.values[.inBed]! }) }
            for (i, a) in groups.enumerated() { for b in groups[(i + 1)...] { XCTAssertTrue(a.isDisjoint(with: b)) } }
            XCTAssertEqual(s.base.nights.count + s.all.nights.count, values.count)
            if s.missing == nil { XCTAssertEqual(s.steps.map(\.nights.count).reduce(0, +), s.all.nights.count) }
        }
        func sorted(_ values: [Int]) -> ExperimentEvaluator.Sorted { ExperimentEvaluator.sortBySteps(values.map { ($0, Night(weekend: false, values: [:])) }) }
        // Rounded to hundreds the two cuts, 6,010 and 6,090, pass each other.
        let close = sorted([3000, 3000, 3000, 6010, 6020, 6030, 6040, 6050, 6090, 11000, 11000, 11000])
        XCTAssertNil(close.missing)
        XCTAssertEqual(([close.base] + close.steps).map(\.nights.count), [4, 4, 4])
        XCTAssertEqual(plain(close.steps[1].name.detail ?? ""), "from 6,090 steps")
        // Rounded to 5,100 and 5,200 they would leave no day between them.
        let between = sorted([3000, 3000, 3000, 5010, 5050, 5050, 5050, 5050, 5290, 9000, 9000, 9000])
        XCTAssertEqual(([between.base] + between.steps).map(\.nights.count), [4, 4, 4])
        // One long walk doesn't set days apart that are alike.
        XCTAssertEqual(sorted([Int](repeating: 7000, count: 9) + [7100, 7200, 7300, 7400, 7400, 7400, 7400, 7400, 40000]).missing,
                       "Most of your days were too much alike to compare lighter with bigger ones.")
    }

    /// Bedtimes either side of midnight are one evening, and the earliest third is the first step.
    func testBedtimesAreSortedAcrossMidnight() throws {
        func bed(_ d: Int) -> Int { [1360, 1430, 50, 1430, 50, 1360, 50, 1360, 1430][d % 9] + d % 4 }   // 22:40, 23:50 and 00:50
        let out = run(.bedtime) { d in night(d, 470 - (bed(d) < 720 ? 45 : 0), bed: bed(d)) }
        XCTAssertEqual(out.headline?.steps.map(\.name), ["Earlier", "Usual", "Later"])
        XCTAssertEqual(plain(out.summaryLine), "With your usual bedtimes, your nights are about as long as with earlier ones. "
                       + "With your later bedtimes, they run 45 min shorter.")
        XCTAssertEqual(out.headline?.steps.map(\.detail), ["up to 22:45", nil, "from 00:50"])
        XCTAssertNil(out.answer(.bedtime))
        let same = run(.bedtime) { night($0, bed: 23 * 60 + $0 % 10) }
        XCTAssertEqual(same.summaryLine, "Most of your bedtimes were too much alike to compare earlier with later ones.")
        let shifts = run(.bedtime) { night($0, bed: $0 % 2 == 0 ? 23 * 60 : 11 * 60) }
        XCTAssertEqual(shifts.summaryLine, "Your bedtimes are too far apart to compare earlier with later ones.")
        // At the limit of "too far apart" the last digit of the average decides, so the nights are always added in their order.
        let limit = (1...20).map { night($0, $0 % 3 == 0 ? 390 : 450, bed: $0 % 3 == 0 || $0 == 20 ? 10 * 60 : 22 * 60) }
        func summary(_ days: [ExperimentDay]) -> String {
            ExperimentEvaluator.evaluate(PersonalExperiment(habit: .bedtime, startDay: day(0)), log: DayTagLog(), days: days, today: day(28),
                                         lastNightIn: true).summaryLine
        }
        XCTAssertEqual(Set((0..<40).map { _ in summary(limit.shuffled()) }).count, 1)
        // Nor does it matter which days they fall on.
        for early in [Set(1...7), Set(14...20)] {
            let answer = summary((1...20).map { night($0, early.contains($0) ? 390 : 450, bed: early.contains($0) ? 10 * 60 : 22 * 60) })
            XCTAssertEqual(plain(answer), "With your other bedtimes, your nights run 1 h longer than with earlier ones.")
        }
        XCTAssertTrue(shifts.progressLine.hasSuffix("28 nights"), shifts.progressLine)
        let few = run(.bedtime) { night($0, bed: $0 > 10 ? nil : $0 % 2 == 0 ? 23 * 60 : 11 * 60) }
        XCTAssertEqual(few.summaryLine, "Needs at least 12 nights with a bedtime in the 28 days. There are 10.")
    }

    // MARK: every sentence

    /// Whatever the nights are: no words this app doesn't use, no difference named under its floor, the same split for the
    /// same number of nights, and a headline whenever there are 4 nights on both sides.
    func testRandomNightsKeepTheRules() {
        var rng = Rng(71)
        let banned = ["diagnos", "disease", "illness", "treat", "symptom", "medical", "doctor", "abnormal", "\u{2014}", "  ", ". .", "nan"]
        for round in 0..<300 {
            let habit = ExperimentHabit.all[round % ExperimentHabit.all.count]
            var checkIns = MorningCheckInLog()
            for d in 1...28 where Bool.random(using: &rng) { checkIns.select(MorningFeeling.allCases.randomElement(using: &rng)!, on: day(d)) }
            let worn = (0...28).map { _ in Int.random(in: 0..<10, using: &rng) > 1 }
            let out = run(habit, checkIns: checkIns, with: { ($0 * 7 + round) % 5 < 2 }) { d in
                night(d, worn[d] ? Int.random(in: 300...560, using: &rng) : 60, asleep: Int.random(in: 200...600, using: &rng),
                      bed: (21 * 60 + Int.random(in: 0...300, using: &rng)) % 1440, bpm: Double.random(in: 48...70, using: &rng),
                      hrv: Bool.random(using: &rng) ? Double.random(in: 20...90, using: &rng) : nil, steps: Int.random(in: 0...16_000, using: &rng))
            }
            let answers = [out.headline].compactMap { $0 } + out.others
            var texts = [out.summaryLine, out.detailNote, out.progressLine]
            for a in answers { texts += [a.sentence, a.basis ?? ""] + a.steps.map(\.note) }
            for text in texts {
                for word in banned { XCTAssertFalse(text.lowercased().contains(word), text) }
            }
            for a in answers {
                XCTAssertTrue((2...3).contains(a.steps.count))
                XCTAssertGreaterThanOrEqual(a.steps[0].nights, 4)
                for s in a.steps.dropFirst() {
                    XCTAssertGreaterThanOrEqual(s.nights, a.steps.count == 3 ? 3 : 4)
                    if let c = s.change, c.named { XCTAssertGreaterThanOrEqual(abs(c.difference), a.measure.floor, a.sentence) }
                }
                XCTAssertLessThanOrEqual(a.steps.filter(\.begins).count, 1)
                XCTAssertTrue(a.steps.filter(\.begins).allSatisfy { $0.change?.named == true })
            }
            if habit.tag != nil { XCTAssertEqual(out.headline != nil, out.habitNights >= 4 && out.otherNights >= 4) }
        }
    }

    func testNoticesAndTitlesUseWellnessWords() {
        var texts = [ExperimentEvaluator.caveat, ExperimentEvaluator.chanceNote, ExperimentEvaluator.damagedNotice,
                     ExperimentEvaluator.unreadableNotice, ExperimentEvaluator.saveFailedNotice]
        texts += ExperimentHabit.all.map(\.title)
        let questions = ExperimentHabit.all.map(\.question) + TagKind.allCases.compactMap { $0.daily?.question }
        for q in questions { XCTAssertTrue(q.hasSuffix("?") && q.count < 60, q) }
        XCTAssertEqual(Set(questions).count, questions.count)
        XCTAssertEqual(TagKind.lateMeal.daily?.question, "What changes without late meals?")
        XCTAssertEqual(TagKind.morningWalk.daily?.question, "What changes with a morning walk every day?")
        texts += questions
        texts += TagKind.allCases.map(\.experimentWords.after) + TagKind.allCases.map(\.experimentWords.without)
        texts += ExperimentMeasure.allCases.map(\.title)
        texts += [ExperimentConfidence.early, .moderate, .clear].map(\.label)
        for text in texts {
            XCTAssertFalse(text.isEmpty)
            for word in ["diagnos", "disease", "illness", "treat", "symptom", "medical", "doctor", "accura", "\u{2014}"] {
                XCTAssertFalse(text.lowercased().contains(word), text)
            }
        }
    }

    // MARK: sample mode

    /// The pictures show one running experiment and a finished one, both with a step where the change begins, and a habit
    /// under "Past experiments".
    func testTheSampleShowsBothKinds() throws {
        for today in ["2026-12-26", "2026-12-28", "2027-01-01", "2026-03-01"] {
            let sample = ExperimentSample(today: today)
            XCTAssertEqual(sample, ExperimentSample(today: today))
            let found = sample.log.experiments.map {
                ExperimentEvaluator.evaluate($0, log: sample.tags, checkIns: sample.checkIns, days: sample.days, today: today, lastNightIn: true)
            }
            XCTAssertEqual(found.map(\.experiment.habit), [.tag(.lateMeal), .steps, .tag(.alcohol)])
            XCTAssertEqual(found.map(\.isComplete), [false, true, true])
            XCTAssertEqual(found.map { $0.experiment.isPast(today: today) }, [false, false, true])
            XCTAssertEqual(found.map { $0.headline?.steps.count }, [3, 3, 2], today)
            XCTAssertEqual(found[0].headline?.steps.map(\.name), ["Without", "Before 8", "8 or later"])
            XCTAssertEqual(found.map { $0.headline?.steps.last?.begins }, [true, true, true], "\(found.map(\.summaryLine))")
            XCTAssertNotNil(found[0].answer(.felt))
        }
        XCTAssertEqual(ExperimentSample(today: "nonsense").log.experiments, [])
    }
}
