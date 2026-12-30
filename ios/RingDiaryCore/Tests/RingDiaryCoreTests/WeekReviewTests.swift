// The weekly summary's rules and words (docs/SCORES.md "Weekly summary"). Synthetic data only.
import Foundation
import XCTest
@testable import RingDiaryCore

/// The week end most tests use: Sunday 15 Nov 2026. Its week is 9 to 15 Nov, the 4 weeks before
/// 12 Oct to 8 Nov.
private let end = "2026-11-15"

/// The day `back` days before `end` (0 is the week end, 6 the week's Monday, 7 to 34 the 4 weeks before).
private func iso(_ back: Int) -> String {
    IsoDay.iso(IsoDay.days(end)! - back)!
}

/// A day with data, `back` days before `end`, with what `fill` sets.
private func day(_ back: Int, _ fill: (inout WeekDay) -> Void = { _ in }) -> WeekDay {
    var d = WeekDay(iso: iso(back), hasData: true)
    fill(&d)
    return d
}

private func review(_ days: [WeekDay], regularity: Int? = nil, nights: Int = 0) -> WeekReview {
    WeekReview.compute(weekEnd: end, days: days, regularity: regularity, regularityNights: nights)
}

/// A day that counts for `kind` with the value `v` (whole minutes, bpm, ms, steps or score).
private func counting(_ kind: WeekReview.Kind, _ back: Int, _ v: Int) -> WeekDay {
    day(back) { d in
        switch kind {
        case .readiness: d.readiness = v
        case .sleep: d.sleep = v
        case .activity: d.activity = v; d.steps = 5000
        case .asleep: d.nightMinutes = 480; d.stageMinutes = ["light": v]
        case .restingHR: d.restingHR = Double(v)
        case .hrv: d.hrvNight = Double(v)
        case .steps: d.steps = v
        }
    }
}

/// SplitMix64, a small fixed-seed generator, so the synthetic series are the same on every run.
private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// In [0, 1).
    mutating func uniform() -> Double { Double(next() >> 11) * 0x1.0p-53 }
    /// A standard normal value (Box-Muller, the cosine half).
    mutating func normal() -> Double {
        let u1 = 1 - uniform(), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
}

final class WeekReviewDayTests: XCTestCase {
    func testWeekEndOnEachWeekday() {
        XCTAssertEqual(WeekReview.weekEnd(today: "2026-11-16"), "2026-11-15")   // Monday: yesterday
        XCTAssertEqual(WeekReview.weekEnd(today: "2026-11-17"), "2026-11-15")   // Tuesday: 2 days ago
        XCTAssertEqual(WeekReview.weekEnd(today: "2026-11-22"), "2026-11-15")   // Sunday: 7 days ago
        XCTAssertEqual(WeekReview.weekEnd(today: "2026-11-23"), "2026-11-22")
        // Every day from Monday 16 to Sunday 22 Nov gives the same week; Sunday 15 itself is not in its own.
        for d in 16...22 {
            XCTAssertEqual(WeekReview.weekEnd(today: "2026-11-\(d)"), "2026-11-15", "\(d)")
        }
        XCTAssertEqual(WeekReview.weekEnd(today: "2026-11-15"), "2026-11-08")
        XCTAssertEqual(IsoDay.weekday("2026-11-16"), 0)
        XCTAssertEqual(IsoDay.weekday("2026-11-15"), 6)
        XCTAssertEqual(IsoDay.weekday("1970-01-01"), 3)   // a Thursday
    }

    func testWeekEndAcrossTheYearAndALeapDay() {
        XCTAssertEqual(WeekReview.weekEnd(today: "2027-01-04"), "2027-01-03")
        XCTAssertEqual(WeekReview.weekEnd(today: "2028-03-01"), "2028-02-27")
        XCTAssertEqual(IsoDay.weekday("2028-02-29"), 1)   // a Tuesday
        XCTAssertEqual(WeekReview.weekEnd(today: "2028-02-29"), "2028-02-27")
        XCTAssertEqual(WeekReview.weekStart(weekEnd: "2027-01-03"), "2026-12-28")
        XCTAssertEqual(WeekReview.weekStart(weekEnd: "2028-03-05"), "2028-02-28")
    }

    func testWindows() {
        XCTAssertEqual(WeekReview.weekStart(weekEnd: end), "2026-11-09")
        XCTAssertEqual(iso(6), "2026-11-09")
        XCTAssertEqual(iso(7), "2026-11-08")
        XCTAssertEqual(iso(34), "2026-10-12")
        // A Sleep score on each edge day: 9 Nov and 15 Nov are in the week, 12 Oct and 8 Nov in the 4
        // weeks before, 11 Oct and 16 Nov in neither.
        let edges = ["2026-10-11", "2026-10-12", "2026-11-08", "2026-11-09", "2026-11-15", "2026-11-16"]
        let r = review(edges.map { WeekDay(iso: $0, hasData: true, sleep: 80) })
        XCTAssertEqual(r.facts[.sleep]?.weekCount, 2)
        XCTAssertEqual(r.facts[.sleep]?.beforeCount, 2)
        XCTAssertEqual(r.daysWithData, 2)
        XCTAssertEqual(r.weekStart, "2026-11-09")
        XCTAssertEqual(r.weekEnd, end)
    }

    func testNotADayGivesNil() {
        for bad in ["", "2026-13-01", "2026-02-29", "2026-11-31", "2026-11-1", "2026-11-16T08:00",
                    "26-11-16", "2026/11/16", "abcd-ef-gh", "0000-01-01"] {
            XCTAssertNil(WeekReview.weekEnd(today: bad), bad)
            XCTAssertNil(WeekReview.weekStart(weekEnd: bad), bad)
            XCTAssertNil(IsoDay.days(bad), bad)
        }
        XCTAssertNil(WeekReview.weekEnd(today: "0001-01-01"))   // its Sunday would be before year 1
        let r = WeekReview.compute(weekEnd: "not a day", days: [WeekDay(iso: "2026-11-15", hasData: true)],
                                   regularity: nil, regularityNights: 0)
        XCTAssertEqual(r.weekStart, "")
        XCTAssertEqual(r.daysWithData, 0)
    }
}

final class WeekReviewRuleTests: XCTestCase {
    /// Codex's case on PR 225: two mornings without last night's sleep turn a steady Readiness into "3 points higher".
    func testReadinessWithoutItsSleepIsNoGainOfTheWeek() throws {
        let all: Set<String> = ["sleep", "hrv", "resting_hr"], night = all.subtracting(["sleep"])
        func week(_ value: @escaping (Int) -> (Int, Set<String>)) -> WeekReview {
            review((0..<35).map { back in day(back) { ($0.readiness, $0.readinessParts) = value(back) } })
        }
        for missing in [2, 7] {
            let r = week { $0 < missing ? (100, night) : (90, all) }
            let f = try XCTUnwrap(r.facts[.readiness])
            XCTAssertTrue(f.unlike)
            XCTAssertNil(f.direction)
            XCTAssertNil(f.difference)
            XCTAssertEqual(WeekReviewWording.mainRows(r)[0].caption, "Not compared with the 4 weeks before (90): other readings "
                           + "counted on some days, and that alone can move the score.")
            XCTAssertEqual(WeekReviewWording.headline(r), "Readiness can't be compared this week, because other readings counted "
                           + "on some days. Each number is last week's average.")
        }
        // A rise that is there between like days is still named, and so is one with the same parts on every day.
        for parts in [night, all] {
            let r = week { $0 < 2 ? (100, parts) : $0 < 7 ? (97, all) : (90, all) }
            XCTAssertEqual(r.facts[.readiness]?.direction, .higher)
            XCTAssertEqual(r.facts[.readiness]?.unlike, false)
        }
        // Half of the rise at least must be there between like days (Antigravity).
        for (odd, unlike) in [(100, false), (103, true)] {
            XCTAssertEqual(week { $0 < 3 ? (odd, night) : $0 < 7 ? (93, all) : (90, all) }.facts[.readiness]?.unlike, unlike)
        }
        // About the same needs like days too (Codex): 4 points lower hides behind two mornings without their sleep, and a
        // week without any sleep has no like day at all.
        XCTAssertEqual(week { $0 == 0 ? (92, night) : (90, all) }.facts[.readiness]?.direction, .same)
        XCTAssertEqual(week { $0 < 2 ? (100, night) : $0 < 7 ? (92, all) : (96, all) }.facts[.readiness]?.unlike, true)
        XCTAssertEqual(week { $0 < 7 ? (100, night) : (99, all) }.facts[.readiness]?.unlike, true)
        // 4 like days in the week and 14 before are enough, 3 or 13 are not.
        for (n, m, unlike) in [(4, 14, false), (3, 15, true), (4, 13, true)] {
            XCTAssertEqual(week { ($0 < 7 ? $0 < n : $0 < 7 + m) ? ($0 < 7 ? 97 : 90, all) : ($0 < 7 ? 97 : 90, night) }
                .facts[.readiness]?.unlike, unlike, "\(n) \(m)")
        }
    }

