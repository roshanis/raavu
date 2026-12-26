import Foundation
import XCTest
@testable import RingDiaryCore

/// What the list says about a tag before an experiment on it starts. All nights are made up.
final class ExperimentStartTests: XCTestCase {
    private let first = IsoDay.days("2026-11-02")!
    private func day(_ offset: Int) -> String { IsoDay.iso(first + offset)! }
    private func plain(_ s: String?) -> String? { s?.replacingOccurrences(of: "\u{a0}", with: " ") }

    /// 28 days with `tag` on those `with` says and "Nothing to tag" on those `tapped` says, seen on the day after.
    private func start(_ tag: TagKind = .lateMeal, with: (Int) -> Bool, tapped: (Int) -> Bool = { _ in true },
                       minutes: (Bool) -> Int = { _ in 450 }) -> ExperimentStart {
        var log = DayTagLog()
        // Tags from before the 28 days don't count.
        for d in -20..<0 { log.toggle(tag, on: day(d)) }
        for d in 0..<28 { if with(d) { log.toggle(tag, on: day(d)) } else if tapped(d) { log.toggleNothing(on: day(d)) } }
        let days = (-20...28).map { ExperimentDay(day: day($0), inBedMinutes: minutes(with($0 - 1)), bedtimeMinute: 1_380, restingHR: nil) }
        return ExperimentStart(tag, log: log, checkIns: MorningCheckInLog(), days: days, today: day(28), lastNightIn: true)
    }

    func testTheFirstLookIsAnAnswerOverTheLast28Days() throws {
        let found = start(with: { $0 % 2 == 0 }, minutes: { $0 ? 410 : 450 })
        XCTAssertEqual(plain(found.firstLook), "After a late meal, your nights run 40 min shorter than without one.")
        XCTAssertEqual(found.firstLookNote, "Other factors may explain part of this difference. An experiment tests it on new days.")
        XCTAssertEqual(start(with: { $0 % 2 == 0 }).firstLook, "After a late meal, your nights are about as long as without one.")
    }

    func testTooFewTaggedNightsAreCounted() {
        let one = start(with: { $0 == 3 })
        XCTAssertEqual(one.firstLook, "1 night after a late meal and 27 without one are too few to compare.")
        XCTAssertNil(one.firstLookNote)
        XCTAssertEqual(start(.magnesium, with: { _ in false }, tapped: { _ in false }).firstLook,
                       "0 nights after magnesium and 0 without it are too few to compare.")
    }

    func testTheLengthFollowsHowOftenTheTagWasTapped() {
        let cases: [(Int, Int, String?)] = [
            (0, 28, "You tagged Late meal on 0 of the last 28 days. An answer needs at least 4 nights with it."),
            (3, 28, "You tagged Late meal on 3 of the last 28 days. An answer needs at least 4 nights with it."),
            (4, 28, "You tagged Late meal on 4 of the last 28 days, so 28 days is the better length."),
            (9, 28, "You tagged Late meal on 9 of the last 28 days, so 28 days is the better length."),
            (10, 14, "You tagged Late meal on 10 of the last 28 days, so 14 days can be enough."),
            (18, 14, "You tagged Late meal on 18 of the last 28 days, so 14 days can be enough."),
            (19, 28, "You tagged Late meal on 19 of the last 28 days, so 28 days is the better length."),
            (25, 28, "You tagged Late meal on 25 of the last 28 days. An answer needs at least 4 nights without it."),
        ]
        for (tagged, days, hint) in cases {
            let found = start(with: { $0 >= 0 && $0 < tagged })
            XCTAssertEqual(found.suggestedDays, days, "\(tagged)")
            XCTAssertEqual(found.lengthHint, hint)
        }
        // With hardly a day tapped there is nothing to go by.
        let few = start(with: { $0 >= 0 && $0 < 12 }, tapped: { $0 < 13 })
        XCTAssertEqual(few.suggestedDays, 28)
        XCTAssertNil(few.lengthHint)
    }
}
