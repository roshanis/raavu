// Before you go to bed: what followed the person's own earlier and later nights. Made-up nights only.
import XCTest
@testable import RingDiaryCore

final class NightPreviewTests: XCTestCase {
    private let basis = ScoreBasis(parts: ["hrv", "resting_hr", "sleep"])

    /// `count` nights ending on the days up to 2026-11-29 (a Sunday), newest first.
    private func nights(_ count: Int, _ make: (Int, String) -> (bed: Int, score: Int)) -> [PreviewNight] {
        let last = IsoDay.days("2026-11-29")!
        return (0..<count).map { back in
            let iso = IsoDay.iso(last - back)!
            let n = make(back, iso)
            return PreviewNight(iso: iso, bedDay: iso, bedMinute: n.bed, readiness: n.score, basis: basis)
        }
    }

    func testEarlyAndLateNights() throws {
        // Every other night begins at 22:30 and scores 85 to 89, the others at 00:10 and 70 to 74.
        let all = nights(60) { back, _ in back % 2 == 0 ? (22 * 60 + 30, 85 + back % 5) : (10, 70 + back % 5) }
        let early = try XCTUnwrap(NightPreview.compute(bedMinute: 22 * 60 + 45, wakeDay: "2026-11-30", nights: all))
        let late = try XCTUnwrap(NightPreview.compute(bedMinute: 23 * 60 + 45, wakeDay: "2026-11-30", nights: all))
        XCTAssertGreaterThanOrEqual(early.range.lowerBound, 85)
        XCTAssertLessThanOrEqual(late.range.upperBound, 74, "00:10 is 25 minutes after 23:45, across midnight")
        XCTAssertTrue(early.sameKindOfDay)
        XCTAssertFalse(early.weekend)
        XCTAssertTrue(early.nights.allSatisfy { !StepPaceComparison.isWeekend($0.iso) })
        XCTAssertNil(NightPreview.compute(bedMinute: 21 * 60, wakeDay: "2026-11-30", nights: all), "no night near it")
        let line = NightPreviewWording.line(early, bedtime: "22:45")
        XCTAssertTrue(line.hasPrefix("After \(early.nights.count) weekday nights that began within 30 minutes of 22:45, your Readiness was mostly 85 to 89"), line)
        XCTAssertNotNil(early.record)
    }

