import XCTest
@testable import RingDiaryCore

/// The tags the Daily tags card shows before "More" (docs/SCORES.md "Daily tags").
final class TagShortListTests: XCTestCase {
    private let today = "2026-12-30"

    /// A log with each tag on as many days before today as said, "Nothing to tag" on three more.
    private func log(_ counts: [TagKind: Int]) -> DayTagLog {
        var log = DayTagLog()
        for (tag, count) in counts {
            for k in 0..<count { log.toggle(tag, on: day(k + 1)) }
        }
        for k in 40..<43 { log.toggleNothing(on: day(k)) }
        return log
    }

    private func day(_ back: Int) -> String { IsoDay.iso(IsoDay.days(today)! - back)! }

    func testAFixedListBeforeAnythingIsTapped() {
        let first: [TagKind] = [.lateMeal, .lateCaffeine, .alcohol, .workout, .travel, .highStress]
        XCTAssertEqual(TagShortList.tags(DayTagLog(), on: today, today: today), first)
        // "Nothing to tag" alone says nothing about which tags someone uses.
        XCTAssertEqual(TagShortList.tags(log([:]), on: today, today: today), first)
        XCTAssertEqual(first.count, TagShortList.count)
        XCTAssertEqual(Set(TagShortList.start), Set(first))
    }

    func testTheTagsTappedMostInTheCardsOrder() {
        let l = log([.eveningMeditation: 9, .magnesium: 8, .lateScreen: 7, .restDay: 6, .morningWalk: 5, .coldShower: 4,
                     .alcohol: 3, .lateMeal: 1])
        XCTAssertEqual(TagShortList.tags(l, on: today, today: today),
                       [.morningWalk, .magnesium, .coldShower, .restDay, .lateScreen, .eveningMeditation])
    }

    /// With fewer than six tapped so far, the fixed list fills the places that are left, its first ones first.
    func testTheFixedListFillsUp() {
        XCTAssertEqual(TagShortList.tags(log([.magnesium: 2, .readingBeforeBed: 1]), on: today, today: today),
                       [.lateMeal, .lateCaffeine, .alcohol, .workout, .magnesium, .readingBeforeBed])
        // One of the fixed list that was tapped keeps its place, although it is the last of them.
        XCTAssertEqual(TagShortList.tags(log([.highStress: 1, .magnesium: 1, .restDay: 1]), on: today, today: today),
                       [.lateMeal, .lateCaffeine, .alcohol, .magnesium, .highStress, .restDay])
    }

    /// Equally often: the fixed list goes first, then the card's order, so the list is the same every time.
    func testATieIsAlwaysTheSame() {
        let all = Dictionary(uniqueKeysWithValues: TagKind.allCases.map { ($0, 2) })
        XCTAssertEqual(TagShortList.tags(log(all), on: today, today: today), TagShortList.tags(DayTagLog(), on: today, today: today))
        let others: [TagKind: Int] = [.morningWalk: 2, .morningSunlight: 2, .magnesium: 2, .coldShower: 2, .restDay: 2,
                                      .lateScreen: 2, .eveningWalk: 2]
        XCTAssertEqual(TagShortList.tags(log(others), on: today, today: today),
                       [.morningWalk, .morningSunlight, .magnesium, .coldShower, .restDay, .lateScreen])
    }

    /// A tag someone starts to use comes up in weeks, although six others were tapped for a year before it.
    func testOnlyTheLast90DaysCount() {
        XCTAssertEqual(TagShortList.windowDays, 90)
        let old: [TagKind] = [.lateMeal, .alcohol, .workout, .travel, .restDay, .lateScreen]
        var l = DayTagLog()
        for k in 15...365 { for tag in old where k % 7 == 0 { l.toggle(tag, on: day(k)) } }
        XCTAssertEqual(TagShortList.tags(l, on: today, today: today), old)
        for k in 1...14 { l.toggle(.magnesium, on: day(k)) }
        XCTAssertTrue(TagShortList.tags(l, on: today, today: today).contains(.magnesium))
        // 90 days with today: the 89th before it counts, the 90th no more, nor a day after it (a clock set back).
        for (back, counts) in [(1, true), (89, true), (90, false), (-1, false)] {
            var one = DayTagLog()
            one.toggle(.magnesium, on: day(back))
            XCTAssertEqual(TagShortList.tags(one, on: today, today: today).contains(.magnesium), counts, "\(back)")
        }
    }

