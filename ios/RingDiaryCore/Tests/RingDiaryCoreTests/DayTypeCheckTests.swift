import XCTest
@testable import RingDiaryCore

/// Weekday nights are compared with weekday nights and weekend nights with weekend nights, in Daily tags
/// (and Ask) and in Personal experiments alike. All nights are made up.
final class DayTypeCheckTests: XCTestCase {
    private let first = IsoDay.days("2026-11-03")!   // a Tuesday: the mornings of 28 nights, 20 weekday and 8 weekend

    private struct Night {
        var tagged: Bool, minutes: Int, bpm: Double?
    }

    /// `night(weekend, n)` is the n-th weekday or weekend night.
    private func screens(_ night: (Bool, Int) -> Night?, tag: TagKind = .morningWalk) throws
        -> (tags: [TagComparison.Comparison], experiment: ExperimentOutcome, ask: AskFacts) {
        var log = DayTagLog(), nights: [TagComparison.Night] = [], counts = [false: 0, true: 0]
        for d in first..<(first + 28) {
            let morning = try XCTUnwrap(IsoDay.iso(d)), day = try XCTUnwrap(IsoDay.iso(d - 1))
            let weekend = StepPaceComparison.isWeekend(morning)
            counts[weekend]! += 1
            guard let n = night(weekend, counts[weekend]!) else { continue }
            if n.tagged { log.toggle(tag, on: day) } else { log.toggleNothing(on: day) }
            nights.append(.init(day: morning, inBedMinutes: n.minutes, restingHR: n.bpm))
        }
        XCTAssertEqual(counts, [false: 20, true: 8])
        let today = try XCTUnwrap(IsoDay.iso(first + 27))
        let rows = TagComparison.rows(log: log, nights: nights, today: today, lastNightIn: true)
        let start = try XCTUnwrap(IsoDay.iso(first - 1))
        let experiment = PersonalExperiment(id: "walk", habit: .tag(tag), startDay: start, targetDays: 28)
        let ask = AskRaavu.improveFacts(nights: nights.map {
            AskNight(day: $0.day, asleepMinutes: $0.inBedMinutes, inBedMinutes: $0.inBedMinutes, bedtimeMinute: 23 * 60, wakeMinute: 7 * 60, restingHR: $0.restingHR)
        }, tags: log, today: today, lastNightIn: true)
        return (rows.first { $0.tag == tag }?.comparisons ?? [],
                ExperimentEvaluator.evaluate(experiment, log: log, days: nights.map {
                    ExperimentDay(day: $0.day, inBedMinutes: $0.inBedMinutes, restingHR: $0.restingHR)
                }, today: today, lastNightIn: true), ask)
    }

    /// Issue 149: 52 minutes more after walks, and none of it left between like days.
    func testAWeekendHabitDoesNotGetTheWeekendsSleep() throws {
        let s = try screens { weekend, n in
            Night(tagged: weekend ? n <= 6 : n <= 2, minutes: weekend ? 500 : 420, bpm: 60)
        }
        let bed = try XCTUnwrap(s.tags.first)
        XCTAssertEqual([bed.tagged - bed.other, bed.taggedNights, bed.otherNights], [52, 8, 20])
        XCTAssertGreaterThanOrEqual(52, bed.limit, "named before this check")
        XCTAssertEqual(bed.direction, .notClear)
        XCTAssertEqual(bed.dayType?.verdict, .unclear)
        XCTAssertEqual(TagComparison.sentence(bed).replacingOccurrences(of: "\u{a0}", with: " "),
                       "Time in bed averaged 8 h on the 8 nights after, against 7 h 08 m on 20 other nights. "
                       + "With weekdays compared to weekdays and weekends to weekends, no clear difference is left.")
        XCTAssertEqual(s.experiment.inBed?.direction, .notClear)
        XCTAssertTrue(s.experiment.summaryLine.hasSuffix("no clear difference is left."), s.experiment.summaryLine)
        XCTAssertFalse(s.experiment.summaryLine.contains("longer"))
        XCTAssertEqual(s.experiment.confidence, .moderate)
    }

