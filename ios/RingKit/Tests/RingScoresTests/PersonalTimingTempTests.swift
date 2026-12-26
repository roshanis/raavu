import XCTest
import RingScores
import RingTime

final class PersonalTimingTempTests: XCTestCase {
    private func makeNight(day: RingDay, bedHour: Int, bedMinute: Int = 0, asleep: Int = 460, awake: Int = 15) -> SleepRecord {
        let baseDay = bedHour >= 18 ? day.adding(days: -1)! : day
        let start = WallMinute(year: baseDay.year, month: baseDay.month, day: baseDay.day,
                               hour: bedHour, minute: bedMinute)!
        let deep = Int(Double(asleep) * 0.18)
        let rem = Int(Double(asleep) * 0.22)
        let light = asleep - deep - rem
        let end = start.adding(minutes: asleep + awake)!
        return SleepRecord(
            start: start,
            end: end,
            stages: [
                SleepStage(start: start, stage: "light", minutes: light),
                SleepStage(start: start.adding(minutes: light)!, stage: "deep", minutes: deep),
                SleepStage(start: start.adding(minutes: light + deep)!, stage: "rem", minutes: rem),
                SleepStage(start: start.adding(minutes: light + deep + rem)!, stage: "awake", minutes: awake),
            ]
        )
    }

    func testNightOwlAndShiftWorkerTiming() {
        let start = RingDay(year: 2026, month: 1, day: 1)!
        let owl = (0..<20).map { makeNight(day: start.adding(days: $0)!, bedHour: 2, bedMinute: 30) }
        let mid = Scores.usualSleepMidpoint(owl)
        XCTAssertNotNil(mid)
        XCTAssertLessThanOrEqual(abs((mid ?? 0) - (6 * 60 + 27)), 1)
        XCTAssertLessThan(Scores.sleepScore(owl.last).part("timing") ?? 100, 40)
        XCTAssertEqual(Scores.sleepScore(owl.last, usualMidpoint: mid).part("timing"), 100)

        let shift = (0..<18).map { makeNight(day: start.adding(days: $0)!, bedHour: 9, bedMinute: 0) }
        let shiftMid = Scores.usualSleepMidpoint(shift)
        XCTAssertNotNil(shiftMid)
        XCTAssertEqual(Scores.sleepScore(shift.last).part("timing"), 0)
        XCTAssertEqual(Scores.sleepScore(shift.last, usualMidpoint: shiftMid).part("timing"), 100)
    }