    /// Issue 234: for someone who sleeps far outside the fixed hours, the same nights score 10 points more once their own
    /// usual hours count.
    func testOwnSleepHoursAreNoGainOfTheWeek() throws {
        func week(could: ClosedRange<Int>? = nil, _ value: @escaping (Int) -> (score: Int, fixed: Int, own: Bool)) -> WeekReview {
            review((0..<35).map { back in
                day(back) {
                    let v = value(back)
                    ($0.sleep, $0.sleepWithFixedHours, $0.sleepOwnHours) = (v.score, v.fixed, v.own)
                    $0.sleepCouldBe = v.own ? nil : could ?? max(0, v.fixed - 10)...min(100, v.fixed + 10)
                }
            })
        }
        let jump = week { $0 < 10 ? (92, 82, true) : (82, 82, false) }
        let f = try XCTUnwrap(jump.facts[.sleep])
        XCTAssertTrue(f.unlike)
        XCTAssertNil(f.direction)
        XCTAssertNil(f.difference)
        let row = try XCTUnwrap(WeekReviewWording.mainRows(jump).first { $0.id == "sleep" })
        XCTAssertEqual(row.caption, "Not compared with the 4 weeks before (83): some nights were scored against your own usual hours "
                       + "and some against fixed ones, and that alone can move the score.")
        XCTAssertEqual(WeekReviewWording.headline(jump), "Sleep can't be compared this week, because Raavu scored some nights against "
                       + "your own usual hours and some against fixed ones. Each number is last week's average.")
        // With Readiness not compared either, the headline names both.
        let both = review((0..<35).map { back in
            day(back) {
                ($0.readiness, $0.readinessParts) = (90, back < 7 ? ["hrv", "resting_hr"] : ["hrv", "resting_hr", "sleep"])
                ($0.sleep, $0.sleepWithFixedHours, $0.sleepOwnHours) = (back < 10 ? 92 : 82, 82, back < 10)
                $0.sleepCouldBe = back < 10 ? nil : 72...92
            }
        })
        XCTAssertEqual(WeekReviewWording.headline(both), "Readiness and Sleep can't be compared this week, because other readings "
                       + "counted on some days, and Raavu scored some nights against your own usual hours and some against fixed "
                       + "ones. Each number is last week's average.")
        // The same when the own hours are lost again.
        XCTAssertEqual(week { $0 < 7 ? (82, 82, false) : (92, 82, true) }.facts[.sleep]?.unlike, true)
        // "About the same" can hide a worse week behind the gain.
        XCTAssertEqual(week { $0 < 7 ? (82, 72, true) : (82, 82, false) }.facts[.sleep]?.unlike, true)
        // A change that the fixed hours show too is named, and so is any once every night was scored alike.
        XCTAssertEqual(week { $0 < 7 ? (92, 90, true) : (82, 82, false) }.facts[.sleep]?.direction, .higher)
        XCTAssertEqual(week { $0 < 7 ? (92, 82, true) : (82, 82, true) }.facts[.sleep]?.direction, .higher)
        // So is one between nights that all used the own hours, when fixed hours shrink it (97 against 100) or hide it.
        for (now, fixed, earlier) in [(97, 97, 14), (97, 97, 21), (97, 97, 27), (96, 100, 27)] {
            let f = try XCTUnwrap(week { $0 < 7 ? (now, fixed, true) : $0 < 7 + earlier ? (100, 98, true) : (100, 100, false) }.facts[.sleep])
            XCTAssertEqual(f.direction, .lower)
            XCTAssertEqual(f.difference, 100 - now)
        }
        // Codex: 14 good nights by fixed hours (94), then 2 good (100) and 12 worse ones (93) by the own hours. The usual
        // reads 94, and with one way for all nights 97 or 91. So a week of 4 good and 3 worse nights is no gain, 5 and 2
        // are 1 point more and not 4, and 1 and 6 are 3 points less and not "about the same".
        for good in 1...6 {
            let f = try XCTUnwrap(week { back in
                let isGood = back < 7 ? back < good : back >= 19, own = back < 21
                return (isGood ? (own ? 100 : 94) : 93, isGood ? 94 : 87, own)
            }.facts[.sleep])
            XCTAssertEqual([f.week, f.before], [93 + good, 94])
            XCTAssertEqual(f.direction, [2, 3].contains(good) ? .same : nil, "\(good)")
        }
        // The same 4 to 3 week once the own hours are lost isn't 3 points lower.
        let lost = week { back in
            let isGood = back < 7 ? back < 4 : back >= 19, own = 7..<21 ~= back
            return (isGood ? (own ? 100 : 94) : own ? 93 : 87, isGood ? 94 : 87, own)
        }
        XCTAssertEqual([lost.facts[.sleep]?.week, lost.facts[.sleep]?.before], [91, 94])
        XCTAssertEqual(lost.facts[.sleep]?.unlike, true)
        // Codex, round 4: one night with fixed hours left, scored 86 with full points for its timing, so it can't have been
        // more. The other 27 alone are half a point short of the 3. The same downwards, where that night can lose 10.
        for (now, few, many, last, could, direction) in [(90, 87, 88, 86, 76...86, WeekFact.Direction.higher),
                                                         (91, 94, 93, 94, 84...94, .lower)] {
            let f = try XCTUnwrap(week(could: could) { back in
                let score = back < 7 ? now : back < 20 ? few : back < 34 ? many : last
                return (score, back < 34 ? score - 2 : last, back < 34)
            }.facts[.sleep])
            XCTAssertEqual([f.week, f.before, f.difference], [now, direction == .higher ? 87 : 94, 3])
            XCTAssertEqual(f.direction, direction)
        }
        // About the same is said too when one such night can't change it, though fixed hours would make the week 4 lower.
        // With 14 of them it isn't known.
        for (left, direction) in [(1, WeekFact.Direction.same), (14, nil)] {
            let f = week { $0 < 7 ? (99, 95, true) : $0 < 35 - left ? (99, 99, true) : (99, 99, false) }.facts[.sleep]
            XCTAssertEqual(f?.direction, direction)
        }
        // The same with the fixed nights in the week itself (own hours lost again), up to a gap of 2 points at either end.
        for (left, could, direction) in [(3, 85...95, WeekFact.Direction.same), (3, 84...94, nil), (3, 86...96, nil),
                                         (7, 88...92, .same), (7, 88...93, nil), (7, 87...92, nil)] {
            let f = week(could: could) { $0 < left ? (90, 90, false) : (90, 80, true) }.facts[.sleep]
            XCTAssertEqual(f?.direction, direction, "\(left) \(could)")
        }
        // Codex, round 5: with both ends of what the fixed nights could have scored these are about the same, because the
        // limit moves too. Yet they are 4 lower (84 against 88) and 7 higher (98 against 91) with fixed hours for all
        // nights, and 3 lower and 5 higher with the person's own.
        typealias Night = (score: Int, fixed: Int, could: ClosedRange<Int>?)
        func times(_ n: Int, _ score: Int, _ fixed: Int, _ could: ClosedRange<Int>? = nil) -> [Night] {
            Array(repeating: (score, fixed, could), count: n)
        }
        var drop = times(7, 88, 84) + times(2, 95, 93)
        for score in [93, 92] + Array(85...95) + Array(85...95) { drop += times(1, score, score - 2) }
        drop += times(1, 85, 83) + times(1, 90, 90, 90...100)
        let gain = times(7, 99, 98) + times(14, 100, 97) + times(11, 85, 85, 78...88) + times(3, 86, 86, 83...93)
        for (nights, now, before) in [(drop, 88, 90), (gain, 99, 93)] {
            let f = try XCTUnwrap(review((0..<35).map { back in
                day(back) {
                    ($0.sleep, $0.sleepWithFixedHours, $0.sleepCouldBe) = (nights[back].score, nights[back].fixed, nights[back].could)
                    $0.sleepOwnHours = nights[back].could == nil
                }
            }).facts[.sleep])
            XCTAssertEqual([f.week, f.before], [now, before])
            XCTAssertTrue(f.unlike)
        }
        // The number is the one between the two averages shown. With one way for all nights it can be smaller, here 2 (99
        // against 97, or 97 against 95), but never less than half (Codex: 65, 58 and 68 minutes of deep sleep at 00:55).
        let shrunk = try XCTUnwrap(week(could: 88...99) { $0 < 7 ? (99, 97, true) : $0 < 21 ? (96, 94, true) : (96, 96, false) }.facts[.sleep])
        XCTAssertEqual([shrunk.week, shrunk.before, shrunk.difference], [99, 96, 3])
        XCTAssertEqual(shrunk.direction, .higher)
        // Rounding can make the change of hours 11 points: 84 against 74 is 4 with either way, so it isn't "10 higher".
        XCTAssertEqual(week(could: 73...84) { $0 < 7 ? (84, 73, true) : $0 < 21 ? (75, 65, true) : (73, 73, false) }.facts[.sleep]?.unlike, true)
        // With 13 such nights before, too few for an average, only the fixed hours count.
        XCTAssertEqual(week { $0 < 7 ? (97, 97, true) : $0 < 20 ? (100, 96, true) : (100, 100, false) }.facts[.sleep]?.unlike, true)
        // Most people sleep inside the fixed hours: nothing changes for them.
        XCTAssertEqual(week { (82, 82, $0 < 10) }.facts[.sleep]?.direction, .same)
    }

    /// What "Sleep times" says of a night cut to under 3 hours (`SleepTimesWording.shortNight`): its length is left out, its
    /// scores and overnight readings count, and Ask skips it. The report's side: `testDayFromMetricsKeepsOnlyValidNights`.
    func testAShortNightLosesOnlyItsLength() throws {
        let days = (0..<7).map { back in
            day(back) { d in
                let short = back == 2
                d.nightMinutes = short ? 90 : 480
                d.stageMinutes = ["light": short ? 80 : 420]
                d.sleep = 70
                d.hrvNight = short ? 88 : 40
            }
        }
        let r = review(days)
        XCTAssertEqual(r.facts[.asleep]?.weekCount, 6)
        XCTAssertEqual(r.facts[.asleep]?.week, 420)
        XCTAssertEqual(r.facts[.sleep]?.weekCount, 7)
        XCTAssertEqual(r.facts[.hrv]?.weekCount, 7)
        XCTAssertEqual(r.facts[.hrv]?.week, 47)

        let nights = days.map {
            AskNight(day: $0.iso, asleepMinutes: $0.stageMinutes["light"], inBedMinutes: $0.nightMinutes, bedtimeMinute: 1380,
                     wakeMinute: 420, restingHR: 55)
        }
        let answer = AskRaavu.facts(for: .sleep(.last7Days), nights: nights, tags: DayTagLog(), today: end, lastNightIn: true,
                                    locale: Locale(identifier: "en_GB"))
        XCTAssertTrue(answer.plain.contains("6 nights counted"), answer.plain)
        XCTAssertTrue(SleepTimesWording.shortNight.hasSuffix("Its scores and overnight readings still count elsewhere."))
    }

    func testScoreAverageRoundsHalfAwayFromZero() {
        // (70 + 72 + 73 + 75) / 4 = 72.5: half away from zero gives 73, half to even would give 72.
        let r = review(zip(0..., [70, 72, 73, 75]).map { counting(.sleep, $0.0, $0.1) })
        XCTAssertEqual(r.facts[.sleep]?.week, 73)
        XCTAssertEqual((72.5).rounded(.toNearestOrEven), 72)
    }

    func testDirectionIsDecidedOnTheShownNumbers() {
        // Week 74, 75, 74, 75: 74.5, shown 75. Before 9 at 72 and 6 at 73: 1086 / 15 = 72.4, shown 72.
        // Sample SD of the before days: sqrt((9 x 0.16 + 6 x 0.36) / 14) = 0.507; noise
        // 2 x 0.507 x sqrt(1/4 + 1/15) = 0.57, rounded up 1, so the floor 3 rules. 75 - 72 = 3 is not under 3.
        let week = zip(0..., [74, 75, 74, 75]).map { counting(.sleep, $0.0, $0.1) }
        let before = (0..<15).map { counting(.sleep, 7 + $0, $0 < 9 ? 72 : 73) }
        let f = review(week + before).facts[.sleep]!
        XCTAssertEqual(f.week, 75)
        XCTAssertEqual(f.before, 72)
        XCTAssertEqual(f.limit, 3)
        XCTAssertEqual(f.direction, .higher)
        XCTAssertEqual(f.difference, 3)
        // On the raw means it would be 74.5 - 72.4 = 2.1, under 3: "same". The shown numbers decide.
        XCTAssertLessThan(74.5 - 72.4, Double(WeekReview.scoreFloor))
    }

    func testNoiseLimitWorkedExample() {
        // Before: 14 days alternating 70 and 80, mean 75, sample SD sqrt(14 x 25 / 13) = 5.19.
        // Noise 2 x 5.19 x sqrt(1/7 + 1/14) = 4.80, rounded up 5, above the floor 3.
        let values = (0..<14).map { $0 % 2 == 0 ? 70 : 80 }
        XCTAssertEqual(WeekReview.limit(kind: .readiness, before: 75, beforeValues: values.map(Double.init),
                                        weekCount: 7), 5)
        let before = values.enumerated().map { counting(.readiness, 7 + $0.offset, $0.element) }
        let at80 = review(before + (0..<7).map { counting(.readiness, $0, 80) }).facts[.readiness]!
        XCTAssertEqual(at80.before, 75)
        XCTAssertEqual(at80.limit, 5)
        XCTAssertEqual(at80.direction, .higher)
        // 79 - 75 = 4: under 5, so "same"; the floor alone (3) would have said "higher".
        let at79 = review(before + (0..<7).map { counting(.readiness, $0, 79) }).facts[.readiness]!
        XCTAssertEqual(at79.direction, .same)
        XCTAssertGreaterThanOrEqual(at79.difference ?? 0, WeekReview.scoreFloor)
        // The design's own example: a spread of 7 with 7 days against 28 gives 2 x 7 x 0.42 = 5.9, L = 6.
        // 28 values alternating 75 +/- 6.874 have a sample SD of 7.00.
        let seven = (0..<28).map { 75 + ($0 % 2 == 0 ? 6.874 : -6.874) }
        XCTAssertEqual(WeekReview.sampleSD(seven), 7, accuracy: 0.01)
        XCTAssertEqual(WeekReview.limit(kind: .readiness, before: 75, beforeValues: seven, weekCount: 7), 6)
    }