    /// 25 minutes the other way among nights that differ by hours is no reversal (Antigravity, PR 225).
    func testANoisyTurnIsNotAReversal() {
        let tagged = (0..<4).map { _ in DayTypeCheck.Reading(value: 415, weekend: false) }
        let other = (0..<10).map { DayTypeCheck.Reading(value: $0 % 2 == 0 ? 340 : 540, weekend: false) }
        XCTAssertEqual(DayTypeCheck.of(difference: 60, tagged: tagged, other: other, floor: 20, noiseFactor: 2).verdict, .unclear)
    }

    /// Codex's case on PR 137: 56 minutes and 7 bpm more turn into 60 minutes and 6 bpm less.
    func testAReversalIsSaid() throws {
        let s = try screens { weekend, n in
            let tagged = weekend ? n <= 7 : n <= 3
            return Night(tagged: tagged, minutes: (weekend ? 600 : 420) - (tagged ? 60 : 0),
                         bpm: (weekend ? 70 : 50) - (tagged ? 6 : 0))
        }
        XCTAssertEqual(s.tags.map(\.dayType?.verdict), [.reversed, .reversed])
        XCTAssertEqual(s.tags.map(\.direction), [.notClear, .notClear])
        XCTAssertEqual([s.experiment.inBed?.dayType?.verdict, s.experiment.restingHR?.dayType?.verdict], [.reversed, .reversed])
        for text in [TagComparison.sentence(s.tags[1]), s.experiment.summaryLine, s.experiment.text(.restingHR)] {
            XCTAssertTrue(text.contains("it looks different"), text)
            XCTAssertFalse(text.contains("no clear difference"), text)
        }
        XCTAssertTrue(s.experiment.detailNote.hasSuffix(ExperimentEvaluator.caveat))
    }

    func testNothingAlikeToCompare() throws {
        let s = try screens { weekend, _ in Night(tagged: weekend, minutes: weekend ? 500 : 420, bpm: 60) }
        XCTAssertEqual(s.tags.first?.dayType?.verdict, .noOverlap)
        XCTAssertEqual(s.experiment.inBed?.dayType?.verdict, .noOverlap)
        XCTAssertTrue(s.experiment.summaryLine.contains("can't be compared fairly yet"), s.experiment.summaryLine)
    }

    /// A difference on weekdays and weekends alike is still named, also for a habit of weekdays only.
    func testARealDifferenceIsStillNamed() throws {
        for weekdaysOnly in [false, true] {
            let s = try screens { weekend, n in
                let tagged = weekend ? !weekdaysOnly && n <= 4 : n <= 8
                return Night(tagged: tagged, minutes: (weekend ? 460 : 420) + (tagged ? 80 : 0) + (n % 2) * 6,
                             bpm: tagged ? 54 : 60)
            }
            XCTAssertEqual(s.tags.map(\.direction), [.higher, .lower], "\(weekdaysOnly)")
            XCTAssertEqual(s.tags.map(\.dayType?.verdict), [.holds, .holds])
            XCTAssertEqual([s.experiment.inBed?.direction, s.experiment.restingHR?.direction], [.higher, .lower])
            XCTAssertEqual(s.experiment.confidence, .clear)
            XCTAssertTrue(TagComparison.sentence(s.tags[0]).hasPrefix("Time in bed was longer on the"))
        }
    }

    /// Most of the difference is the weekend's: what is left is too small for the number shown.
    func testLessThanHalfLeftIsNotNamed() {
        func readings(_ weekday: Int, _ weekend: Int, plus: Double) -> [DayTypeCheck.Reading] {
            (0..<weekday).map { _ in .init(value: 420 + plus, weekend: false) }
                + (0..<weekend).map { _ in .init(value: 560 + plus, weekend: true) }
        }
        let other = readings(18, 2, plus: 0)
        // Averages 545 and 434: 111 minutes, 20 of them between like days. Then 625 and 434, with 100 left.
        XCTAssertEqual(DayTypeCheck.of(difference: 111, tagged: readings(2, 6, plus: 20), other: other,
                                       floor: 20, noiseFactor: 2).verdict, .unclear)
        XCTAssertEqual(DayTypeCheck.of(difference: 191, tagged: readings(2, 6, plus: 100), other: other,
                                       floor: 20, noiseFactor: 2).verdict, .holds)
    }

