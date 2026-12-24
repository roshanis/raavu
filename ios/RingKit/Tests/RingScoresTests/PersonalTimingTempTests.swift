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

    /// The day says how its night was timed, so that days are compared fairly; the score is what it was.
    func testADayKnowsItsNightWasTimedByFixedHours() {
        let day = RingDay(year: 2026, month: 3, day: 1)!
        for (nights, fixed) in [(13, true), (14, false)] {
            let r = Scores.daily(day: day) { d in
                guard d >= day.adding(days: -nights)! else { return DayMetrics(date: d) }
                return DayMetrics(date: d, sleep: self.makeNight(day: d, bedHour: 3, bedMinute: 30, asleep: 400))
            }
            XCTAssertEqual(r.timedByFixedHours, fixed, "\(nights)")
            XCTAssertEqual(r.sleep.part("timing") == 100, !fixed, "\(nights)")
        }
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