    /// A day knows which of the person's own yardsticks it used, and its Readiness under each earlier way of scoring
    /// (Codex's cases on PR 225). The scores themselves are what they were.
    func testADayKnowsItsReadinessUnderEachEarlierWayOfScoring() {
        let day = RingDay(year: 2026, month: 3, day: 1)!
        func scores(nights: Int = 14, bed: (Int, Int), today: (Int, Int, Int)? = nil, temps: [Double?] = [],
                    stages: (deep: Int, rem: Int)? = nil) -> DailyScores {
            Scores.daily(day: day) { d in
                guard d >= day.adding(days: -nights)! else { return DayMetrics(date: d) }
                let back = (0...nights).first { day.adding(days: -$0) == d }!
                let night = back == 0 ? today ?? (bed.0, bed.1, 420) : (bed.0, bed.1, 420)
                var sleep = self.makeNight(day: d, bedHour: night.0, bedMinute: night.1, asleep: night.2, awake: 0)
                if let stages {
                    let start = sleep.start
                    let light = night.2 - stages.deep - stages.rem
                    sleep = SleepRecord(start: start, end: sleep.end, stages: [
                        SleepStage(start: start, stage: "deep", minutes: stages.deep),
                        SleepStage(start: start.adding(minutes: stages.deep)!, stage: "light", minutes: light),
                        SleepStage(start: start.adding(minutes: stages.deep + light)!, stage: "rem", minutes: stages.rem),
                    ])
                }
                return DayMetrics(date: d, steps: 6000, restingHR: 60, hrvNight: 46,
                                  tempNight: temps.isEmpty ? 34.5 : temps[temps.count - 1 - back], sleep: sleep)
            }
        }
        /// With both, the hours alone, the temperature alone, neither.
        func under(_ s: DailyScores) -> [Int?] {
            [[.sleepHours, .temperature], [.sleepHours], [.temperature], []].map { s.readinessWithOnly[$0] }
        }
        // 13 nights: still fixed. 14 nights of 04:30: the hours count.
        let early = scores(nights: 13, bed: (4, 30))
        XCTAssertEqual(early.ownYardsticks, [])
        XCTAssertEqual(early.readinessWithOnly, [[]: early.readiness.score!])
        let late = scores(bed: (4, 30))
        XCTAssertEqual(late.ownYardsticks, [.sleepHours, .temperature])
        XCTAssertEqual(late.readinessWithOnly[late.ownYardsticks], late.readiness.score)
        XCTAssertEqual(late.readinessWithOnly[[.temperature]], late.readinessWithOnly[[]])
        XCTAssertEqual([late.readinessWithOnly[[]], late.readiness.score], [90, 92])
        // Issue 234: the Sleep score by itself. 15 nights from 16:40: 90 with the fixed hours, 100 with the person's own.
        XCTAssertEqual(early.sleepWithOnly, [[]: early.sleep.score!])
        let before = scores(nights: 13, bed: (16, 40), stages: (70, 90)), after = scores(bed: (16, 40), stages: (70, 90))
        XCTAssertEqual([before.sleep.score, after.sleep.score], [90, 100])
        XCTAssertEqual(after.sleepWithOnly, [[]: 90, [.sleepHours]: 100])
        // Until the own hours are known, the lowest and highest score they could give: no points or all 10 for the timing.
        XCTAssertEqual(before.sleepCouldBe, [[.sleepHours]: 90...100])
        XCTAssertEqual(after.sleepCouldBe, [:])
        XCTAssertEqual(Set(early.readinessCouldBe.keys), [[.sleepHours], [.temperature], [.sleepHours, .temperature]])
        XCTAssertEqual(late.readinessCouldBe, [:])
        // Codex, round 5: here the own temperature swing alone gives 2 points. `UsualComparisonTests` has what follows.
        let two = scores(bed: (23, 30), temps: [34.5, 34.8, 34.4, 34.2, 34.4, 34.6, 33.9, 34.8, 34.4, 34.1, 35.0, 34.9, 34.6,
                                                 34.5, 34.8], stages: (60, 80))
        XCTAssertEqual(under(two), [92, 90, 92, 90])
        // A few minutes past the fixed hours, or a night both would score the same.
        for s in [scores(bed: (0, 35), today: (1, 30, 300)), scores(bed: (23, 30))] {
            XCTAssertEqual(Set(s.readinessWithOnly.values), [s.readiness.score!])
        }
        // An uneven temperature: the allowance grows from 0.2 to 0.38 degrees on day 15.
        let uneven = scores(bed: (23, 30), temps: [34.5, 34.9, 34.4, 34.1, 34.4, 34.6, 33.8, 34.9, 34.4, 34.0, 35.1, 35.0, 34.6, 34.5, 35.0])
        XCTAssertEqual(uneven.readinessWithOnly[[.sleepHours]], uneven.readinessWithOnly[[]])
        XCTAssertLessThan(uneven.readinessWithOnly[[]]!, uneven.readiness.score! - 2)
        // Both together can cancel out.
        let warm = (0..<14).map { Optional($0 % 2 == 0 ? 34.6 : 34.4) } + [35.0]
        XCTAssertEqual(under(scores(bed: (1, 0), today: (1, 25, 420), temps: warm, stages: (60, 80))), [85, 86, 84, 85])
    }