    /// `count` synthetic 35-day Sleep series with mean 75 and spread 7, the week shifted by `shift`.
    /// Returns how many read higher, lower, and how many the floor alone would have called a change.
    private func simulate(shift: Double, count: Int = 1000) -> (higher: Int, lower: Int, floorOnly: Int) {
        var g = SplitMix64(state: 20_261_115)
        var higher = 0, lower = 0, floorOnly = 0
        for _ in 0..<count {
            let before = (7..<35).map { counting(.sleep, $0, Int((75 + 7 * g.normal()).rounded())) }
            let week = (0..<7).map { counting(.sleep, $0, Int((75 + shift + 7 * g.normal()).rounded())) }
            let f = review(week + before).facts[.sleep]!
            if f.direction == .higher { higher += 1 }
            if f.direction == .lower { lower += 1 }
            if (f.difference ?? 0) >= WeekReview.scoreFloor { floorOnly += 1 }
        }
        return (higher, lower, floorOnly)
    }

    func testNoChangeWeeksRarelyReadAsAChange() {
        let s = simulate(shift: 0)
        XCTAssertLessThanOrEqual(s.higher + s.lower, 100)
        // The test can fail: the floor alone would call far more of these weeks a change.
        XCTAssertGreaterThan(s.floorOnly, 100)
    }

    func testARealChangeIsSeen() {
        let s = simulate(shift: 12)
        XCTAssertGreaterThanOrEqual(s.higher, 900)
    }

    func testThreeDaysIsTooFewAndFourIsEnough() {
        for kind in WeekReview.Kind.allCases {
            let three = review((0..<3).map { counting(kind, $0, 60) }).facts[kind]!
            XCTAssertNil(three.week, kind.rawValue)
            XCTAssertEqual(three.weekCount, 3, kind.rawValue)
            let four = review((0..<4).map { counting(kind, $0, 60) }).facts[kind]!
            XCTAssertEqual(four.week, kind == .steps ? 100 : 60, kind.rawValue)   // 60 steps, shown to 100
            XCTAssertEqual(four.weekCount, 4, kind.rawValue)
            XCTAssertNil(four.before, kind.rawValue)
            XCTAssertNil(four.direction, kind.rawValue)
        }
    }

    func testThirteenEarlierDaysGiveNoComparisonAndFourteenDo() {
        // The before values have no spread, so each limit is its kind's floor. Steps: 60 a day is shown
        // as 100, and 10% of 100 is under the 100-step minimum.
        let floors: [WeekReview.Kind: Int] = [
            .readiness: WeekReview.scoreFloor, .sleep: WeekReview.scoreFloor, .activity: WeekReview.scoreFloor,
            .asleep: WeekReview.asleepFloor, .restingHR: WeekReview.restingHRFloor, .hrv: WeekReview.hrvFloor,
            .steps: WeekReview.stepsFloorMin,
        ]
        XCTAssertEqual(floors.values.sorted(), [2, 3, 3, 3, 3, 20, 100])
        for kind in WeekReview.Kind.allCases {
            let week = (0..<7).map { counting(kind, $0, 60) }
            let thirteen = review(week + (7..<20).map { counting(kind, $0, 60) }).facts[kind]!
            XCTAssertNil(thirteen.before, kind.rawValue)
            XCTAssertEqual(thirteen.beforeCount, 13, kind.rawValue)
            XCTAssertNil(thirteen.direction, kind.rawValue)
            XCTAssertNil(thirteen.limit, kind.rawValue)
            let fourteen = review(week + (7..<21).map { counting(kind, $0, 60) }).facts[kind]!
            XCTAssertNotNil(fourteen.before, kind.rawValue)
            XCTAssertEqual(fourteen.beforeCount, 14, kind.rawValue)
            XCTAssertEqual(fourteen.direction, .same, kind.rawValue)
            XCTAssertEqual(fourteen.difference, 0, kind.rawValue)
            XCTAssertEqual(fourteen.limit, floors[kind], kind.rawValue)
        }
    }

    func testCalibratingReadinessIsLeftOutAndCounted() {
        // Week: 5 days at 80 and 2 calibrating days at 50. Before: 14 days at 70 and 5 calibrating at 20.
        // Counted with them, the week would be (400 + 100) / 7 = 71 and before (980 + 100) / 19 = 57.
        let week = (0..<5).map { counting(.readiness, $0, 80) }
            + (5..<7).map { b in day(b) { $0.readiness = 50; $0.readinessCalibrating = true } }
        let before = (7..<21).map { counting(.readiness, $0, 70) }
            + (21..<26).map { b in day(b) { $0.readiness = 20; $0.readinessCalibrating = true } }
        let r = review(week + before)
        let f = r.facts[.readiness]!
        XCTAssertEqual(f.week, 80)
        XCTAssertEqual(f.weekCount, 5)
        XCTAssertEqual(f.before, 70)
        XCTAssertEqual(f.beforeCount, 14)
        XCTAssertEqual(r.readinessLeftOut, 2)   // the week's only
        // The counting days are all 80; with the calibrating 50s, there would be a highest and a lowest.
        XCTAssertNil(r.highestReadiness)
        XCTAssertNil(r.lowestReadiness)
        XCTAssertEqual(WeekReviewWording.mainRows(r)[0].caption,
                       "10 points higher than the 4 weeks before (70). 2 days left out while Readiness was "
                       + "still calibrating or learning your usual range.")
    }

    func testLearningReadinessIsLeftOutInBothWindows() {
        let before = (7..<35).map { b in day(b) { $0.readiness = 85; $0.readinessLearning = true } }
        let week = (0..<7).map { counting(.readiness, $0, 92) }
        let r = review(week + before)
        let f = r.facts[.readiness]!
        XCTAssertEqual(f.week, 92)
        XCTAssertNil(f.before)
        XCTAssertEqual(f.beforeCount, 0)
        XCTAssertNil(f.direction)
        XCTAssertEqual(r.readinessLeftOut, 0)
        let row = WeekReviewWording.mainRows(r)[0]
        XCTAssertEqual(row.value, "92")
        XCTAssertEqual(row.caption, "Not enough to compare with: 0 of the 14 days needed in the 4 weeks before. "
                       + "Calibrating and learning days do not count.")
        let headline = WeekReviewWording.headline(r)
        XCTAssertFalse(headline.contains("Readiness"), headline)
        // Counted, the learning days would have given 85 before and "7 points higher".
        XCTAssertEqual(headline,
                       "Not enough days in the 4 weeks before to compare with. Each number is last week's average.")
    }

    func testAMissingRangeStillCounts() {
        // readinessLearning false, which is what the app's mapping will give when both ranges are
        // missing, so the day counts.
        let r = review((0..<4).map { b in day(b) { $0.readiness = 66; $0.readinessLearning = false } })
        XCTAssertEqual(r.facts[.readiness]?.week, 66)
        XCTAssertEqual(r.readinessLeftOut, 0)
    }

    func testReadinessLearningCaptionWhenTooFew() {
        let r = review((0..<3).map { counting(.readiness, $0, 80) }
                       + (3..<7).map { b in day(b) { $0.readiness = 85; $0.readinessLearning = true } })
        XCTAssertEqual(r.readinessLeftOut, 4)
        let row = WeekReviewWording.mainRows(r)[0]
        XCTAssertEqual(row.value, "–")
        XCTAssertEqual(row.caption, "Readiness was still calibrating or learning your usual range on 4 of 7 days with a score, "
                       + "so it has no weekly average yet.")
        // 3 counting days are too few; with the learning 85s, there would be a highest and a lowest.
        XCTAssertNil(r.highestReadiness)
        XCTAssertNil(r.lowestReadiness)
    }

    /// Every mix of days that count, days with a score while Readiness was calibrating or learning, and days without one
    /// (every second of those was learning as well, which says nothing about a score that isn't there):
    /// learning is named only when it is why there is no value, so when those days would have made up the 4.
    func testLearningIsTheReasonOnlyWhenThoseDaysWouldHaveBeenEnough() {
        for counted in 0...7 {
            for learning in 0...(7 - counted) {
                let r = review((0..<7).map { b in
                    day(b) {
                        if b < counted + learning { $0.readiness = 80 } else { $0.readinessLearning = b % 2 == 0 }
                        if b >= counted && b < counted + learning {
                            if b % 2 == 0 { $0.readinessLearning = true } else { $0.readinessCalibrating = true }
                        }
                    }
                })
                let row = WeekReviewWording.mainRows(r)[0], mix = "\(counted) counted, \(learning) learning"
                let scored = counted + learning
                if counted >= 4 {
                    XCTAssertNil(row.missing, mix)
                } else if scored >= 4 {
                    XCTAssertEqual(row.missing, "still learning your usual on \(learning) of \(scored) days with a score", mix)
                    XCTAssertEqual(row.caption, "Readiness was still calibrating or learning your usual range on \(learning) of "
                                   + "\(scored) days with a score, so it has no weekly average yet.", mix)
                } else {
                    XCTAssertEqual(row.missing, "\(scored) of the 4 needed days with a score", mix)
                    XCTAssertEqual(row.caption, "Only \(scored) of 7 days with a score last week. An average needs 4.", mix)
                }
            }
        }
    }

    func testOnlyLeftOutDaysWithAScoreAreCounted() {
        // 4 counting days, a calibrating day with a score, a calibrating day and a learning day without one.
        let r = review((0..<4).map { counting(.readiness, $0, 70) }
                       + [day(4) { $0.readiness = 50; $0.readinessCalibrating = true },
                          day(5) { $0.readinessCalibrating = true },
                          day(6) { $0.readinessLearning = true }])
        XCTAssertEqual(r.facts[.readiness]?.weekCount, 4)
        XCTAssertEqual(r.readinessLeftOut, 1)
    }

    func testLeftOutCaptionCountsTheLeftOutDays() {
        // 2 counting days, 2 learning days with a score, 3 days with data and no score: 2 left out,
        // not the 5 days that did not count.
        let r = review((0..<2).map { counting(.readiness, $0, 80) }
                       + (2..<4).map { b in day(b) { $0.readiness = 85; $0.readinessLearning = true } }
                       + (4..<7).map { day($0) })
        XCTAssertEqual(r.readinessLeftOut, 2)
        XCTAssertEqual(WeekReviewWording.mainRows(r)[0].caption,
                       "Readiness was still calibrating or learning your usual range on 2 of 4 days with a score, "
                       + "so it has no weekly average yet.")
    }

    func testZeroStepsMeansNotWornForStepsAndActivity() {
        // 4 worn days (6,000 steps, Activity 70) and 3 days with 0 steps (Activity 20). Counted, the 0 days
        // would give 24,000 / 7 = 3,429 steps (3,400) and Activity 340 / 7 = 49.
        let r = review((0..<4).map { b in day(b) { $0.steps = 6000; $0.activity = 70 } }
                       + (4..<7).map { b in day(b) { $0.steps = 0; $0.activity = 20 } })
        XCTAssertEqual(r.facts[.steps]?.week, 6000)
        XCTAssertEqual(r.facts[.steps]?.weekCount, 4)
        XCTAssertEqual(r.facts[.activity]?.week, 70)
        XCTAssertEqual(r.facts[.activity]?.weekCount, 4)
    }

