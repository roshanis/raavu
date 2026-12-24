import XCTest
@testable import RingDiaryCore

/// Weekday nights are compared with weekday nights and weekend nights with weekend nights, in Daily tags
/// (and Ask) and in Personal experiments alike. All nights are made up.
final class DayTypeCheckTests: XCTestCase {
    private let first = IsoDay.days("2026-11-03")!   // a Tuesday: the mornings of 28 nights, 20 weekday and 8 weekend

    private struct Night {
        var tagged: Bool, minutes: Int, bpm: Double
    }

    /// `night(weekend, n)` is the n-th weekday or weekend night.
    private func screens(_ night: (Bool, Int) -> Night?) throws -> (tags: [TagComparison.Comparison], experiment: ExperimentOutcome) {
        var log = DayTagLog(), nights: [TagComparison.Night] = [], counts = [false: 0, true: 0]
        for d in first..<(first + 28) {
            let morning = try XCTUnwrap(IsoDay.iso(d)), day = try XCTUnwrap(IsoDay.iso(d - 1))
            let weekend = StepPaceComparison.isWeekend(morning)
            counts[weekend]! += 1
            guard let n = night(weekend, counts[weekend]!) else { continue }
            if n.tagged { log.toggle(.morningWalk, on: day) } else { log.toggleNothing(on: day) }
            nights.append(.init(day: morning, inBedMinutes: n.minutes, restingHR: n.bpm))
        }
        XCTAssertEqual(counts, [false: 20, true: 8])
        let today = try XCTUnwrap(IsoDay.iso(first + 27))
        let rows = TagComparison.rows(log: log, nights: nights, today: today, lastNightIn: true)
        let start = try XCTUnwrap(IsoDay.iso(first - 1))
        let experiment = PersonalExperiment(id: "walk", tag: .morningWalk, startDay: start, targetDays: 28)
        return (rows.first { $0.tag == .morningWalk }?.comparisons ?? [],
                ExperimentEvaluator.evaluate(experiment, log: log, nights: nights, today: today, lastNightIn: true))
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
        XCTAssertEqual(bed.dayType, .unclear)
        XCTAssertEqual(TagComparison.sentence(bed).replacingOccurrences(of: "\u{a0}", with: " "),
                       "Time in bed averaged 8 h on the 8 nights after, against 7 h 08 m on 20 other nights. "
                       + "With weekdays compared to weekdays and weekends to weekends, no clear difference is left.")
        XCTAssertEqual(s.experiment.inBed?.direction, .notClear)
        XCTAssertTrue(s.experiment.summaryLine.hasSuffix("no clear difference is left."), s.experiment.summaryLine)
        XCTAssertFalse(s.experiment.summaryLine.contains("more time in bed"))
        XCTAssertEqual(s.experiment.confidence, .moderate)
    }

    /// Codex's case on PR 137: 56 minutes and 7 bpm more turn into 60 minutes and 6 bpm less.
    func testAReversalIsSaid() throws {
        let s = try screens { weekend, n in
            let tagged = weekend ? n <= 7 : n <= 3
            return Night(tagged: tagged, minutes: (weekend ? 600 : 420) - (tagged ? 60 : 0),
                         bpm: (weekend ? 70 : 50) - (tagged ? 6 : 0))
        }
        // Daily tags' larger allowance for chance didn't name the time in bed before either.
        XCTAssertEqual(s.tags.map(\.dayType), [nil, .reversed])
        XCTAssertEqual(s.tags.map(\.direction), [.notClear, .notClear])
        XCTAssertEqual([s.experiment.inBed?.dayType, s.experiment.restingHR?.dayType], [.reversed, .reversed])
        for text in [TagComparison.sentence(s.tags[1]), s.experiment.summaryLine, s.experiment.detailNote] {
            XCTAssertTrue(text.contains("goes the other way"), text)
            XCTAssertFalse(text.contains("no clear difference"), text)
        }
        XCTAssertTrue(s.experiment.detailNote.hasSuffix(ExperimentEvaluator.caveat))
    }

    func testNothingAlikeToCompare() throws {
        let s = try screens { weekend, _ in Night(tagged: weekend, minutes: weekend ? 500 : 420, bpm: 60) }
        XCTAssertEqual(s.tags.first?.dayType, .noOverlap)
        XCTAssertEqual(s.experiment.inBed?.dayType, .noOverlap)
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
            XCTAssertEqual(s.tags.map(\.dayType), [.holds, .holds])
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
        // Averages 545 and 434: 111 minutes, 20 of them between like days.
        XCTAssertEqual(DayTypeCheck.of(difference: 111, tagged: readings(2, 6, plus: 20), other: other,
                                       floor: 20, noiseFactor: 2), .unclear)
        XCTAssertEqual(DayTypeCheck.of(difference: 151, tagged: readings(2, 6, plus: 80), other: other,
                                       floor: 20, noiseFactor: 2), .holds)
    }

    /// One weekday night among the tagged ones is not enough to go by when nights vary.
    func testThinOverlapIsNotEnough() {
        let other = [360.0, 480, 360, 480].map { DayTypeCheck.Reading(value: $0, weekend: false) }
        let tagged = [DayTypeCheck.Reading(value: 500, weekend: false)]
            + (0..<4).map { _ in DayTypeCheck.Reading(value: 540, weekend: true) }
        XCTAssertEqual(DayTypeCheck.of(difference: 112, tagged: tagged, other: other, floor: 20, noiseFactor: 2), .unclear)
    }
}
