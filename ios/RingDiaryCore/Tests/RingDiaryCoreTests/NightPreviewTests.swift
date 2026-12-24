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
            return PreviewNight(iso: iso, bedMinute: n.bed, readiness: n.score, basis: basis)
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
        XCTAssertEqual(NightPreview.record(nights: all)?.inRange, NightPreview.record(nights: all)?.of)
    }

    func testTheLimits() throws {
        let same = nights(30) { _, _ in (23 * 60, 80) }
        XCTAssertNotNil(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-30", nights: same))
        XCTAssertNil(NightPreview.compute(bedMinute: 23 * 60, wakeDay: "2026-11-29", nights: same), "29 nights before it")
        XCTAssertNil(NightPreview.record(nights: same))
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
        let r = try XCTUnwrap(NightPreview.record(nights: all))
        XCTAssertEqual(r.of - r.inRange, 1)
    }

    /// A score without HRV isn't put next to one with it.
    func testOnlyScoresFromTheSameReadings() {
        var all = nights(40) { _, _ in (23 * 60, 80) }
        for k in 20..<40 {
            all[k] = PreviewNight(iso: all[k].iso, bedMinute: 23 * 60, readiness: 99, basis: ScoreBasis(parts: ["sleep"]))
        }
        XCTAssertEqual(NightPreview.comparable(all).count, 20)
        XCTAssertEqual(NightPreview.comparable([]), [])
    }

    func testWordsPromiseNothing() {
        let texts = [NightPreviewWording.title, NightPreviewWording.open, NightPreviewWording.footer, NightPreviewWording.tooFew(bedtime: "23:00"),
                     NightPreviewWording.learning(12), NightPreviewWording.record((20, 24))]
        for text in texts {
            for word in ["will ", "should", "predict", "better", "improve", "because", "\u{2014}"] { XCTAssertFalse(text.contains(word), text) }
        }
    }
}