    func testActivityCaptionNamesDaysWithStepsAndAScore() {
        // An Activity score on all 7 days, 0 steps on 4 of them: 3 count.
        let r = review((0..<3).map { b in day(b) { $0.steps = 6000; $0.activity = 70 } }
                       + (3..<7).map { b in day(b) { $0.steps = 0; $0.activity = 20 } })
        XCTAssertEqual(r.facts[.activity]?.weekCount, 3)
        let row = WeekReviewWording.mainRows(r)[2]
        XCTAssertEqual(row.id, "activity")
        XCTAssertEqual(row.value, "–")
        XCTAssertEqual(row.caption, "Only 3 of 7 days with steps and a score last week. An average needs 4.")
    }

    func testNightLengthLimitsAreInclusive() {
        let lengths = [179, 180, 960, 961, 400, 400, 400]
        let r = review(lengths.enumerated().map { e in
            day(e.offset) { $0.nightMinutes = e.element; $0.stageMinutes = ["light": 100]
                $0.nightStartMinute = 1380; $0.nightEndMinute = 420 }
        })
        XCTAssertEqual(r.facts[.asleep]?.weekCount, 5)   // 180, 960 and the three 400s
        XCTAssertEqual(r.facts[.asleep]?.week, 100)
        for (m, valid) in [(179, false), (180, true), (960, true), (961, false)] {
            XCTAssertEqual(WeekReview.isValidNight(WeekDay(iso: end, hasData: true, nightMinutes: m)), valid, "\(m)")
        }
        XCTAssertEqual(r.bedtimeMinute, 1380)   // 5 valid nights for the usual bedtime too
    }

    func testTimeAsleepCountsOnlyLightDeepAndRem() {
        // 200 + 80 + 100 = 380 a night; awake 40 and an unknown code (30) are not asleep. A fifth valid
        // night with only awake minutes has 0 asleep and does not count (with it: 1,520 / 5 = 304).
        let stages = ["light": 200, "deep": 80, "rem": 100, "awake": 40, "0x06": 30]
        let r = review((0..<4).map { b in day(b) { $0.nightMinutes = 450; $0.stageMinutes = stages } }
                       + [day(4) { $0.nightMinutes = 450; $0.stageMinutes = ["awake": 60] }])
        XCTAssertEqual(r.facts[.asleep]?.week, 380)
        XCTAssertEqual(r.facts[.asleep]?.weekCount, 4)
    }

    func testZeroRestingHeartRateOrHrvIsMissing() {
        // Counted, the 0s would give 200 / 7 = 29 and 160 / 7 = 23.
        let r = review((0..<4).map { b in day(b) { $0.restingHR = 50; $0.hrvNight = 40 } }
                       + (4..<7).map { b in day(b) { $0.restingHR = 0; $0.hrvNight = 0 } })
        XCTAssertEqual(r.facts[.restingHR]?.week, 50)
        XCTAssertEqual(r.facts[.restingHR]?.weekCount, 4)
        XCTAssertEqual(r.facts[.hrv]?.week, 40)
        XCTAssertEqual(r.facts[.hrv]?.weekCount, 4)
    }

    func testHrvIsThePlainMean() {
        // (30 + 60 + 30 + 60) / 4 = 45; a mean on a log scale would give sqrt(30 x 60) = 42.4.
        let r = review(zip(0..., [30, 60, 30, 60]).map { counting(.hrv, $0.0, $0.1) })
        XCTAssertEqual(r.facts[.hrv]?.week, 45)
    }

    func testStepsAreComparedAfterRounding() {
        // Week 8,249 a day (shown 8,200), before 7,451 (shown 7,500), no spread: noise 0, limit 10% of
        // 7,500 = 750. 8,200 - 7,500 = 700 is under 750: "same". On the raw values, 798 would be "more".
        let r = review((0..<7).map { counting(.steps, $0, 8249) } + (7..<35).map { counting(.steps, $0, 7451) })
        let f = r.facts[.steps]!
        XCTAssertEqual(f.week, 8200)
        XCTAssertEqual(f.before, 7500)
        XCTAssertEqual(f.limit, 750)
        XCTAssertEqual(f.difference, 700)
        XCTAssertEqual(f.direction, .same)
        XCTAssertGreaterThanOrEqual(8249 - 7451, 750)
    }

    func testStepsLimitIsAtLeastOneHundred() {
        // Before 600 a day: 10% is 60, so the limit is 100.
        let before = (7..<35).map { counting(.steps, $0, 600) }
        let more = review((0..<7).map { counting(.steps, $0, 700) } + before).facts[.steps]!
        XCTAssertEqual(more.limit, 100)
        XCTAssertEqual(more.direction, .higher)
        XCTAssertEqual(more.difference, 100)
        let same = review((0..<7).map { counting(.steps, $0, 600) } + before).facts[.steps]!
        XCTAssertEqual(same.direction, .same)
        XCTAssertEqual(WeekReview.limit(kind: .steps, before: 2000, beforeValues: [2000, 2000], weekCount: 7), 200)
    }

    func testStepsNoiseRoundsUpToHundreds() {
        // 14 days alternating 3,000 +/- 533: sample SD 533 x sqrt(14 / 13) = 553.1; noise
        // 2 x 553.1 x sqrt(1/7 + 1/14) = 512.1. Up to the next 100: 600 (10% of 3,000 is only 300).
        // Plain rounding up would give 513, to the nearest 100 500.
        let values = (0..<14).map { 3000.0 + ($0 % 2 == 0 ? 533 : -533) }
        let noise = 2 * WeekReview.sampleSD(values) * (1.0 / 7 + 1.0 / 14).squareRoot()
        XCTAssertEqual(noise, 512.09, accuracy: 0.01)
        XCTAssertEqual(WeekReview.limit(kind: .steps, before: 3000, beforeValues: values, weekCount: 7), 600)
    }

    func testRegularityComesFromTheBalanceAndHasNoComparison() {
        let r = review((0..<7).map { counting(.sleep, $0, 80) }, regularity: 88, nights: 6)
        XCTAssertEqual(r.regularity, 88)
        XCTAssertEqual(r.regularityNights, 6)
        XCTAssertEqual(WeekReview.Kind.allCases.count, 7)   // no regularity fact, so no comparison
        let row = WeekReviewWording.moreRows(r)[1]
        XCTAssertEqual(row.id, "regularity")
        XCTAssertEqual(row.value, "88 · Steady")
        XCTAssertFalse(row.caption.contains("4 weeks before"))
        let few = WeekReviewWording.moreRows(review([], regularity: nil, nights: 3))[1]
        XCTAssertEqual(few.value, "–")
        XCTAssertEqual(few.caption, "Only 3 of 7 nights last week. Regularity needs 4.")
    }

    func testBedtimeMedianAcrossMidnight() {
        // Bedtimes 23:50, 00:10, 23:30, 00:20 are 710, 730, 690, 740 minutes after 12:00: the lower middle
        // of 690, 710, 730, 740 is 710, 23:50. Wake times 06:50, 07:10, 07:00, 07:20 from 18:00 give 07:00.
        // A plain median of the clock minutes (10, 20, 1410, 1430) would give 00:20.
        let starts = [23 * 60 + 50, 10, 23 * 60 + 30, 20], ends = [410, 430, 420, 440]
        let nights = (0..<4).map { i in
            day(i) { $0.nightMinutes = 420; $0.nightStartMinute = starts[i]; $0.nightEndMinute = ends[i] }
        }
        let r = review(nights)
        XCTAssertEqual(r.bedtimeMinute, 23 * 60 + 50)
        XCTAssertEqual(r.wakeTimeMinute, 7 * 60)
        XCTAssertEqual(WeekReviewWording.moreRows(review(nights, regularity: 90, nights: 4))[1].caption,
                       "Bedtime around 23:50, wake time around 07:00.")
        XCTAssertNil(review(Array(nights.prefix(3))).bedtimeMinute)
    }

    func testUsualTimesNeedFourValidNights() {
        // 3 nights of 7 hours and one of 179 minutes, too short to be valid.
        let r = review([420, 420, 420, 179].enumerated().map { e in
            day(e.offset) { $0.nightMinutes = e.element; $0.nightStartMinute = 1380; $0.nightEndMinute = 420 }
        })
        XCTAssertNil(r.bedtimeMinute)
        XCTAssertNil(r.wakeTimeMinute)
    }

    /// The usual bedtime and wake time of 4 valid nights with these start and end minutes.
    private func usual(starts: [Int], ends: [Int]) -> (bed: Int?, wake: Int?) {
        let r = review((0..<4).map { i in
            day(i) { $0.nightMinutes = 420; $0.nightStartMinute = starts[i]; $0.nightEndMinute = ends[i] }
        })
        return (r.bedtimeMinute, r.wakeTimeMinute)
    }

    func testWakeTimesAreCountedFrom18() {
        // Ends 11:30, 11:50, 12:10, 12:30 are 1050, 1070, 1090, 1110 minutes after 18:00: the lower middle
        // is 1070, 11:50. Counted from 12:00 they would be 1410, 1430, 10, 30, whose lower middle 30 is 12:30.
        XCTAssertEqual(usual(starts: [1380, 1380, 1380, 1380], ends: [690, 710, 730, 750]).wake, 710)
        // Ends 23:40, 23:50, 00:10, 00:20 are 340, 350, 370, 380 after 18:00: 350, 23:50. Counted from
        // 00:00 the lower middle of 10, 20, 1420, 1430 would be 20, 00:20.
        XCTAssertEqual(usual(starts: [1380, 1380, 1380, 1380], ends: [1420, 1430, 10, 20]).wake, 1430)
    }

    func testBedtimesAreCountedFrom12() {
        // Starts 17:30, 17:50, 18:10, 18:30 are 330, 350, 370, 390 minutes after 12:00: 350, 17:50.
        // Counted from 18:00 they would be 1410, 1430, 10, 30, whose lower middle 30 is 18:30.
        XCTAssertEqual(usual(starts: [1050, 1070, 1090, 1110], ends: [420, 420, 420, 420]).bed, 1070)
    }

    func testHighestAndLowestReadinessTiesTakeTheEarlierDay() {
        // Mon 80, Tue 88, Wed 70, Thu 88, Fri 70, Sat 75, Sun 80: highest Tue 10 Nov, lowest Wed 11 Nov.
        let values = [80, 88, 70, 88, 70, 75, 80]
        let days = values.enumerated().map { counting(.readiness, 6 - $0.offset, $0.element) }
        for list in [days, days.reversed()] {
            let r = review(list)
            XCTAssertEqual(r.highestReadiness, WeekExtreme(iso: "2026-11-10", value: 88))
            XCTAssertEqual(r.lowestReadiness, WeekExtreme(iso: "2026-11-11", value: 70))
        }
    }

    func testHighestAndLowestAtExactlyFourDays() {
        // Mon 60, Tue 70, Wed 80, Thu 75.
        let r = review(zip([6, 5, 4, 3], [60, 70, 80, 75]).map { counting(.readiness, $0.0, $0.1) })
        XCTAssertEqual(r.highestReadiness, WeekExtreme(iso: "2026-11-11", value: 80))
        XCTAssertEqual(r.lowestReadiness, WeekExtreme(iso: "2026-11-09", value: 60))
    }