    /// What a difference names rests on at least three pairs of like nights, over weekdays and weekends together.
    func testOneOrTwoNightsDecideNothing() {
        func check(_ tagged: (Int, Int), _ other: (Int, Int)) -> DayTypeCheck {
            func readings(_ n: (Int, Int), _ minutes: Double) -> [DayTypeCheck.Reading] {
                (0..<n.0).map { _ in .init(value: minutes, weekend: false) } + (0..<n.1).map { _ in .init(value: minutes, weekend: true) }
            }
            return DayTypeCheck.of(difference: -80, tagged: readings(tagged, 390), other: readings(other, 470), floor: 20, noiseFactor: 2)
        }
        for (tagged, other) in [((1, 8), (19, 0)), ((2, 7), (20, 0)), ((0, 7), (20, 1)), ((1, 7), (19, 1)), ((2, 7), (18, 1))] {
            XCTAssertEqual(check(tagged, other).verdict, .tooFew, "\(tagged) \(other)")
        }
        for (tagged, other) in [((3, 8), (19, 0)), ((0, 5), (20, 3)), ((2, 7), (18, 2)), ((8, 0), (8, 0))] {
            XCTAssertEqual(check(tagged, other).verdict, .holds, "\(tagged) \(other)")
        }
        XCTAssertEqual(check((1, 7), (19, 1)).note, "Too few nights are from the same kind of day to compare fairly yet: "
                       + "1 weekday night after and 19 others, 7 weekend nights after and 1 other.")
        XCTAssertEqual(check((3, 8), (19, 0)).basis, "It also holds between like days: 3 weekday nights after and 19 others.")
        XCTAssertNil(check((2, 7), (18, 2)).basis)
        XCTAssertNil(check((8, 0), (8, 0)).basis, "every night is a weekday night")
        XCTAssertNil(check((1, 8), (19, 0)).basis)
    }

    /// Codex's cases on PR 225: one extra weekday, or one free weekend night, gave "Clear sample", a tip in Ask and
    /// "81 minutes less".
    func testAWeekendHabitWithOneOddNightGivesNoTip() throws {
        let late = try screens({ weekend, n in
            let tagged = weekend || n == 1
            return Night(tagged: tagged, minutes: tagged ? 390 : n <= 11 ? 482 : 458, bpm: 60)
        }, tag: .lateMeal)
        let free = try screens { weekend, n in
            Night(tagged: weekend && n <= 7, minutes: weekend ? (n <= 7 ? 510 : 450) : (n % 2 == 0 ? 410 : 430), bpm: 60)
        }
        for s in [late, free] {
            XCTAssertEqual(s.tags.first?.direction, .notClear)
            XCTAssertEqual(s.tags.first?.dayType?.verdict, .tooFew)
            XCTAssertEqual(s.experiment.inBed?.direction, .notClear)
            XCTAssertEqual(s.experiment.confidence, .moderate)
            XCTAssertTrue(s.experiment.summaryLine.contains("Too few nights are from the same kind of day"), s.experiment.summaryLine)
            for word in ["less time", "more time", "longer", "shorter"] { XCTAssertFalse(s.experiment.summaryLine.contains(word)) }
        }
        XCTAssertFalse(late.ask.lines.contains { $0.contains("After days you tagged") }, "\(late.ask.lines)")
        // Enough like nights: the tip is there, and the counts it rests on.
        let real = try screens({ weekend, n in
            let tagged = weekend || n <= 4
            return Night(tagged: tagged, minutes: tagged ? 390 : n <= 12 ? 482 : 458, bpm: 60)
        }, tag: .lateMeal)
        XCTAssertTrue(real.ask.lines.contains { $0.contains("After days you tagged") }, "\(real.ask.lines)")
        XCTAssertTrue(real.experiment.text(.inBed).hasSuffix("It also holds between like days: 4 weekday nights after and 16 others."),
                      real.experiment.text(.inBed))
        XCTAssertEqual(real.experiment.confidence, .moderate, "4 pairs of like nights")
        XCTAssertTrue(TagComparison.sentence(try XCTUnwrap(real.tags.first)).hasSuffix("4 weekday nights after and 16 others."))
    }