    func testTheLimits() throws {
        let same = nights(30) { _, _ in (23 * 60, 80) }
        XCTAssertNotNil(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-30", nights: same))
        let seven = try XCTUnwrap(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-07", nights: same), "7 nights before it")
        XCTAssertTrue(NightPreviewWording.line(seven, bedtime: "23:00").hasSuffix("your Readiness was 80."), "all of them, so not \"mostly\"")
        XCTAssertNil(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-06", nights: same), "6 nights before it")
        // Each night checked has 7 of the listed ones before it, and 7 checks are the fewest that say anything.
        func checked(_ count: Int) -> Int? {
            NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-30", nights: nights(count) { _, _ in (23 * 60, 80) })?.record?.of
        }
        XCTAssertEqual(checked(30), 13, "20 of the 30 are weekday nights")
        XCTAssertNil(checked(18), "12 are")
        XCTAssertEqual(checked(100), NightPreview.checkedNights)
        // Exactly 30 minutes away counts, 31 doesn't.
        XCTAssertNotNil(NightPreview.compute(bedMinute: 23 * 60 + 30, wakeDay: "2026-11-30", nights: same))
        XCTAssertNil(NightPreview.compute(bedMinute: 23 * 60 + 31, wakeDay: "2026-11-30", nights: same))
        // 8 weekend mornings in 30 days are enough for a Saturday; with 6 every kind of day counts.
        let saturday = try XCTUnwrap(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-12-05", nights: same))
        XCTAssertTrue(saturday.sameKindOfDay && saturday.weekend)
        let fewer = same.filter { !StepPaceComparison.isWeekend($0.iso) || $0.iso > "2026-11-08" }
            + nights(40) { _, _ in (23 * 60, 80) }.filter { !StepPaceComparison.isWeekend($0.iso) && $0.iso < "2026-10-31" }
        let mixed = try XCTUnwrap(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-12-05", nights: fewer))
        XCTAssertFalse(mixed.sameKindOfDay)
        XCTAssertFalse(NightPreviewWording.line(mixed, bedtime: "23:00").contains("weekend"))
    }

    /// One odd morning in ten doesn't set the range.
    func testASingleOddMorning() throws {
        let all = nights(42) { back, _ in (23 * 60, back == 2 ? 20 : 80) }
        XCTAssertEqual(try XCTUnwrap(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-30", nights: all)).range, 80...80)
        let p = try XCTUnwrap(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-30", nights: all))
        let r = try XCTUnwrap(p.record)
        XCTAssertEqual(r.of - r.inRange, 1)
    }

    /// The check is of the nights in the list: it once told of 20:00 nights under a range for 23:00, and under no range.
    func testTheCheckIsOfTheNightsShown() throws {
        // 30 newer nights at 20:00, every third 60 and the others 90, and 20 older ones at 23:00, all 50.
        let all = nights(50) { back, _ in back < 30 ? (20 * 60, back % 3 == 0 ? 60 : 90) : (23 * 60, 50) }
        func preview(_ minute: Int) -> NightPreview? { NightPreview.compute(bedMinute: minute, wakeDay: "2026-11-30", nights: all) }
        let late = try XCTUnwrap(preview(23 * 60))
        XCTAssertEqual(late.range, 50...50)
        XCTAssertEqual([late.record?.inRange, late.record?.of], [late.nights.count - 7, late.nights.count - 7])
        XCTAssertNil(preview(8 * 60 + 20), "no range, so nothing to check")
        // A score outside the range of those before it is told.
        let better = nights(28) { back, _ in (23 * 60, back < 7 ? 90 : 70) }
        let r = try XCTUnwrap(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-30", nights: better)?.record)
        XCTAssertLessThan(r.inRange, r.of)
    }

    /// A score without HRV isn't put next to one with it.
    func testOnlyScoresFromTheSameReadings() {
        XCTAssertEqual(NightPreview.comparable(split(40) { $0 < 20 }).map(\.readiness), Array(repeating: 80, count: 20))
        XCTAssertEqual(NightPreview.comparable([]), [])
    }

    /// The newest night's own kind only when 14 nights share it: one night without HRV, or the first weeks with the
    /// normal range, leave the page with the nights it had.
    func testAFewNightsOfAnotherKindDoNotEmptyThePage() {
        XCTAssertEqual(NightPreview.comparable(split(31) { $0 > 0 }).count, 30, "last night had no HRV")
        XCTAssertEqual(NightPreview.comparable(split(30) { $0 < 3 }).map(\.readiness), Array(repeating: 99, count: 27))
        XCTAssertEqual(NightPreview.comparable(split(41) { $0 < 13 }).count, 28, "13 of the new kind aren't enough")
        XCTAssertEqual(NightPreview.comparable(split(42) { $0 < 14 }).map(\.readiness), Array(repeating: 80, count: 14))
        XCTAssertEqual(NightPreview.comparable(split(26) { $0 < 13 }), [])
        XCTAssertEqual(NightPreview.comparable(split(42) { $0 < 14 }.shuffled()).map(\.iso),
                       nights(14) { _, _ in (0, 0) }.map(\.iso), "newest first, whatever the order they come in")
    }

    /// Nights scoring 80 where `counted` says so, and the others 99, without HRV.
    private func split(_ count: Int, _ counted: (Int) -> Bool) -> [PreviewNight] {
        nights(count) { _, _ in (23 * 60, 80) }.enumerated().map { back, night in
            counted(back) ? night : PreviewNight(iso: night.iso, bedDay: night.iso, bedMinute: night.bedMinute, readiness: 99, basis: ScoreBasis(parts: ["sleep"]))
        }
    }

    /// Plus and minus land on quarters of an hour, wherever the page starts, and go round midnight.
    /// Opened on Sunday at 00:30, the night still ends that Sunday, before a weekend day, and not on Monday.
    func testAfterMidnightItIsStillTheSameNight() {
        for (day, minute, page, wake) in [("2026-12-05", 23 * 60 + 30, "2026-12-05", "2026-12-06"),
                                          ("2026-12-06", 30, "2026-12-06", "2026-12-06"),
                                          ("2026-12-06", 30, "2026-12-05", "2026-12-06")] {   // left open past midnight
            let evening = TagComparison.tagDay(page: page, today: day, minuteOfDay: minute, wakeMinute: 480).day
            XCTAssertEqual(NightPreview.wakeDay(after: evening), wake, "\(day) \(minute) \(page)")
        }
    }

    func testTheBedtimeMovesByQuartersOfAnHour() {
        for (from, later, next) in [(23 * 60, true, 23 * 60 + 15), (23 * 60 + 5, true, 23 * 60 + 15), (23 * 60 + 5, false, 23 * 60),
                                    (23 * 60, false, 22 * 60 + 45), (23 * 60 + 50, true, 0), (0, false, 23 * 60 + 45), (5, false, 0)] {
            XCTAssertEqual(NightPreview.bedtime(from: from, later: later), next, "\(from) \(later)")
        }
    }

    func testWordsPromiseNothing() {
        let texts = [NightPreviewWording.title, NightPreviewWording.open, NightPreviewWording.footer, NightPreviewWording.tooFew(bedtime: "23:00"),
                     NightPreviewWording.learning(12), NightPreviewWording.record((20, 24))]
        XCTAssertTrue(NightPreviewWording.record((1, 9)).hasSuffix("In range: 1 of 9."))
        for text in texts {
            for word in ["will ", "should", "predict", "better", "improve", "because", "\u{2014}"] { XCTAssertFalse(text.contains(word), text) }
        }
    }
}