    func testHighestAndLowestIgnoreCalibratingAndLearningDays() {
        // Mon to Fri count: 80, 88, 70, 75, 80. Saturday 99 while calibrating, Sunday 40 while learning.
        let r = review(zip([6, 5, 4, 3, 2], [80, 88, 70, 75, 80]).map { counting(.readiness, $0.0, $0.1) }
                       + [day(1) { $0.readiness = 99; $0.readinessCalibrating = true },
                          day(0) { $0.readiness = 40; $0.readinessLearning = true }])
        XCTAssertEqual(r.highestReadiness, WeekExtreme(iso: "2026-11-10", value: 88))
        XCTAssertEqual(r.lowestReadiness, WeekExtreme(iso: "2026-11-11", value: 70))
    }

    func testAllEqualReadinessGivesNoExtremes() {
        let r = review((0..<7).map { counting(.readiness, $0, 80) })
        XCTAssertNil(r.highestReadiness)
        XCTAssertNil(r.lowestReadiness)
        XCTAssertFalse(WeekReviewWording.moreRows(r).contains { $0.id == "extremes" })
        // Three different days are too few.
        let three = review(zip(0..., [60, 70, 80]).map { counting(.readiness, $0.0, $0.1) })
        XCTAssertNil(three.highestReadiness)
    }

    func testGoalDaysCountTenThousandOrMore() {
        let r = review(zip(0..., [9999, 10_000, 12_000, 5000]).map { counting(.steps, $0.0, $0.1) })
        XCTAssertEqual(r.goalDays, 2)
        XCTAssertNil(review((0..<3).map { counting(.steps, $0, 12_000) }).goalDays)   // no week value
    }

    func testFewerThanFourDaysWithDataIsNotEnough() {
        let three = review((0..<3).map { day($0) } + (7..<35).map { day($0) })
        XCTAssertEqual(three.daysWithData, 3)
        XCTAssertFalse(three.enoughDays)
        let four = review((0..<4).map { day($0) })
        XCTAssertEqual(four.daysWithData, 4)
        XCTAssertTrue(four.enoughDays)
        // A day listed without data does not count.
        XCTAssertEqual(review((0..<7).map { WeekDay(iso: iso($0), hasData: false) }).daysWithData, 0)
    }

    func testDaysOutsideTheWindowAndTodayAreIgnored() {
        let base = (0..<35).map { counting(.sleep, $0, 70) }
        let huge: (inout WeekDay) -> Void = {
            $0.sleep = 100; $0.readiness = 100; $0.activity = 100; $0.steps = 90_000; $0.restingHR = 200
            $0.hrvNight = 300; $0.nightMinutes = 900; $0.stageMinutes = ["light": 800]
            $0.nightStartMinute = 600; $0.nightEndMinute = 300
        }
        let outside = [day(-1, huge), day(-2, huge), day(35, huge), day(60, huge)]   // 16, 17 Nov; 11 Oct; ...
        XCTAssertEqual(iso(-1), "2026-11-16")
        XCTAssertEqual(review(base + outside), review(base))
    }

    func testMissingDaysInTheListHaveNoData() {
        let some = [0, 2, 3, 5, 9, 20, 33].map { counting(.sleep, $0, 70 + $0) }
        let filled = (0..<35).map { b in some.first { $0.iso == iso(b) } ?? WeekDay(iso: iso(b), hasData: false) }
        XCTAssertEqual(review(some), review(filled))
    }

    func testComputeDoesNotDependOnDayOrder() {
        var g = SplitMix64(state: 7)
        let days = (0..<35).map { b in
            day(b) {
                $0.sleep = g.int(50...95); $0.readiness = g.int(50...95); $0.steps = g.int(0...15_000)
                $0.activity = g.int(40...100); $0.restingHR = Double(g.int(45...65)); $0.hrvNight = Double(g.int(20...80))
                $0.nightMinutes = g.int(170...970); $0.stageMinutes = ["light": g.int(0...300), "deep": g.int(0...120)]
                $0.nightStartMinute = g.int(0...1439); $0.nightEndMinute = g.int(0...1439)
                $0.readinessLearning = g.int(0...4) == 0
            }
        }
        var shuffled = days
        for i in stride(from: shuffled.count - 1, to: 0, by: -1) { shuffled.swapAt(i, g.int(0...i)) }
        let r = review(days, regularity: 77, nights: 6)
        XCTAssertEqual(review(shuffled, regularity: 77, nights: 6), r)
        XCTAssertEqual(review(days.reversed(), regularity: 77, nights: 6), r)
    }

    func testAbsurdValuesDoNotCrash() {
        // A value past 1e15 is held to 1e15; a sum that overflows to infinity gives 0.
        let big = review((0..<4).map { b in
            day(b) { $0.restingHR = 1e19; $0.hrvNight = Double.greatestFiniteMagnitude }
        } + (7..<21).map { b in day(b) { $0.restingHR = 1e19 } })
        XCTAssertEqual(big.facts[.restingHR]?.week, 1_000_000_000_000_000)
        XCTAssertEqual(big.facts[.restingHR]?.before, 1_000_000_000_000_000)
        XCTAssertEqual(big.facts[.hrv]?.week, 0)
        // Two nights of 1e308 among the week's 4: their sum is infinite. Before, one 1e308 night among
        // 1e19s gives a finite mean but an infinite spread, so the noise allowance is 0 and the floor rules.
        let inf = review([1e19, 1e19, 1e308, 1e308].enumerated().map { e in day(e.offset) { $0.restingHR = e.element } }
                         + (7..<21).map { b in day(b) { $0.restingHR = b == 7 ? 1e308 : 1e19 } })
        let f = inf.facts[.restingHR]!
        XCTAssertEqual(f.week, 0)
        XCTAssertEqual(f.before, 1_000_000_000_000_000)
        XCTAssertEqual(f.limit, WeekReview.restingHRFloor)
        XCTAssertEqual(WeekReview.wholeNumber(.nan), 0)
        XCTAssertEqual(WeekReview.wholeNumber(-.infinity), 0)
        XCTAssertEqual(WeekReview.wholeNumber(-1e19), -1_000_000_000_000_000)
        // Readiness Int.max on Mon 9, Wed 11 and Thu 12 Nov and Int.min on Tue 10 Nov: 4 counting days,
        // held to plus or minus 1e15. Double(Int.max) is 2^63, one past Int.max, so a plain Int() would trap.
        // The highest is a tie of three, so it goes to the earliest, Monday.
        let extremes = review(zip([6, 5, 4, 3], [Int.max, Int.min, Int.max, Int.max]).map {
            counting(.readiness, $0.0, $0.1)
        })
        XCTAssertEqual(extremes.highestReadiness, WeekExtreme(iso: "2026-11-09", value: 1_000_000_000_000_000))
        XCTAssertEqual(extremes.lowestReadiness, WeekExtreme(iso: "2026-11-10", value: -1_000_000_000_000_000))
    }

    func testHeadlineWhenNoScoreRowHasAWeekValue() {
        // 3 days of each score in the week, 28 days of each before: every score row has a value before,
        // none in the week. "Not enough days in the 4 weeks before" would be false here.
        let scores: (inout WeekDay) -> Void = { $0.readiness = 70; $0.sleep = 70; $0.activity = 70; $0.steps = 5000 }
        let r = review((0..<3).map { day($0, scores) } + (7..<35).map { day($0, scores) })
        for kind in [WeekReview.Kind.readiness, .sleep, .activity] {
            XCTAssertNil(r.facts[kind]?.week, kind.rawValue)
            XCTAssertEqual(r.facts[kind]?.before, 70, kind.rawValue)
        }
        XCTAssertEqual(WeekReviewWording.headline(r),
                       "Readiness, Sleep and Activity each had too few days last week for an average.")
    }
}

final class WeekSettledTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func settled(full: String? = nil, read: String? = nil, stored: String? = nil,
                         weekEnd: String = "2026-11-15", zone: String = "America/Chicago") -> Bool {
        // Chicago is UTC-6 in November.
        WeekReview.isSettled(weekEnd: weekEnd, lastFullSync: full.map(date), yesterdaysStepsReadAt: read.map(date),
                             settledWeekEnd: stored, calendar: calendar(zone))
    }

    func testAFullPullAfterTheWeekSettlesIt() {
        XCTAssertTrue(settled(full: "2026-11-16T13:40:00Z"))    // Monday 07:40
        XCTAssertFalse(settled(full: "2026-11-16T03:30:00Z"))   // Sunday 21:30
        XCTAssertTrue(settled(full: "2026-11-16T06:00:00Z"))    // Monday 00:00
        XCTAssertFalse(settled(full: "2026-11-16T05:59:00Z"))   // Sunday 23:59
        XCTAssertTrue(settled(full: "2026-11-18T13:40:00Z"))    // Wednesday, still after the week
        XCTAssertFalse(settled())
    }

    func testYesterdaysStepsReadOnMondaySettleIt() {
        XCTAssertTrue(settled(read: "2026-11-16T06:30:00Z"))    // Monday 00:30
        XCTAssertFalse(settled(read: nil))
        XCTAssertFalse(settled(read: "2026-11-16T05:30:00Z"))   // Sunday 23:30: Saturday's steps
        XCTAssertFalse(settled(read: "2026-11-17T06:30:00Z"))   // Tuesday 00:30: Monday's steps
        XCTAssertTrue(settled(read: "2026-11-16T06:00:00Z"))    // Monday 00:00 exactly
        XCTAssertFalse(settled(read: "2026-11-17T06:00:00Z"))   // Tuesday 00:00 exactly
    }

    func testSettledWithABuddhistCalendar() {
        // The phone's calendar setting changes nothing: only its time zone is used.
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "America/Chicago")!
        func check(full: String? = nil, read: String? = nil) -> Bool {
            WeekReview.isSettled(weekEnd: "2026-11-15", lastFullSync: full.map(date),
                                 yesterdaysStepsReadAt: read.map(date), settledWeekEnd: nil, calendar: buddhist)
        }
        XCTAssertFalse(check(full: "2026-11-16T05:59:00Z"))   // Sunday 23:59
        XCTAssertTrue(check(full: "2026-11-16T06:00:00Z"))    // Monday 00:00
        XCTAssertTrue(check(read: "2026-11-16T06:30:00Z"))    // Monday 00:30
        XCTAssertFalse(check(read: "2026-11-17T06:30:00Z"))   // Tuesday 00:30
    }

    func testSettledStaysSettledOnceStored() {
        // Tuesday: a partial sync read Monday's steps, the last full pull was the week before.
        let full = "2026-11-10T13:40:00Z", read = "2026-11-17T13:40:00Z"
        XCTAssertTrue(settled(full: full, read: read, stored: "2026-11-15"))
        XCTAssertFalse(settled(full: full, read: read))   // without the stored week end it would fall back
        XCTAssertTrue(settled(stored: "2026-11-22"))
    }

    func testAnOlderStoredWeekDoesNotSettleANewerOne() {
        XCTAssertFalse(settled(stored: "2026-11-08"))
        XCTAssertFalse(settled(stored: "not a day"))
        XCTAssertFalse(settled(full: "2026-11-16T13:40:00Z", weekEnd: "not a day"))
    }

    func testSettledInADaylightSavingWeek() {
        // New York: clocks went back on Sunday 1 Nov 2026, so Monday 00:00 is 05:00 UTC (EST), not 04:00.
        let ny = "America/New_York"
        XCTAssertTrue(settled(full: "2026-11-02T05:05:00Z", weekEnd: "2026-11-01", zone: ny))    // Mon 00:05
        XCTAssertTrue(settled(read: "2026-11-02T05:05:00Z", weekEnd: "2026-11-01", zone: ny))
        XCTAssertFalse(settled(full: "2026-11-02T04:55:00Z", weekEnd: "2026-11-01", zone: ny))   // Sun 23:55
        XCTAssertFalse(settled(read: "2026-11-03T05:05:00Z", weekEnd: "2026-11-01", zone: ny))   // Tue 00:05
    }
}