    /// The page of a past day has the tags used now, those tapped after it too, not the ones of its own time.
    func testAPastDayHasTheSameListAsToday() {
        var l = log([.magnesium: 3, .restDay: 2])
        for k in 100...120 { l.toggle(.coldShower, on: day(k)) }
        let now = TagShortList.tags(l, on: today, today: today)
        XCTAssertTrue(now.contains(.magnesium) && !now.contains(.coldShower))
        for back in [20, 95] { XCTAssertEqual(TagShortList.tags(l, on: day(back), today: today), now, "\(back)") }
        // Its own tag is there as well.
        XCTAssertEqual(Set(TagShortList.tags(l, on: day(110), today: today)), Set(now).union([.coldShower]))
    }

    func testARunningExperimentAndTheDaysOwnTagsAreAlwaysThere() {
        var l = log([.lateMeal: 9])
        XCTAssertEqual(TagShortList.tags(l, on: today, today: today, always: [.coldShower]),
                       [.lateMeal, .lateCaffeine, .alcohol, .workout, .coldShower, .travel, .highStress])
        l.toggle(.lateScreen, on: today)
        XCTAssertEqual(TagShortList.tags(l, on: today, today: today, always: [.coldShower]),
                       [.lateMeal, .lateCaffeine, .alcohol, .workout, .coldShower, .travel, .highStress, .lateScreen])
        // On the page of another day it is one tap among others again, and here once is enough for a place.
        XCTAssertEqual(TagShortList.tags(l, on: day(1), today: today),
                       [.lateMeal, .lateCaffeine, .alcohol, .workout, .travel, .lateScreen])
    }

    /// A tap never takes another tag off the card, whatever was tapped before: the shown day doesn't count.
    func testATapMovesNoOtherTag() {
        let all = TagKind.allCases
        for round in 0..<60 {
            // Each round another mix of counts from 0 to 4.
            var l = log(Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.element, ($0.offset * (round + 3) + round) % 5) }))
            let before = TagShortList.tags(l, on: today, today: today)
            XCTAssertGreaterThanOrEqual(before.count, TagShortList.count)
            let tag = all[round % all.count]
            l.toggle(tag, on: today)
            XCTAssertEqual(Set(TagShortList.tags(l, on: today, today: today)), Set(before).union([tag]))
            // "Nothing to tag" takes the tag off; the card keeps what was tapped there (`always`).
            l.toggleNothing(on: today)
            XCTAssertEqual(TagShortList.tags(l, on: today, today: today), before)
            XCTAssertEqual(Set(TagShortList.tags(l, on: today, today: today, always: [tag])), Set(before).union([tag]))
        }
    }

    /// It only reads: the days stay as they are, and a tag behind "More" is compared as before.
    func testATagBehindMoreIsStillCompared() {
        var l = DayTagLog(), nights: [TagComparison.Night] = []
        for k in 1...28 {
            // Ten days with six other tags each, seven with the one behind "More", eleven with nothing.
            if k <= 10 {
                for tag in [TagKind.lateMeal, .alcohol, .workout, .magnesium, .restDay, .lateScreen] { l.toggle(tag, on: day(k)) }
            } else if k <= 17 {
                l.toggle(.coldShower, on: day(k))
            } else {
                l.toggleNothing(on: day(k))
            }
            nights.append(.init(day: day(k - 1), inBedMinutes: (11...17).contains(k) ? 300 : 440 + k % 3, restingHR: 55))
        }
        let before = l
        XCTAssertFalse(TagShortList.tags(l, on: today, today: today).contains(.coldShower))
        XCTAssertEqual(l, before)
        let rows = TagComparison.rows(log: l, nights: nights, today: today, lastNightIn: true)
        XCTAssertTrue(rows.contains { $0.tag == .coldShower })
    }
}