    /// Without a like night on the other side even "30 minutes longer, within your usual variation" says too much.
    func testNoDirectionWithoutLikeNightsEvenWhenNotClear() throws {
        let s = try screens { weekend, n in Night(tagged: weekend, minutes: weekend ? 450 : (n % 2 == 0 ? 380 : 460), bpm: weekend ? 64 : (n % 2 == 0 ? 55 : 65)) }
        XCTAssertEqual(s.tags.map(\.dayType?.verdict), [.noOverlap, .noOverlap])
        XCTAssertEqual([s.experiment.inBed?.dayType?.verdict, s.experiment.restingHR?.dayType?.verdict], [.noOverlap, .noOverlap])
        XCTAssertEqual(s.experiment.confidence, .moderate)
        for text in s.tags.map(TagComparison.sentence) + [s.experiment.summaryLine, s.experiment.text(.restingHR)] {
            XCTAssertTrue(text.contains("can't be compared fairly yet"), text)
            for word in ["longer", "higher", "variation"] { XCTAssertFalse(text.contains(word), text) }
        }
    }

    /// Seven weekday pairs for time in bed and three for resting heart rate: each reading has its own counts.
    func testEachReadingHasItsOwnCounts() throws {
        let s = try screens { weekend, n in
            Night(tagged: weekend || n <= 7, minutes: 480 + n % 2 * 2,
                  bpm: weekend || n <= 3 ? 64 : n <= 7 ? nil : 56)
        }
        XCTAssertEqual(s.experiment.inBed?.direction, .aboutTheSame)
        XCTAssertEqual([s.experiment.inBed?.likePairs, s.experiment.restingHR?.likePairs], [7, 3])
        XCTAssertEqual(s.experiment.restingHR?.dayType?.verdict, .holds)
        XCTAssertTrue(s.experiment.text(.restingHR).contains("It also holds between like days: 3 weekday nights after and"), s.experiment.text(.restingHR))
        XCTAssertEqual(s.experiment.confidence, .clear, "for the headline, time in bed; heart rate has its own count")
        XCTAssertEqual(s.experiment.answer(.restingHR)?.steps.map(\.nights), [13, 11])
    }

    /// "About the same" can hide a habit that takes the weekend's longer sleep away.
    func testAboutTheSameNeedsLikeNightsToo() throws {
        let s = try screens { weekend, n in Night(tagged: weekend, minutes: 450 + n % 2, bpm: 60) }
        XCTAssertEqual(s.tags.map(\.dayType?.verdict), [.noOverlap, .noOverlap])
        XCTAssertFalse(s.experiment.summaryLine.contains("about the same"), s.experiment.summaryLine)
    }

    /// Codex, PR 225: 30 minutes less on both kinds of day, and 21 more over all nights.
    func testASmallDifferenceThatTurnsRoundIsSaid() throws {
        let s = try screens { weekend, n in
            if weekend { return Night(tagged: n <= 6, minutes: n <= 6 ? 510 : 540, bpm: 60) }
            return Night(tagged: n <= 5, minutes: n <= 5 ? 390 : 420, bpm: 60)
        }
        XCTAssertEqual(s.experiment.inBed?.difference, 21)
        XCTAssertEqual(s.experiment.inBed?.dayType?.verdict, .reversed)
        XCTAssertFalse(s.experiment.summaryLine.contains("longer"), s.experiment.summaryLine)
        XCTAssertEqual(s.experiment.confidence, .moderate)
    }