final class WeekReviewWordingTests: XCTestCase {
    let gb = Locale(identifier: "en_GB")

    private func fact(_ w: Int?, _ b: Int? = nil, _ dir: WeekFact.Direction? = nil, _ diff: Int? = nil,
                      weekCount: Int = 7, beforeCount: Int = 28) -> WeekFact {
        WeekFact(week: w, weekCount: weekCount, before: b, beforeCount: beforeCount, limit: dir == nil ? nil : 3,
                 direction: dir, difference: diff)
    }

    private func blank(_ facts: [WeekReview.Kind: WeekFact] = [:]) -> WeekReview {
        var all: [WeekReview.Kind: WeekFact] = [:]
        for k in WeekReview.Kind.allCases { all[k] = facts[k] ?? fact(nil, weekCount: 0, beforeCount: 0) }
        return WeekReview(weekStart: "2026-11-09", weekEnd: "2026-11-15", daysWithData: 7, facts: all,
                          readinessLeftOut: 0, regularity: nil, regularityNights: 0, bedtimeMinute: nil,
                          wakeTimeMinute: nil, goalDays: nil, highestReadiness: nil, lowestReadiness: nil)
    }

    private func row(_ r: WeekReview, _ id: String) -> WeekReviewWording.Row {
        (WeekReviewWording.mainRows(r, locale: gb) + WeekReviewWording.moreRows(r, locale: gb)).first { $0.id == id }!
    }

    func testEveryRowTemplate() {
        // The three score rows share their sentences.
        let scoreRows: [(WeekReview.Kind, String, String, String)] = [
            (.readiness, "Readiness", "days with a score",
             "Not enough to compare with: 9 of the 14 days needed in the 4 weeks before. "
                + "Calibrating and learning days do not count."),
            (.sleep, "Sleep", "days with a score",
             "Not enough to compare with: 9 of the 14 days with a score needed in the 4 weeks before."),
            (.activity, "Activity", "days with steps and a score",
             "Not enough to compare with: 9 of the 14 days with steps and a score needed in the 4 weeks before."),
        ]
        for (kind, title, nouns, notBefore) in scoreRows {
            let id = kind.rawValue
            let up = row(blank([kind: fact(78, 71, .higher, 7)]), id)
            XCTAssertEqual(up.title, title)
            XCTAssertEqual(up.value, "78")
            XCTAssertEqual(up.caption, "7 points higher than the 4 weeks before (71).")
            XCTAssertEqual(row(blank([kind: fact(64, 71, .lower, 7)]), id).caption,
                           "7 points lower than the 4 weeks before (71).")
            XCTAssertEqual(row(blank([kind: fact(73, 71, .same, 2)]), id).caption,
                           "About the same as the 4 weeks before (71).")
            let few = row(blank([kind: fact(nil, weekCount: 2)]), id)
            XCTAssertEqual(few.value, "–")
            XCTAssertEqual(few.caption, "Only 2 of 7 \(nouns) last week. An average needs 4.")
            XCTAssertEqual(row(blank([kind: fact(78, nil, beforeCount: 9)]), id).caption, notBefore)
        }

        let estimate = " From the ring's sleep stages, an estimate."
        let up = row(blank([.asleep: fact(425, 400, .higher, 25)]), "asleep")
        XCTAssertEqual(up.title, "Time asleep")
        XCTAssertEqual(up.value, gapped("7 h 05 m"))
        XCTAssertEqual(up.caption, "\(gapped("25 m")) more a night than the 4 weeks before (\(gapped("6 h 40 m")))." + estimate)
        XCTAssertEqual(row(blank([.asleep: fact(370, 400, .lower, 30)]), "asleep").caption,
                       "\(gapped("30 m")) less a night than the 4 weeks before (\(gapped("6 h 40 m")))." + estimate)
        XCTAssertEqual(row(blank([.asleep: fact(410, 400, .same, 10)]), "asleep").caption,
                       "About the same as the 4 weeks before (\(gapped("6 h 40 m")))." + estimate)
        XCTAssertEqual(row(blank([.asleep: fact(nil, weekCount: 3)]), "asleep").caption,
                       "Only 3 of 7 nights last week. An average needs 4.")
        XCTAssertEqual(row(blank([.asleep: fact(425, nil, beforeCount: 10)]), "asleep").caption,
                       "Not enough to compare with: 10 of the 14 nights needed in the 4 weeks before." + estimate)

        for (kind, unit, title) in [(WeekReview.Kind.restingHR, "bpm", "Resting heart rate"), (.hrv, "ms", "HRV")] {
            let id = kind.rawValue
            let r = row(blank([kind: fact(54, 51, .higher, 3)]), id)
            XCTAssertEqual(r.title, title)
            XCTAssertEqual(r.value, "54 \(unit)")
            XCTAssertEqual(r.caption, "3 \(unit) higher than the 4 weeks before (51 \(unit)).")
            XCTAssertEqual(row(blank([kind: fact(48, 51, .lower, 3)]), id).caption,
                           "3 \(unit) lower than the 4 weeks before (51 \(unit)).")
            XCTAssertEqual(row(blank([kind: fact(52, 51, .same, 1)]), id).caption,
                           "About the same as the 4 weeks before (51 \(unit)).")
            XCTAssertEqual(row(blank([kind: fact(nil, weekCount: 1)]), id).caption,
                           "Only 1 of 7 nights with a reading last week. An average needs 4.")
            XCTAssertEqual(row(blank([kind: fact(54, nil, beforeCount: 13)]), id).caption,
                           "Not enough to compare with: 13 of the 14 nights with a reading needed in the 4 weeks before.")
        }

        var steps = blank([.steps: fact(8400, 7200, .higher, 1200, weekCount: 6)])
        steps.goalDays = 3
        XCTAssertEqual(row(steps, "steps").value, "8,400")
        XCTAssertEqual(row(steps, "steps").caption,
                       "1,200 more a day than the 4 weeks before (7,200). 10,000 steps on 3 of 6 days.")
        steps.facts[.steps] = fact(6000, 7200, .lower, 1200, weekCount: 6)
        XCTAssertEqual(row(steps, "steps").caption,
                       "1,200 fewer a day than the 4 weeks before (7,200). 10,000 steps on 3 of 6 days.")
        steps.facts[.steps] = fact(7400, 7200, .same, 200, weekCount: 6)
        XCTAssertEqual(row(steps, "steps").caption,
                       "About the same as the 4 weeks before (7,200). 10,000 steps on 3 of 6 days.")
        steps.facts[.steps] = fact(7400, nil, weekCount: 6, beforeCount: 5)
        XCTAssertEqual(row(steps, "steps").caption,
                       "Not enough to compare with: 5 of the 14 days with steps needed in the 4 weeks before. "
                       + "10,000 steps on 3 of 6 days.")
        XCTAssertEqual(row(blank([.steps: fact(nil, weekCount: 2)]), "steps").caption,
                       "Only 2 of 7 days with steps last week. An average needs 4.")

        var reg = blank()
        reg.regularity = 82
        reg.regularityNights = 6
        reg.bedtimeMinute = 23 * 60 + 10
        reg.wakeTimeMinute = 7 * 60 + 5
        XCTAssertEqual(row(reg, "regularity").title, "Bed and wake times")
        XCTAssertEqual(row(reg, "regularity").value, "82 · Fairly steady")
        XCTAssertEqual(row(reg, "regularity").caption, "Bedtime around 23:10, wake time around 07:05.")

        var ext = blank()
        ext.highestReadiness = WeekExtreme(iso: "2026-11-12", value: 88)
        ext.lowestReadiness = WeekExtreme(iso: "2026-11-14", value: 61)
        let e = row(ext, "extremes")
        XCTAssertEqual(e.title, "Readiness high and low")
        XCTAssertEqual(e.value, "")
        XCTAssertEqual(e.caption, "Highest \(DashboardWording.longDay("2026-11-12", locale: gb)) (88). "
                       + "Lowest \(DashboardWording.longDay("2026-11-14", locale: gb)) (61).")
        for part in ["Thu", "12", "Nov", "(88)", "Sat", "14", "(61)"] { XCTAssertTrue(e.caption.contains(part), part) }
    }

    func testHeadlines() {
        let noAverage = "Readiness, Sleep and Activity each had too few days last week for an average."
        let notBefore = "Not enough days in the 4 weeks before to compare with. Each number is last week's average."
        // No score row has a week value (and so none a comparison).
        XCTAssertEqual(WeekReviewWording.headline(blank()), noAverage)
        XCTAssertEqual(WeekReviewWording.headline(blank([.sleep: fact(nil, weekCount: 3, beforeCount: 28)])),
                       noAverage)
        // At least one has a week value, none a comparison, and none a value for the 4 weeks before.
        for kind in [WeekReview.Kind.readiness, .sleep, .activity] {
            XCTAssertEqual(WeekReviewWording.headline(blank([kind: fact(75, beforeCount: 9)])), notBefore,
                           kind.rawValue)
        }
        // Every score row with a week value and none with a value before.
        XCTAssertEqual(WeekReviewWording.headline(blank([.readiness: fact(75), .sleep: fact(80),
                                                         .activity: fact(70)])), notBefore)
        // Readiness with a week value and none before, Sleep with neither.
        XCTAssertEqual(WeekReviewWording.headline(blank([.readiness: fact(75, beforeCount: 9),
                                                         .sleep: fact(nil, weekCount: 3, beforeCount: 13)])),
                       notBefore)
        // None compared, but Sleep has a value before (3 days last week, 28 before): "Not enough days in
        // the 4 weeks before" would be false here.
        XCTAssertEqual(WeekReviewWording.headline(blank([.readiness: fact(75, beforeCount: 9),
                                                         .sleep: fact(nil, 72, weekCount: 3, beforeCount: 28)])),
                       "Too few days last week or in the 4 weeks before to compare with. "
                       + "Each number is last week's average.")
        // The same with the value before in each score row in turn, and a week value in another one.
        let tooFew = "Too few days last week or in the 4 weeks before to compare with. "
            + "Each number is last week's average."
        let scores: [WeekReview.Kind] = [.readiness, .sleep, .activity]
        for earlier in scores {
            let shown = scores.first { $0 != earlier }!
            XCTAssertEqual(WeekReviewWording.headline(blank([shown: fact(75, beforeCount: 9),
                                                             earlier: fact(nil, 72, weekCount: 3, beforeCount: 28)])),
                           tooFew, earlier.rawValue)
        }
        // A value before in a row that is not a score (time asleep, resting heart rate, HRV, steps) does not
        // count: no score row has one, so the first sentence holds.
        for other in [WeekReview.Kind.asleep, .restingHR, .hrv, .steps] {
            XCTAssertEqual(WeekReviewWording.headline(blank([.readiness: fact(75, beforeCount: 9),
                                                             other: fact(8000, 8000, .same, 0)])),
                           notBefore, other.rawValue)
        }
        let same = fact(75, 74, .same, 1), none = fact(75)
        let lists: [([WeekFact], String)] = [
            ([same, same, same], "Readiness, Sleep and Activity"),
            ([none, same, same], "Sleep and Activity"),
            ([same, same, none], "Readiness and Sleep"),
            ([same, none, same], "Readiness and Activity"),
            ([same, none, none], "Readiness"),
            ([none, same, none], "Sleep"),
            ([none, none, same], "Activity"),
        ]
        for (f, list) in lists {
            let r = blank([.readiness: f[0], .sleep: f[1], .activity: f[2]])
            XCTAssertEqual(WeekReviewWording.headline(r), "A steady week: \(list) stayed close to the 4 weeks before.")
        }
        XCTAssertEqual(WeekReviewWording.headline(blank([.sleep: fact(80, 73, .higher, 7), .readiness: same])),
                       "Sleep was 7 points higher than the 4 weeks before.")
        XCTAssertEqual(WeekReviewWording.headline(blank([.activity: fact(60, 66, .lower, 6)])),
                       "Activity was 6 points lower than the 4 weeks before.")
        // The largest change wins; a tie goes to Readiness, then Sleep, then Activity.
        XCTAssertEqual(WeekReviewWording.headline(blank([.readiness: fact(70, 75, .lower, 5),
                                                         .sleep: fact(80, 75, .higher, 5),
                                                         .activity: fact(81, 75, .higher, 6)])),
                       "Activity was 6 points higher than the 4 weeks before.")
        XCTAssertEqual(WeekReviewWording.headline(blank([.readiness: fact(70, 75, .lower, 5),
                                                         .activity: fact(80, 75, .higher, 5)])),
                       "Readiness was 5 points lower than the 4 weeks before.")
        XCTAssertEqual(WeekReviewWording.headline(blank([.sleep: fact(70, 75, .lower, 5),
                                                         .activity: fact(80, 75, .higher, 5)])),
                       "Sleep was 5 points lower than the 4 weeks before.")
        // A row that is "about the same" is never the headline, even with a larger difference.
        XCTAssertEqual(WeekReviewWording.headline(blank([.readiness: fact(80, 75, .same, 5),
                                                         .sleep: fact(78, 75, .higher, 3)])),
                       "Sleep was 3 points higher than the 4 weeks before.")
    }