    /// Whatever the person's own hours and swing turn out to be, the scores they give lie in the range the day named before.
    func testTheRangesHoldForEveryOwnHoursAndSwing() throws {
        let day = RingDay(year: 2026, month: 3, day: 1)!
        for (hour, minute, asleep, awake) in [(16, 40, 450, 0), (23, 30, 430, 20), (2, 15, 380, 45), (4, 0, 360, 45)] {
            for temp in [34.5, 34.7, 35.0, 35.3, 35.6] {
                func metrics(_ d: RingDay) -> DayMetrics {
                    guard d >= day.adding(days: -13)! else { return DayMetrics(date: d) }
                    return DayMetrics(date: d, steps: 6000, restingHR: 60, hrvNight: 46, tempNight: d == day ? temp : 34.5,
                                      sleep: makeNight(day: d, bedHour: hour, bedMinute: minute, asleep: asleep, awake: awake))
                }
                let s = Scores.daily(day: day, metricsFor: metrics)
                XCTAssertEqual(s.ownYardsticks, [])
                let base = Scores.baseline((1...Scores.lookbackDays).map { metrics(day.adding(days: -$0)!) })
                let sleepRange = try XCTUnwrap(s.sleepCouldBe[[.sleepHours]])
                var seen: Set<Int> = []
                for middle in stride(from: 0, to: 1440, by: 15) {
                    let sleep = try XCTUnwrap(Scores.sleepScore(s.metrics.sleep, usualMidpoint: middle).score)
                    seen.insert(sleep)
                    XCTAssertTrue(sleepRange.contains(sleep))
                    for swing in [0.15, 0.2, 0.33, 0.5] {
                        let ways: [(Set<OwnYardstick>, Int, Double)] = [([.sleepHours], sleep, Scores.tempTolDefault), ([.temperature], s.sleep.score!, swing),
                                                                        ([.sleepHours, .temperature], sleep, swing)]
                        for (way, score, tolerance) in ways {
                            let ready = try XCTUnwrap(Scores.readinessScore(today: s.metrics, baseline: base, sleep: score, previousSteps: 6000,
                                                                            ranges: s.readiness.ranges, tempTolerance: tolerance).score)
                            XCTAssertTrue(try XCTUnwrap(s.readinessCouldBe[way]).contains(ready), "\(way) \(ready)")
                        }
                    }
                }
                XCTAssertEqual([seen.min(), seen.max()], [sleepRange.lowerBound, sleepRange.upperBound])
            }
        }
        // Timing gives 10 of the 100 points, and rounding can make that 11 (Codex and Antigravity, PR 245).
        let start = WallMinute(day: day, minuteOfDay: 240)!
        let stages = [("light", 230), ("deep", 58), ("rem", 72), ("awake", 45)].map { SleepStage(start: start, stage: $0.0, minutes: $0.1) }
        let night = SleepRecord(start: start, end: start.adding(minutes: 405)!, stages: stages)
        let alone = Scores.daily(day: day) { DayMetrics(date: $0, sleep: $0 == day ? night : nil) }
        XCTAssertEqual(alone.sleep.score, 73)
        XCTAssertEqual(alone.sleepCouldBe[[.sleepHours]], 73...84)
    }

    func testCircularMidpointWrapsAcrossMidnight() {
        let start = RingDay(year: 2026, month: 2, day: 1)!
        let nights = (0..<16).map { i -> SleepRecord in
            makeNight(day: start.adding(days: i)!, bedHour: i % 2 == 0 ? 19 : 20, bedMinute: i % 2 == 0 ? 45 : 15,
                      asleep: 465, awake: 15)
        }
        let mid = Scores.usualSleepMidpoint(nights)
        XCTAssertEqual(mid, 0)
        let near = makeNight(day: start.adding(days: 20)!, bedHour: 19, bedMinute: 50, asleep: 465, awake: 15)
        XCTAssertEqual(Scores.sleepScore(near, usualMidpoint: mid).part("timing"), 100)
    }

    func testPersonalTemperatureToleranceGuardrails() {
        XCTAssertEqual(Scores.tempTolerance(Array(repeating: 36.2, count: 13)), 0.20, accuracy: 0.0001)
        XCTAssertEqual(Scores.tempTolerance(Array(repeating: 36.2, count: 20)), 0.15, accuracy: 0.0001)

        let biphasic = Array(repeating: 36.0, count: 14) + Array(repeating: 36.7, count: 14)
        let tol = Scores.tempTolerance(biphasic)
        XCTAssertGreaterThan(tol, 0.34)
        XCTAssertLessThan(tol, 0.37)

        let noisy = (0..<20).map { $0 % 2 == 0 ? 35.0 : 37.0 }
        XCTAssertEqual(Scores.tempTolerance(noisy), 0.50, accuracy: 0.0001)

        let day = RingDay(year: 2026, month: 4, day: 1)!
        let base = Baseline(restingHR: 56, hrvNight: 50, tempNight: 36.35, steps: 8000, nights: 14)
        let today = DayMetrics(date: day, restingHR: 56, hrvNight: 50, tempNight: 36.70)
        let fixed = Scores.readinessScore(today: today, baseline: base, sleep: 88, previousSteps: 8000)
        let personal = Scores.readinessScore(today: today, baseline: base, sleep: 88, previousSteps: 8000,
                                             tempTolerance: tol)
        XCTAssertLessThan(fixed.part("temperature") ?? 100, 85)
        XCTAssertEqual(personal.part("temperature"), 100)

        // Outlier fever/travel nights (> 2 SD from median) are excluded so they don't widen tolerance.
        let steady = (0..<24).map { $0 % 2 == 0 ? 36.3 : 36.4 }
        let withFeverWeek = steady + Array(repeating: 37.6, count: 4)
        XCTAssertEqual(Scores.tempTolerance(withFeverWeek), 0.15, accuracy: 0.0001)
    }
}