    /// Codex, PR 225: the weekdays show nothing, and one weekend night without a late meal would decide the tip.
    func testOneNightDecidesNothing() throws {
        for lone in [500, 420] {
            let s = try screens({ weekend, n in
                if weekend { return Night(tagged: n <= 7, minutes: n <= 7 ? 420 : lone, bpm: 60) }
                return Night(tagged: n <= 2, minutes: n % 2 == 0 ? 460 : 480, bpm: 60)
            }, tag: .lateMeal)
            XCTAssertEqual(s.experiment.inBed?.dayType?.verdict, .tooFew)
            XCTAssertFalse(s.ask.lines.contains { $0.contains("After days you tagged") }, "\(s.ask.lines)")
        }
    }

    /// Six pairs of like nights are not enough. The word stands for the headline's reading, here time in bed after a
    /// walk and resting heart rate after alcohol, and each reading shows how many nights it has.
    func testEnoughNightsNeedsSevenPairsForTheHeadline() throws {
        for (minutes, bpm) in [(7, 7), (6, 6), (7, 6), (7, 3), (7, 0)] {
            for tag in [TagKind.morningWalk, .alcohol] {
                let s = try screens({ weekend, n in
                    guard !weekend, n <= 7 + minutes else { return nil }
                    return Night(tagged: n <= 7, minutes: 450, bpm: n <= 7 + bpm ? 60 : nil)
                }, tag: tag)
                XCTAssertEqual([s.experiment.inBed?.likePairs, s.experiment.restingHR?.likePairs], [minutes, bpm < 4 ? nil : bpm])
                let heart = tag == .alcohol && bpm >= 4
                XCTAssertEqual(s.experiment.headline?.measure, heart ? .restingHR : .inBed)
                XCTAssertEqual(s.experiment.confidence, (heart ? bpm : minutes) >= 7 ? .clear : .moderate)
                XCTAssertEqual(s.experiment.headline?.steps.map(\.nights), [heart ? bpm : minutes, 7])
            }
        }
    }

    /// Weekday nights that nothing is compared with don't widen the allowance for chance (Free Milk, PR 225).
    func testNightsWithoutALikeOneDoNotCount() {
        let tagged = (0..<6).map { DayTypeCheck.Reading(value: 500 + Double($0 % 2) * 2, weekend: true) }
        let weekends: [DayTypeCheck.Reading] = (0..<4).map { .init(value: 430 + Double($0 % 2) * 2, weekend: true) }
        let weekdays: [DayTypeCheck.Reading] = (0..<20).map { .init(value: $0 % 2 == 0 ? 300.0 : 540.0, weekend: false) }
        XCTAssertEqual(DayTypeCheck.of(difference: 80, tagged: tagged, other: weekends + weekdays, floor: 20, noiseFactor: 2).verdict, .holds)
    }

    /// Only the kinds of day that were compared are named.
    func testTheNoteNamesWhatWasCompared() {
        func readings(_ n: Int, _ minutes: Double, weekend: Bool) -> [DayTypeCheck.Reading] {
            (0..<n).map { .init(value: minutes + Double($0 % 2) * 2, weekend: weekend) }
        }
        for (weekend, name) in [(false, "weekday"), (true, "weekend")] {
            let same = DayTypeCheck.of(difference: 40, tagged: readings(4, 420, weekend: weekend) + readings(6, 500, weekend: !weekend),
                                       other: readings(9, 420, weekend: weekend), floor: 20, noiseFactor: 2)
            XCTAssertEqual(same.note, "Among \(name) nights alone, no clear difference is left.")
        }
    }
}

private extension ExperimentOutcome {
    var inBed: ExperimentChange? { answer(.inBed)?.steps.last?.change }
    var restingHR: ExperimentChange? { answer(.restingHR)?.steps.last?.change }
    /// Everything the card can show about a reading.
    func text(_ measure: ExperimentMeasure) -> String {
        [answer(measure)?.sentence, answer(measure)?.basis].compactMap { $0 }.joined(separator: " ")
    }
}