    func testStatesNotSettledAndNotEnough() {
        XCTAssertEqual(WeekReviewWording.waiting,
                       "Last week's summary appears after the next sync, once Sunday's steps are in.")
        XCTAssertEqual(WeekReviewWording.notEnough(daysWithData: 3),
                       "The ring recorded 3 of 7 days last week. A summary needs at least 4.")
        XCTAssertEqual(WeekReviewWording.title, "Last week")
        XCTAssertEqual(WeekReviewWording.moreTitle, "More about last week")
        XCTAssertEqual(WeekReviewWording.caption,
                       "Each number is an average of last week's days with data, next to the average of the 4 weeks "
                       + "before. Look for the direction over several weeks, not a single week.")
    }

    func testRangeAndCoverageInTwoLocales() {
        var r = blank()
        r.daysWithData = 5
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(WeekReviewWording.range(r, locale: gb), "9 Nov–15 Nov")
        XCTAssertEqual(WeekReviewWording.range(r, locale: us), "Nov 9–Nov 15")
        for locale in [gb, us] {
            XCTAssertEqual(WeekReviewWording.coverage(r, locale: locale),
                           "Based on 5 of 7 days with data, \(DashboardWording.longDay("2026-11-09", locale: locale)) "
                           + "to \(DashboardWording.longDay("2026-11-15", locale: locale)).")
        }
        let line = WeekReviewWording.coverage(r, locale: gb)
        for part in ["Mon", "9 Nov", "Sun", "15 Nov"] { XCTAssertTrue(line.contains(part), line) }
    }

    func testLeftOutDaySingularAndPlural() {
        var r = blank([.readiness: fact(80, 75, .higher, 5)])
        r.readinessLeftOut = 1
        XCTAssertEqual(row(r, "readiness").caption, "5 points higher than the 4 weeks before (75). 1 day left out "
                       + "while Readiness was still calibrating or learning your usual range.")
        r.readinessLeftOut = 3
        XCTAssertEqual(row(r, "readiness").caption, "5 points higher than the 4 weeks before (75). 3 days left out "
                       + "while Readiness was still calibrating or learning your usual range.")
        r.readinessLeftOut = 0
        XCTAssertEqual(row(r, "readiness").caption, "5 points higher than the 4 weeks before (75).")
        // With too few earlier days the addition still follows the caption.
        var few = blank([.readiness: fact(80, nil, beforeCount: 9)])
        few.readinessLeftOut = 2
        XCTAssertEqual(row(few, "readiness").caption,
                       "Not enough to compare with: 9 of the 14 days needed in the 4 weeks before. "
                       + "Calibrating and learning days do not count. 2 days left out while Readiness was still "
                       + "calibrating or learning your usual range.")
    }

    func testMainAndMoreRowsSplit() {
        var r = blank()
        r.highestReadiness = WeekExtreme(iso: "2026-11-12", value: 88)
        r.lowestReadiness = WeekExtreme(iso: "2026-11-14", value: 61)
        XCTAssertEqual(WeekReviewWording.mainRows(r).map(\.title), ["Readiness", "Sleep", "Activity"])
        XCTAssertEqual(WeekReviewWording.moreRows(r).map(\.title),
                       ["Time asleep", "Bed and wake times", "Resting heart rate", "HRV", "Steps",
                        "Readiness high and low"])
        XCTAssertEqual(WeekReviewWording.moreRows(r).map(\.id),
                       ["asleep", "regularity", "restingHR", "hrv", "steps", "extremes"])
    }

    func testSpokenLines() {
        XCTAssertEqual(row(blank([.steps: fact(nil, weekCount: 2)]), "steps").spoken,
                       "Steps, no average. Only 2 of 7 days with steps last week. An average needs 4.")
        XCTAssertEqual(row(blank([.readiness: fact(78, 71, .higher, 7)]), "readiness").spoken,
                       "Readiness, 78. 7 points higher than the 4 weeks before (71).")
        var r = blank()
        r.highestReadiness = WeekExtreme(iso: "2026-11-12", value: 88)
        r.lowestReadiness = WeekExtreme(iso: "2026-11-14", value: 61)
        let e = row(r, "extremes")
        XCTAssertEqual(e.spoken, "Readiness high and low. " + e.caption)
    }

    /// What has no value is named in one line with its reason, and nothing else is.
    func testMissingLine() {
        var r = blank([.sleep: fact(94, 99, .lower, 5), .activity: fact(nil, weekCount: 3), .steps: fact(8400)])
        r.readinessLeftOut = 7
        XCTAssertEqual(WeekReviewWording.missingLine(WeekReviewWording.mainRows(r)),
                       "No value for last week: Readiness (still learning your usual on 7 of 7 days with a score) and "
                       + "Activity (3 of the 4 needed days with steps and a score).")
        r.facts[.asleep] = fact(nil, weekCount: 2)
        r.regularityNights = 2
        r.facts[.restingHR] = fact(nil, weekCount: 1)
        XCTAssertEqual(WeekReviewWording.missingLine(WeekReviewWording.moreRows(r)),
                       "No value for last week: Time asleep (2 of the 4 needed nights), Bed and wake times (2 of the 4 needed "
                       + "nights), Resting heart rate (1 of the 4 needed nights with a reading) and HRV (0 of the 4 needed "
                       + "nights with a reading).")
        // Readiness without a single day left out is short of days like any other.
        r.readinessLeftOut = 0
        r.facts[.readiness] = fact(nil, weekCount: 2)
        r.facts[.activity] = fact(81, 80, .same, 1)
        XCTAssertEqual(WeekReviewWording.missingLine(WeekReviewWording.mainRows(r)),
                       "No value for last week: Readiness (2 of the 4 needed days with a score).")
        // Once there is a value the row is back and the line is gone.
        r.facts[.readiness] = fact(78, 71, .higher, 7)
        XCTAssertNil(WeekReviewWording.missingLine(WeekReviewWording.mainRows(r)))
        XCTAssertNil(WeekReviewWording.missingLine([]))
    }

    /// Exactly the rows that read "–" are missing: Readiness high and low has no value either, and stays.
    func testOnlyARowWithoutItsValueIsMissing() {
        var r = blank([.sleep: fact(94), .hrv: fact(42)])
        r.highestReadiness = WeekExtreme(iso: "2026-11-12", value: 88)
        r.lowestReadiness = WeekExtreme(iso: "2026-11-14", value: 61)
        let rows = WeekReviewWording.mainRows(r) + WeekReviewWording.moreRows(r)
        for row in rows { XCTAssertEqual(row.missing != nil, row.value == "–", row.id) }
        XCTAssertEqual(rows.filter { $0.missing == nil }.map(\.id), ["sleep", "hrv", "extremes"])
    }

    func testNoTextHasAnEmDashOrDoctorOrA12HourClock() throws {
        var g = SplitMix64(state: 1115)
        let clock = try NSRegularExpression(pattern: #"\d+:\d+"#)
        var checked = 0
        for n in 0..<50 {
            // 0 to 7 days in the week and 0 to 28 before, each with some values missing.
            let inWeek = n % 8, inBefore = (n * 5) % 29
            let backs = Array(0..<inWeek) + Array(7..<(7 + inBefore))
            let days = backs.map { b in
                day(b) {
                    if g.int(0...5) > 0 { $0.sleep = g.int(40...99) }
                    if g.int(0...5) > 0 { $0.readiness = g.int(40...99) }
                    $0.readinessCalibrating = g.int(0...6) == 0
                    $0.readinessLearning = g.int(0...4) == 0
                    $0.steps = g.int(0...4) == 0 ? 0 : g.int(500...16_000)
                    $0.activity = g.int(30...100)
                    if g.int(0...5) > 0 { $0.restingHR = Double(g.int(44...70)) }
                    if g.int(0...5) > 0 { $0.hrvNight = Double(g.int(15...90)) }
                    $0.nightMinutes = g.int(150...1000)
                    $0.stageMinutes = ["light": g.int(0...300), "deep": g.int(0...120), "rem": g.int(0...120),
                                       "awake": g.int(0...60)]
                    $0.nightStartMinute = g.int(0...1439)   // any time of day, 13:05 included
                    $0.nightEndMinute = g.int(0...1439)
                }
            }
            let nights = g.int(0...7)
            let r = review(days, regularity: nights >= 4 ? g.int(0...100) : nil, nights: nights)
            var texts = [WeekReviewWording.title, WeekReviewWording.moreTitle, WeekReviewWording.waiting,
                         WeekReviewWording.caption, WeekReviewWording.notEnough(daysWithData: r.daysWithData),
                         WeekReviewWording.range(r), WeekReviewWording.headline(r), WeekReviewWording.coverage(r)]
            for row in WeekReviewWording.mainRows(r) + WeekReviewWording.moreRows(r) {
                texts += [row.title, row.value, row.caption, row.spoken]
                XCTAssertEqual(row.missing != nil, row.value == "–", row.id)
            }
            texts += [WeekReviewWording.mainRows(r), WeekReviewWording.moreRows(r)].compactMap(WeekReviewWording.missingLine)
            for text in texts {
                XCTAssertFalse(text.contains("\u{2014}"), text)
                XCTAssertFalse(text.lowercased().contains("doctor"), text)
                XCTAssertFalse(text.contains("AM") || text.contains("PM"), text)
                for m in clock.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    let time = String(text[Range(m.range, in: text)!])
                    XCTAssertNotNil(time.range(of: #"^([01]\d|2[0-3]):[0-5]\d$"#, options: .regularExpression), time)
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 10)   // the matrix did show times
    }
}

final class WeekReminderTests: XCTestCase {
    private func calendar(_ zone: String, _ id: Calendar.Identifier = .gregorian) -> Calendar {
        var c = Calendar(identifier: id)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    /// The Mondays as UTC texts ("2026-11-23T09:00:00Z"). London is UTC in November.
    private func mondays(_ now: String, wake: Int = 450, seen: String? = nil, zone: String = "Europe/London",
                         count: Int? = nil) -> [String] {
        let cal = calendar(zone)
        let dates = count.map {
            WeekReminder.dates(now: date(now), wakeMinute: wake, seenWeekEnd: seen, calendar: cal, count: $0)
        } ?? WeekReminder.dates(now: date(now), wakeMinute: wake, seenWeekEnd: seen, calendar: cal)
        return dates.map { ISO8601DateFormatter().string(from: $0) }
    }

    func testMondaysAtWakePlusNinety() {
        // Wednesday 18 Nov 2026: the next 2 Mondays, 23 and 30 Nov.
        XCTAssertEqual(mondays("2026-11-18T12:00:00Z"), ["2026-11-23T09:00:00Z", "2026-11-30T09:00:00Z"])
        XCTAssertEqual(mondays("2026-11-18T12:00:00Z", wake: 390), ["2026-11-23T08:00:00Z", "2026-11-30T08:00:00Z"])
        XCTAssertEqual(mondays("2026-11-18T12:00:00Z", wake: 600), ["2026-11-23T11:30:00Z", "2026-11-30T11:30:00Z"])
        // From a Sunday evening and from a Tuesday.
        XCTAssertEqual(mondays("2026-11-22T20:00:00Z"), ["2026-11-23T09:00:00Z", "2026-11-30T09:00:00Z"])
        XCTAssertEqual(mondays("2026-11-24T07:00:00Z"), ["2026-11-30T09:00:00Z", "2026-12-07T09:00:00Z"])
        // Chicago (UTC-6): Sunday 23:59 there is already Monday in UTC, and 09:00 there is 15:00 UTC.
        XCTAssertEqual(mondays("2026-11-23T05:59:00Z", zone: "America/Chicago"),
                       ["2026-11-23T15:00:00Z", "2026-11-30T15:00:00Z"])
        XCTAssertEqual(WeekReminder.ahead, 2)
        XCTAssertEqual(mondays("2026-11-18T12:00:00Z", count: 3),
                       ["2026-11-23T09:00:00Z", "2026-11-30T09:00:00Z", "2026-12-07T09:00:00Z"])
        XCTAssertEqual(mondays("2026-11-18T12:00:00Z", count: 0), [])
        // Across the year's end.
        XCTAssertEqual(mondays("2026-12-30T12:00:00Z"), ["2027-01-04T09:00:00Z", "2027-01-11T09:00:00Z"])
    }

    func testTodaysIsKeptBeforeItsTimeAndDroppedAfter() {
        XCTAssertEqual(mondays("2026-11-23T08:59:00Z"), ["2026-11-23T09:00:00Z", "2026-11-30T09:00:00Z"])
        XCTAssertEqual(mondays("2026-11-23T09:00:00Z"), ["2026-11-30T09:00:00Z", "2026-12-07T09:00:00Z"])
        XCTAssertEqual(mondays("2026-11-23T09:01:00Z"), ["2026-11-30T09:00:00Z", "2026-12-07T09:00:00Z"])
    }

    func testASeenWeekDropsItsMonday() {
        // The week of 16 to 22 Nov was seen: its Monday, 23 Nov, is left out.
        XCTAssertEqual(mondays("2026-11-18T12:00:00Z", seen: "2026-11-22"),
                       ["2026-11-30T09:00:00Z", "2026-12-07T09:00:00Z"])
        // Seen on Monday morning before the notification's time (the usual case).
        XCTAssertEqual(mondays("2026-11-23T08:00:00Z", seen: "2026-11-22"),
                       ["2026-11-30T09:00:00Z", "2026-12-07T09:00:00Z"])
        // A later week seen leaves out its own Monday only.
        XCTAssertEqual(mondays("2026-11-18T12:00:00Z", seen: "2026-11-29"),
                       ["2026-11-23T09:00:00Z", "2026-12-07T09:00:00Z"])
        // Today's time past and next Monday's week seen: still 2 Mondays.
        XCTAssertEqual(mondays("2026-11-23T10:00:00Z", seen: "2026-11-29"),
                       ["2026-12-07T09:00:00Z", "2026-12-14T09:00:00Z"])
        // An older week, a Monday given as the week end, or no day: nothing is left out.
        for seen in ["2026-11-15", "2026-11-23", "not a day"] {
            XCTAssertEqual(mondays("2026-11-18T12:00:00Z", seen: seen),
                           ["2026-11-23T09:00:00Z", "2026-11-30T09:00:00Z"], seen)
        }
    }

    func testIdsAndNoNumbersInTheText() {
        let london = calendar("Europe/London"), chicago = calendar("America/Chicago")
        XCTAssertEqual(WeekReminder.id(date("2026-11-23T09:00:00Z"), calendar: london), "week-2026-11-23")
        // Monday 21:00 in Chicago is Tuesday in UTC: the id keeps the Monday of the calendar's time zone.
        XCTAssertEqual(WeekReminder.id(date("2026-11-24T03:00:00Z"), calendar: chicago), "week-2026-11-23")
        // The id of a week is its Monday's, the day after its week end.
        XCTAssertEqual(WeekReminder.id(weekEnd: "2026-11-22"), "week-2026-11-23")
        XCTAssertEqual(WeekReminder.id(weekEnd: "2027-01-03"), "week-2027-01-04")
        XCTAssertEqual(WeekReminder.id(weekEnd: "2028-02-27"), "week-2028-02-28")
        XCTAssertNil(WeekReminder.id(weekEnd: "not a day"))
        for d in WeekReminder.dates(now: date("2026-11-24T07:00:00Z"), wakeMinute: 450, seenWeekEnd: nil,
                                    calendar: chicago, count: 5) {
            let id = WeekReminder.id(d, calendar: chicago)
            let monday = String(id.dropFirst(WeekReminder.idPrefix.count))
            XCTAssertEqual(IsoDay.weekday(monday), 0, id)
            XCTAssertEqual(WeekReminder.id(weekEnd: IsoDay.iso(IsoDay.days(monday)! - 1)!), id)
        }
        // Its own prefix, so no planner removes another's notifications.
        XCTAssertEqual(WeekReminder.idPrefix, "week-")
        XCTAssertEqual(WeekReminder.category, "week-review")
        for other in [MorningReminder.idPrefix, AppExpiry.warningIDPrefix] {
            XCTAssertFalse(other.hasPrefix(WeekReminder.idPrefix) || WeekReminder.idPrefix.hasPrefix(other), other)
        }
        XCTAssertEqual(WeekReminder.title, "Raavu")
        XCTAssertEqual(WeekReminder.body, "Tap to see your week")
        for text in [WeekReminder.title, WeekReminder.body] {
            XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), text)
        }
    }

    func testFooterSentence() {
        XCTAssertEqual(WeekReminder.footer(wakeMinute: 450),
                       "The weekly summary comes on Mondays at 09:00, even after a week the ring barely recorded.")
        XCTAssertEqual(WeekReminder.footer(wakeMinute: 390),
                       "The weekly summary comes on Mondays at 08:00, even after a week the ring barely recorded.")
        // Every wake time the Ring tab offers gives a 24-hour time, the same as the notification's.
        for wake in AutoSyncPolicy.wakeChoices {
            let text = WeekReminder.footer(wakeMinute: wake)
            XCTAssertTrue(text.contains(AutoSyncPolicy.clock(wake + WeekReminder.minutesAfterWake)), text)
            XCTAssertNotNil(text.range(of: #" ([01]\d|2[0-3]):[0-5]\d,"#, options: .regularExpression), text)
            XCTAssertFalse(text.contains("\u{2014}"), text)
        }
    }

    func testDaylightSavingMonday() {
        let london = calendar("Europe/London")
        // Clocks went forward on Sunday 28 Mar 2027: Monday 29 Mar 09:00 is 08:00 UTC (BST), a week after
        // 09:00 UTC (GMT).
        let spring = WeekReminder.dates(now: date("2027-03-23T12:00:00Z"), wakeMinute: 450, seenWeekEnd: nil,
                                        calendar: london)
        XCTAssertEqual(spring.map { ISO8601DateFormatter().string(from: $0) },
                       ["2027-03-29T08:00:00Z", "2027-04-05T08:00:00Z"])
        for d in spring {
            let c = london.dateComponents([.hour, .minute], from: d)
            XCTAssertEqual([c.hour, c.minute], [9, 0])
        }
        XCTAssertEqual(WeekReminder.id(spring[0], calendar: london), "week-2027-03-29")
        // Clocks went back on Sunday 31 Oct 2027: Monday 1 Nov 09:00 is 09:00 UTC again.
        XCTAssertEqual(mondays("2027-10-26T12:00:00Z"), ["2027-11-01T09:00:00Z", "2027-11-08T09:00:00Z"])
        // New York went back on Sunday 1 Nov 2026: Monday 2 Nov 09:00 is 14:00 UTC (EST), not 13:00.
        XCTAssertEqual(mondays("2026-10-28T12:00:00Z", zone: "America/New_York"),
                       ["2026-11-02T14:00:00Z", "2026-11-09T14:00:00Z"])
        // The two Mondays on either side of a change: each is 09:00 local, not the first one plus 7 x 24 hours.
        XCTAssertEqual(mondays("2027-03-16T12:00:00Z"), ["2027-03-22T09:00:00Z", "2027-03-29T08:00:00Z"])
        XCTAssertEqual(mondays("2026-10-21T12:00:00Z", zone: "America/New_York"),
                       ["2026-10-26T13:00:00Z", "2026-11-02T14:00:00Z"])
    }

    func testABuddhistCalendarGivesTheSameMondays() {
        // The phone's calendar setting changes nothing: only its time zone is used.
        let buddhist = calendar("Europe/London", .buddhist), gregorian = calendar("Europe/London")
        let now = date("2026-11-18T12:00:00Z")
        let dates = WeekReminder.dates(now: now, wakeMinute: 450, seenWeekEnd: "2026-11-22", calendar: buddhist)
        XCTAssertEqual(dates, WeekReminder.dates(now: now, wakeMinute: 450, seenWeekEnd: "2026-11-22",
                                                 calendar: gregorian))
        XCTAssertEqual(dates.map { WeekReminder.id($0, calendar: buddhist) }, ["week-2026-11-30", "week-2026-12-07"])
        // Nor does its first day of the week: weeks that start on Monday give the same Mondays.
        var mondayFirst = calendar("Europe/London")
        mondayFirst.firstWeekday = 2
        mondayFirst.locale = Locale(identifier: "en_GB")
        let iso = ISO8601DateFormatter()
        XCTAssertEqual(WeekReminder.dates(now: now, wakeMinute: 450, seenWeekEnd: nil, calendar: mondayFirst)
                           .map { iso.string(from: $0) }, ["2026-11-23T09:00:00Z", "2026-11-30T09:00:00Z"])
        XCTAssertEqual(WeekReminder.dates(now: date("2026-11-22T20:00:00Z"), wakeMinute: 450, seenWeekEnd: nil,
                                          calendar: mondayFirst).first.map { iso.string(from: $0) },
                       "2026-11-23T09:00:00Z")
    }
}
