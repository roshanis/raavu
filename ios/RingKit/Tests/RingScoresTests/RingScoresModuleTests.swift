// RingScoresTests: Python-compatible arithmetic and the branches the golden files do not reach.
// Expected values were computed with the Mac's scores.py and note_facts.py (Python 3.12) on the
// same made-up inputs. Synthetic data only.
import Foundation
import RingTime
import XCTest
@testable import RingScores

final class RingScoresModuleTests: XCTestCase {
    func testModuleNamesItsSourceOfTruth() {
        XCTAssertEqual(RingScoresModule.sourceOfTruth, "scores.py")
    }

    func testSumMatchesPython312() {
        XCTAssertEqual(Py.sum(Array(repeating: 0.1, count: 10)), 1.0)
        XCTAssertEqual(Py.sum([1e16, 1.0, 1.0]), 1.0000000000000002e16)
        XCTAssertEqual(Py.sum([.float(1e16), .int(1), .int(1)]), .float(1e16))
        XCTAssertEqual(Py.sum([.int(1), .float(1e16), .float(1.0), .float(1.0)]), .float(1.0000000000000002e16))
        XCTAssertEqual(Py.sum([.float(1e16), .float(1.0), .int(1), .float(1.0), .int(1)]),
                       .float(1.0000000000000002e16))
        XCTAssertEqual(Py.sum([.int(2), .int(3)]), .int(5))
        XCTAssertEqual(Py.sum([PyNum]()), .int(0))
    }

    func testRoundMatchesPython() {
        XCTAssertEqual(Py.round(2.675, 2), 2.67)
        XCTAssertEqual(Py.round(0.125, 2), 0.12)
        XCTAssertEqual(Py.round(0.375, 2), 0.38)
        XCTAssertEqual(Py.round(1e16 / 3, 2), 3333333333333333.5)
        XCTAssertEqual(Py.roundToInt(2.5), 2)
        XCTAssertEqual(Py.roundToInt(3.5), 4)
        XCTAssertEqual(Py.roundToInt(-0.5), 0)
        XCTAssertNil(Py.roundToInt(.nan))
        XCTAssertNil(Py.roundToInt(.infinity))
    }

    func testIntegerHelpers() {
        XCTAssertEqual(Py.grouped(1_234_567), "1,234,567")
        XCTAssertEqual(Py.grouped(-1234), "-1,234")
        XCTAssertEqual(Py.grouped(999), "999")
        XCTAssertEqual(Py.grouped(1000), "1,000")
        XCTAssertEqual(Py.grouped(0), "0")
        XCTAssertEqual(Py.floorDiv(-7, 2), -4)
        XCTAssertEqual(Py.floorMod(-7, 2), 1)
        XCTAssertEqual(Py.floorMod(-20, 1440), 1420)
        XCTAssertEqual(Py.mod(-1.5, 24), 22.5)
        XCTAssertEqual(Py.median([3, 1, 2] as [Int]), 2)
        XCTAssertEqual(Py.median([4, 1, 2, 3] as [Int]), 2.5)
        XCTAssertNil(Py.median([Int]()))
        XCTAssertEqual(Scores.hm(605), "10h 05m")
    }

    func testLowReadinessAndWeakSleep() {
        let day = RingDay(iso: "2026-01-01")!
        let today = DayMetrics(date: day, steps: 12345, activeHours: nil, restingHR: 70.0, hrvNight: 20.0,
                               tempNight: 37.5)
        let base = Baseline(restingHR: 55.0, hrvNight: 45.0, tempNight: 36.5, steps: 8000.0, nights: 10)
        let r = Scores.readinessScore(today: today, baseline: base, sleep: 40, previousSteps: 1000)
        // 20 / 45 of usual gives 18.33 HRV points before rounding.
        XCTAssertEqual(r.score, 24)
        XCTAssertEqual(r.parts.map(\.name), ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"])
        XCTAssertEqual(r.parts.map(\.value), [10, 18, 0, 40, 72])
        XCTAssertFalse(r.calibrating)
        XCTAssertEqual(r.nights, 10)

        let a = Scores.activityScore(today)
        XCTAssertEqual(a, Score(score: 100, parts: [ScorePart(name: "steps", value: 100)]))

        let start = WallMinute(iso: "2026-01-01T01:00")!
        let sl = SleepRecord(start: start, end: WallMinute(iso: "2026-01-01T13:31")!, stages: [
            SleepStage(start: start, stage: "light", minutes: 600),
            SleepStage(start: WallMinute(iso: "2026-01-01T11:00")!, stage: "awake", minutes: 151),
        ])
        let s = Scores.sleepScore(sl)
        XCTAssertEqual(s.score, 31)
        XCTAssertEqual(s.parts.map(\.value), [67, 49, 0, 0, 0, 2])

        var m = today
        m.sleep = sl
        let daily = DailyScores(date: day, metrics: m, sleep: s, activity: a, readiness: r, hypnogram: sl.stages)
        let ins = Scores.insights(daily, sleepRecord: sl)
        // 10 hours asleep: no "Aim for an earlier bedtime tonight." after a night over 9 hours.
        XCTAssertEqual(ins.sleep, "10h 00m asleep. Held back by little deep sleep (0 min) and low REM (0 min).")
        XCTAssertEqual(ins.readiness, "Take it a bit easier today. Weakest contributor: skin temperature (0).")
        XCTAssertEqual(ins.activity, "12,345 steps: the Activity score's steps part is full.")
    }

    func testNoStagesNoScore() {
        let t = WallMinute(iso: "2026-01-01T00:00")!
        XCTAssertEqual(Scores.sleepScore(SleepRecord(start: t, end: t, stages: [])), .empty)
        XCTAssertEqual(Scores.sleepScore(nil), .empty)
        XCTAssertEqual(Scores.activityScore(DayMetrics(date: t.ringDay)), .empty)
    }

    func testNoteWithNoData() {
        let b = MorningNote.compute(today: RingDay(iso: "2026-01-01")!) { DayMetrics(date: $0) }
        XCTAssertEqual(b.facts.lastNight, "missing")
        XCTAssertEqual(b.facts.dataStage, "learning")
        XCTAssertEqual(b.facts.stepsYesterday, "not recorded")
        XCTAssertEqual(MorningNote.plainText(b), "The ring sent no sleep record for last night. If you wore it, the "
            + "record may still arrive with a later sync.")
        XCTAssertEqual(MorningNote.fixedSentence(b), "The ring is still learning your normal: it has no nights from "
            + "the last four weeks. Comparisons with your usual start once there are 7 nights before last night, "
            + "and settle at 14.")
        XCTAssertEqual(MorningNote.bodySentence(b), "")
    }

    /// Issue 146: the overview carries the latest reading's own charging state and minute, so the phone's
    /// evening reminder never reads it from the label's text.
    func testBatteryOverviewCarriesTheLatestChargingState() {
        let t = { WallMinute(iso: $0)! }
        let readings = [BatteryReading(time: t("2026-01-10T19:00"), percent: 14, charging: false),
                        BatteryReading(time: t("2026-01-10T19:40"), percent: 13, charging: true),
                        BatteryReading(time: t("2026-01-10T21:00"), percent: 60, charging: nil)]
        let at1950 = BatteryOverview.compute(readings: readings, since: t("2026-01-09T00:00"), now: t("2026-01-10T19:50"))
        XCTAssertEqual(at1950.lastCharging, true)
        XCTAssertEqual(at1950.lastReadingTime, t("2026-01-10T19:40"))
        XCTAssertEqual(at1950.label, "13%")   // the label holds no charging word to read
        let later = BatteryOverview.compute(readings: readings, since: t("2026-01-09T00:00"), now: t("2026-01-10T22:00"))
        XCTAssertNil(later.lastCharging)      // the latest reading did not say
        XCTAssertEqual(later.lastReadingTime, t("2026-01-10T21:00"))
        let none = BatteryOverview.compute(readings: [], since: t("2026-01-09T00:00"), now: t("2026-01-10T22:00"))
        XCTAssertNil(none.lastCharging)
        XCTAssertNil(none.lastReadingTime)
    }

    /// "charge soon" beside the chart's last level only when the warning is about that very reading.
    func testChargeSoonGoesWithTheLevelShown() {
        let t = { WallMinute(iso: $0)! }
        func shown(_ readings: [BatteryReading]) -> (level: Double?, warn: Bool, hint: Bool) {
            let b = BatteryOverview.compute(readings: readings, since: t("2026-01-09T00:00"), now: t("2026-01-10T10:00"))
            return (b.levels.last?.percent, b.projection.warn, b.chargeSoonAtLastLevel)
        }
        func at(_ iso: String, _ percent: Int?, _ charging: Bool?) -> BatteryReading {
            BatteryReading(time: t(iso), percent: percent, charging: charging)
        }
        let nine = "2026-01-10T09:00"
        XCTAssertTrue(shown([at(nine, 25, false)]) == (25, true, true))
        XCTAssertTrue(shown([at(nine, 25, nil)]) == (25, true, true))
        XCTAssertTrue(shown([at(nine, 26, false)]) == (26, false, false))
        // Two sources at the same time, in both orders: the chart shows the last, the warning is about the first.
        XCTAssertTrue(shown([at(nine, 25, false), at(nine, 26, false)]) == (26, true, false))
        XCTAssertTrue(shown([at(nine, 26, false), at(nine, 25, false)]) == (25, false, false))
        XCTAssertTrue(shown([at(nine, 25, false), at(nine, 25, false)]) == (25, true, true))
        // On the charger, said by either of them.
        XCTAssertTrue(shown([at(nine, 25, true)]) == (25, true, false))
        XCTAssertTrue(shown([at(nine, 25, false), at(nine, 25, true)]) == (25, true, false))
        XCTAssertTrue(shown([at(nine, 25, true), at(nine, 25, false)]) == (25, true, false))
        // A third one with no level must not hide it, wherever it sorts; one from an earlier minute doesn't count.
        XCTAssertTrue(shown([at(nine, 25, false), at(nine, 25, true), at(nine, nil, false)]) == (25, true, false))
        XCTAssertTrue(shown([at(nine, 25, false), at(nine, nil, true), at(nine, nil, false)]) == (25, true, false))
        XCTAssertTrue(shown([at("2026-01-10T08:59", 25, true), at(nine, 25, false)]) == (25, true, true))
        // The latest reading has no level: the chart's last point is an older one.
        XCTAssertFalse(shown([at("2026-01-10T08:00", 20, false), at(nine, nil, false)]).hint)
        XCTAssertTrue(shown([]) == (nil, false, false))
    }

    func testBatteryEdgeCases() {
        XCTAssertEqual(BatteryStats.projection([], now: WallMinute(iso: "2026-01-01T08:00")!), .unavailable)
        XCTAssertTrue(BatteryStats.drainRates([]).isEmpty)
        XCTAssertEqual(BatteryStats.levelLabel(nil), "unknown")
        XCTAssertEqual(BatteryStats.levelLabel(5), "very low")
        XCTAssertEqual(BatteryStats.levelLabel(6), "6%")
        XCTAssertTrue(BatteryStats.nights([]).isEmpty)
    }

    // MARK: Nights (values from battery_stats.py, tests/test_battery_stats.py)

    func testBatteryNightFromTheLastEveningToTheFirstMorningReading() {
        // 92% at 22:41 to 55% at 07:35: 37% over 8 h 54 min; the 19:05 and 09:00 readings are not the night's
        let got = BatteryStats.nights([reading("2026-04-13T19:05", 99), reading("2026-04-13T22:41", 92),
                                       reading("2026-04-14T07:35", 55), reading("2026-04-14T09:00", 52)])
        XCTAssertEqual(got, [BatteryNight(day: RingDay(iso: "2026-04-14")!, start: WallMinute(iso: "2026-04-13T22:41")!,
                                          startPercent: 92, end: WallMinute(iso: "2026-04-14T07:35")!, endPercent: 55,
                                          percentPerHour: 4.16, reason: nil)])
    }

    func testBatteryNightReasons() {
        // on the charger in the morning: listed, no rate
        let charged = BatteryStats.nights([reading("2026-04-13T22:00", 90), reading("2026-04-14T07:00", 100, charging: true)])
        XCTAssertEqual(charged.map(\.reason), ["charging"])
        XCTAssertEqual(charged.map(\.percentPerHour), [nil])
        // 29 minutes after a charging reading: no rate; 30 minutes: 1% an hour
        XCTAssertEqual(BatteryStats.nights([reading("2026-04-13T21:31", 100, charging: true), reading("2026-04-13T22:00", 99),
                                            reading("2026-04-14T07:00", 90)]).map(\.reason), ["after-charge"])
        XCTAssertEqual(BatteryStats.nights([reading("2026-04-13T21:30", 100, charging: true), reading("2026-04-13T22:00", 99),
                                            reading("2026-04-14T07:00", 90)]).map(\.percentPerHour), [1.0])
    }

    func testBatteryNightMorningStartsAt0400() {
        // 03:59 is still the evening: no night; 04:00 is the morning: exactly 6 hours, 1% an hour
        XCTAssertTrue(BatteryStats.nights([reading("2026-04-13T22:00", 90), reading("2026-04-14T03:59", 85)]).isEmpty)
        let edge = BatteryStats.nights([reading("2026-04-13T22:00", 90), reading("2026-04-14T04:00", 84)])
        XCTAssertEqual(edge.map(\.day.iso), ["2026-04-14"])
        XCTAssertEqual(edge.map(\.percentPerHour), [1.0])
        // 12:01 belongs to no night
        XCTAssertTrue(BatteryStats.nights([reading("2026-04-13T23:00", 90), reading("2026-04-14T12:01", 77)]).isEmpty)
    }

    // MARK: "Charge soon" (values from battery_stats.py, tests/test_battery_stats.py)

    private func reading(_ iso: String, _ percent: Int?, charging: Bool = false) -> BatteryReading {
        BatteryReading(time: WallMinute(iso: iso)!, percent: percent, charging: charging)
    }

    func testAFullRingThatDrainsFastDoesNotWarn() {
        // 100% right after a charge, about 4.7% an hour over the last 48 hours: 21 hours left, no warning
        // (the old 30-hour rule said "Charge soon" on a full ring).
        let readings = [reading("2026-01-09T02:00", 100, charging: true),
                        reading("2026-01-09T05:00", 90), reading("2026-01-09T08:00", 76),
                        reading("2026-01-09T11:00", 62), reading("2026-01-09T14:00", 48),
                        reading("2026-01-09T17:00", 34), reading("2026-01-09T20:00", 20),
                        reading("2026-01-10T02:00", 100, charging: true), reading("2026-01-10T08:00", 100)]
        let p = BatteryStats.projection(readings, now: WallMinute(iso: "2026-01-10T08:00")!)
        XCTAssertEqual(p, BatteryProjection(ratePercentPerHour: 4.67, hoursLeft: 21.4, daysLeft: 0.9, warn: false))
    }

    func testWarnsAt25PercentOrUnder12HoursLeft() {
        let now = WallMinute(iso: "2026-01-10T18:00")!
        // 25% at 0.5% an hour: 50 hours left, warns on the level
        XCTAssertEqual(BatteryStats.projection([reading("2026-01-10T08:00", 30), reading("2026-01-10T18:00", 25)], now: now),
                       BatteryProjection(ratePercentPerHour: 0.5, hoursLeft: 50.0, daysLeft: 2.1, warn: true))
        XCTAssertFalse(BatteryStats.projection([reading("2026-01-10T08:00", 31), reading("2026-01-10T18:00", 26)],
                                               now: now).warn)
        // 60% at 6% an hour: 10 hours left, warns on the time; 12 hours exactly does not
        let soon = WallMinute(iso: "2026-01-10T10:00")!
        XCTAssertEqual(BatteryStats.projection([reading("2026-01-10T07:00", 78), reading("2026-01-10T10:00", 60)], now: soon),
                       BatteryProjection(ratePercentPerHour: 6.0, hoursLeft: 10.0, daysLeft: 0.4, warn: true))
        let twelve = BatteryStats.projection([reading("2026-01-10T07:00", 75), reading("2026-01-10T10:00", 60)], now: soon)
        XCTAssertEqual(twelve.hoursLeft, 12.0)
        XCTAssertFalse(twelve.warn)
    }

    /// A new ring's first two syncs, as seen on a real one: 2% less in 2 minutes isn't 60% an hour.
    func testAFewMinutesOfReadingsGiveNoEstimate() {
        let start = [reading("2026-01-10T08:00", 93), reading("2026-01-10T08:02", 91)]
        XCTAssertEqual(BatteryStats.projection(start, now: WallMinute(iso: "2026-01-10T08:02")!), .unavailable)
        XCTAssertEqual(BatteryStats.projection([reading("2026-01-10T08:00", 90), reading("2026-01-10T10:59", 80)],
                                               now: WallMinute(iso: "2026-01-10T11:00")!), .unavailable)
        XCTAssertEqual(BatteryStats.projection([reading("2026-01-10T08:00", 90), reading("2026-01-10T11:00", 84)],
                                               now: WallMinute(iso: "2026-01-10T11:00")!).ratePercentPerHour, 2.0)
    }

    func testLowLevelWarnsWithoutAnEstimate() {
        let now = WallMinute(iso: "2026-01-10T08:00")!
        XCTAssertEqual(BatteryStats.projection([reading("2026-01-10T08:00", 20)], now: now),
                       BatteryProjection(ratePercentPerHour: nil, hoursLeft: nil, daysLeft: nil, warn: true))
        XCTAssertEqual(BatteryStats.projection([reading("2026-01-10T08:00", 20, charging: true)], now: now),
                       BatteryProjection(ratePercentPerHour: nil, hoursLeft: nil, daysLeft: nil, warn: true))
        XCTAssertEqual(BatteryStats.projection([reading("2026-01-10T08:00", 30, charging: true)], now: now), .unavailable)
        XCTAssertEqual(BatteryStats.projection([reading("2026-01-10T08:00", nil)], now: now), .unavailable)
        XCTAssertFalse(BatteryStats.shouldWarn(nil, hoursLeft: 1))
        XCTAssertFalse(BatteryStats.shouldWarn(reading("2026-01-10T08:00", nil), hoursLeft: 1))
        XCTAssertTrue(BatteryStats.shouldWarn(reading("2026-01-10T08:00", 25), hoursLeft: nil))
        XCTAssertFalse(BatteryStats.shouldWarn(reading("2026-01-10T08:00", 100), hoursLeft: 21.3))
        XCTAssertTrue(BatteryStats.shouldWarn(reading("2026-01-10T08:00", 100), hoursLeft: 11.9))
    }

    // MARK: Readiness's normal range (values from scores.py, docs/SCORES.md worked examples)

    func nights(_ today: Double?, _ recent: [Double?], _ base: [Double?]) -> [Double?] {
        precondition(recent.count == 6 && base.count == 28)
        return [today] + recent + base
    }

    func testWorkedExamples() {
        let alternate: (Double, Double) -> [Double?] = { a, b in (0..<28).map { $0 % 2 == 0 ? a : b } }
        let r = Scores.normalRange(.restingHR, nights: nights(57, [56, 58, 57, 56, 58, 57], alternate(52, 56)))
        XCTAssertEqual(r.state, .above)
        XCTAssertEqual(r.recentNights, 7)
        XCTAssertEqual(r.baselineNights, 28)
        XCTAssertEqual(r.mean, 54.0)
        XCTAssertEqual(r.sd, 2.0367003088692623)
        XCTAssertEqual(r.half, 1.0183501544346312)
        XCTAssertEqual(r.points, 61.081169636282006)
        XCTAssertEqual(r.avg7, 57.0)
        XCTAssertEqual(Scores.rangeText(.restingHR, r),
                       "Slightly above your usual range \u{00B7} 7-night average 57.0 bpm (usual 53.0\u{2013}55.0)")

        let h = Scores.normalRange(.hrv, nights: nights(36, [35, 38, 37, 34, 36, 35], alternate(40, 50)))
        XCTAssertEqual(h.state, .below)
        XCTAssertEqual(h.mean ?? 0, 3.800451229771041, accuracy: 1e-12)
        XCTAssertEqual(h.sd ?? 0, 0.11361913497095874, accuracy: 1e-12)
        XCTAssertEqual(h.points ?? 0, 42.01715912347761, accuracy: 1e-9)
        XCTAssertEqual(h.avg7 ?? 0, 35.83563024467986, accuracy: 1e-9)
        XCTAssertEqual(Scores.rangeText(.hrv, h),
                       "Below your usual range \u{00B7} 7-night average 35.8 ms (usual 42.3\u{2013}47.3)")

        let day = RingDay(iso: "2026-09-30")!
        let today = DayMetrics(date: day, restingHR: 57, hrvNight: 36)
        let out = Scores.readinessScore(today: today, baseline: Baseline(restingHR: 54, hrvNight: 45, nights: 14),
                                        sleep: 80, previousSteps: nil,
                                        ranges: ReadinessRanges(hrv: h, restingHR: r))
        XCTAssertEqual(out.part("resting_hr"), 61)
        XCTAssertEqual(out.part("hrv"), 42)
        XCTAssertEqual(out.ranges?.hrv.method, .normalRange)
        XCTAssertEqual(out.ranges?.restingHR.method, .normalRange)
        let daily = DailyScores(date: day, metrics: today, sleep: .empty, activity: .empty, readiness: out,
                                hypnogram: [])
        XCTAssertEqual(Scores.insights(daily, sleepRecord: nil).readiness, "Take it a bit easier today. Your "
            + "7-night HRV average is below your usual range, and your resting heart rate average is above it.")
    }

    /// No value, 0, a negative value or one that is not finite is a missing night: `log` never sees it.
    func testMissingNights() {
        let bads: [Double?] = [nil, 0, -0.0, -5, Double.nan, Double.infinity, -Double.infinity]
        for bad in bads {
            XCTAssertNil(Scores.rangeValue(.hrv, bad), "\(String(describing: bad))")
            XCTAssertNil(Scores.rangeValue(.restingHR, bad), "\(String(describing: bad))")
            for kind in NormalRangeKind.allCases {
                let s = Scores.normalRange(kind, nights: nights(bad, Array(repeating: Double?(45), count: 6),
                                                                Array(repeating: Double?(45), count: 28)))
                XCTAssertEqual(s.state, .missing)
                XCTAssertNil(s.points)
                XCTAssertNil(Scores.rangeText(kind, s))
            }
            // inside the windows, they are simply not counted
            let s = Scores.normalRange(.hrv, nights: nights(45, [bad, 45, 45, 45, 45, 45],
                                                            [bad] + Array(repeating: Double?(45), count: 27)))
            XCTAssertEqual(s.recentNights, 6)
            XCTAssertEqual(s.baselineNights, 27)
            XCTAssertEqual(s.state, .within)
        }
        let day = RingDay(iso: "2026-09-30")!
        let missing = NormalRangeStatus(state: .missing, recentNights: 0, baselineNights: 28)
        let out = Scores.readinessScore(today: DayMetrics(date: day, restingHR: 0, hrvNight: Double.nan),
                                        baseline: Baseline(restingHR: 54, hrvNight: 45, nights: 14),
                                        sleep: 80, previousSteps: nil,
                                        ranges: ReadinessRanges(hrv: missing, restingHR: missing))
        XCTAssertEqual(out.parts.map(\.name), ["sleep"])
        XCTAssertNil(out.ranges?.hrv.method)
    }

    func testLearningUsesTheFourteenDayBaselineAndSaysSo() {
        let day = RingDay(iso: "2026-09-30")!
        let base12: [Double?] = Array(repeating: Double?(54), count: 12) + Array(repeating: Double?.none, count: 16)
        let learning = Scores.normalRange(.restingHR, nights: nights(58, Array(repeating: Double?(56), count: 6), base12))
        XCTAssertEqual(learning.state, .learning)
        let today = DayMetrics(date: day, restingHR: 58, hrvNight: 45)
        let base = Baseline(restingHR: 54, hrvNight: 45, nights: 14)
        let v1 = Scores.readinessScore(today: today, baseline: base, sleep: 80, previousSteps: nil)
        XCTAssertNil(v1.ranges)
        let out = Scores.readinessScore(today: today, baseline: base, sleep: 80, previousSteps: nil,
                                        ranges: ReadinessRanges(hrv: learning, restingHR: learning))
        XCTAssertEqual(out.parts, v1.parts)
        XCTAssertEqual(out.ranges?.restingHR.method, .fourteenDay)
        XCTAssertEqual(Scores.rangeText(.restingHR, out.ranges?.restingHR), "Learning your usual range: 19 of 28 "
            + "nights. Until then this compares last night with your 14-day average.")
        let noBase = Scores.readinessScore(today: today, baseline: Baseline(), sleep: 80, previousSteps: nil,
                                           ranges: ReadinessRanges(hrv: learning, restingHR: learning))
        XCTAssertNil(noBase.ranges?.restingHR.method)
        XCTAssertEqual(Scores.rangeText(.restingHR, noBase.ranges?.restingHR),
                       "Learning your usual range: 19 of 28 nights.")
    }

    /// A flagged range or the morning note's body rule caps Readiness's first sentence at
    /// `readinessCapped` (scores.insights; docs/SCORES.md D5 and D9). Below 85 nothing changes.
    func testCappedReadinessLine() {
        let day = RingDay(iso: "2026-09-30")!
        let within = NormalRangeStatus(state: .within, recentNights: 7, baselineNights: 28)
        let below = NormalRangeStatus(state: .below, recentNights: 7, baselineNights: 28)
        func line(_ score: Int, hrv: NormalRangeStatus, body: Bool) -> String {
            let r = ReadinessScore(score: score,
                                   parts: [ScorePart(name: "resting_hr", value: 100), ScorePart(name: "hrv", value: 92),
                                           ScorePart(name: "sleep", value: 95)],
                                   calibrating: false, nights: 14,
                                   ranges: ReadinessRanges(hrv: hrv, restingHR: within))
            let daily = DailyScores(date: day, metrics: DayMetrics(date: day), sleep: .empty, activity: .empty,
                                    readiness: r, hypnogram: [])
            return Scores.insights(daily, sleepRecord: nil, bodySignals: body).readiness
        }
        XCTAssertEqual(Scores.readinessCapped, "Go steady today: normal day, don't overreach.")
        XCTAssertEqual(line(96, hrv: within, body: false), "Good to go. Weakest contributor: HRV balance (92).")
        XCTAssertEqual(line(96, hrv: within, body: true),
                       "Go steady today: normal day, don't overreach. Weakest contributor: HRV balance (92).")
        XCTAssertEqual(line(96, hrv: below, body: false),
                       "Go steady today: normal day, don't overreach. Your 7-night HRV average is below your usual range.")
        XCTAssertEqual(line(80, hrv: within, body: true),
                       "Fair: normal day, don't overreach. Weakest contributor: HRV balance (92).")
        XCTAssertEqual(line(60, hrv: within, body: true),
                       "Take it a bit easier today. Weakest contributor: HRV balance (92).")
    }

    /// A Below or Above line never prints the average on its edge: the edge moves towards the inside of
    /// the range, and if that is not enough the average moves away from it (scores.range_text).
    func testRangeTextPrintsTheAverageApartFromItsEdge() {
        func text(_ kind: NormalRangeKind, _ state: NormalRangeState, _ avg7: Double, _ low: Double,
                  _ high: Double) -> String? {
            Scores.rangeText(kind, NormalRangeStatus(state: state, method: .normalRange, recentNights: 7,
                                                     baselineNights: 28, avg7: avg7, low: low, high: high))
        }
        XCTAssertEqual(text(.hrv, .below, 35.84, 42.2534, 47.34),
                       "Below your usual range \u{00B7} 7-night average 35.8 ms (usual 42.3\u{2013}47.3)")
        XCTAssertEqual(text(.restingHR, .below, 54.66, 54.71, 56.8),
                       "Slightly below your usual range \u{00B7} 7-night average 54.7 bpm (usual 54.8\u{2013}56.8)")
        XCTAssertEqual(text(.hrv, .above, 47.28, 42.5, 47.27),
                       "Above your usual range \u{00B7} 7-night average 47.3 ms (usual 42.5\u{2013}47.2)")
        XCTAssertEqual(text(.restingHR, .above, 55.02, 53.0, 55.0),
                       "Slightly above your usual range \u{00B7} 7-night average 55.1 bpm (usual 53.0\u{2013}55.0)")
        XCTAssertEqual(text(.hrv, .below, 42.47, 42.4958, 47.34),
                       "Below your usual range \u{00B7} 7-night average 42.4 ms (usual 42.5\u{2013}47.3)")
        XCTAssertEqual(text(.hrv, .within, 42.26, 42.2534, 47.34),
                       "Within your usual range \u{00B7} 7-night average 42.3 ms (usual 42.3\u{2013}47.3)")
        XCTAssertEqual(Scores.tenth(42.3, -1), "42.3")
        XCTAssertEqual(Scores.tenth(42.26, -1), "42.2")
        XCTAssertEqual(Scores.tenth(42.21, 1), "42.3")
    }

    func testDailyReadsTheDayAndThe34Before() {
        let day = RingDay(iso: "2026-09-30")!
        var seen: [RingDay] = []
        let r = Scores.daily(day: day) { d in
            seen.append(d)
            return DayMetrics(date: d, restingHR: 54, hrvNight: 45)
        }
        XCTAssertEqual(seen, (0...34).compactMap { day.adding(days: -$0) })
        XCTAssertEqual(r.readiness.ranges?.hrv.state, .within)
        XCTAssertEqual(r.readiness.ranges?.restingHR.state, .within)
        XCTAssertEqual(r.readiness.part("hrv"), 100)
    }

    /// Every sentence RingScores can show uses wellness wording.
    func testWellnessWordingOnly() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/RingScores")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".swift") }
        XCTAssertFalse(files.isEmpty)
        let banned = ["diagnos", "disease", "illness", "treat", "symptom", "medical advice", "sick"]
        for f in files {
            let text = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8).lowercased()
            for word in banned { XCTAssertFalse(text.contains(word), "\(f) contains \(word)") }
        }
    }

    func testBatteryReadingsPreserveSecondPrecision() {
        let charge = BatteryReading(second: WallSecond(iso: "2026-04-13T21:30:30")!, percent: 100, charging: true)
        let start = BatteryReading(second: WallSecond(iso: "2026-04-13T22:00:00")!, percent: 95, charging: false)
        let end = BatteryReading(second: WallSecond(iso: "2026-04-14T07:00:00")!, percent: 86, charging: false)
        // 29m 30s after the charging reading: still within the 30-minute after-charge window.
        let nights = BatteryStats.nights([charge, start, end])
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights[0].reason, "after-charge")
        XCTAssertNil(nights[0].percentPerHour)
    }

    func testOversleepInsightLabelsLongNight() {
        let day = RingDay(iso: "2026-11-15")!
        let start = WallMinute(iso: "2026-11-14T20:30")!
        let stages = [
            SleepStage(start: start, stage: "light", minutes: 360),
            SleepStage(start: start.adding(minutes: 360)!, stage: "deep", minutes: 130),
            SleepStage(start: start.adding(minutes: 490)!, stage: "rem", minutes: 140),
            SleepStage(start: start.adding(minutes: 630)!, stage: "awake", minutes: 10),
        ]
        let record = SleepRecord(start: start, end: start.adding(minutes: 640)!, stages: stages)
        let sleep = Scores.sleepScore(record)
        let daily = DailyScores(date: day, metrics: DayMetrics(date: day, sleep: record),
                                sleep: sleep, activity: .empty,
                                readiness: ReadinessScore(score: nil, parts: [], calibrating: true, nights: 0),
                                hypnogram: stages)
        let line = Scores.insights(daily, sleepRecord: record).sleep
        XCTAssertTrue(line.contains("long night (10h 30m vs 7\u{2013}9h target)"), line)
        XCTAssertFalse(line.contains("short night"), line)
        XCTAssertFalse(line.contains("earlier bedtime"), line)
    }

    /// The same nights as tests/test_dashboard.py's test of the same rule, with the same lines.
    func testNoEarlierBedtimeAfterANightOverNineHours() {
        let day = RingDay(iso: "2026-11-15")!
        func night(_ start: String, light: Int, deep: Int, rem: Int) -> (line: String, hint: BedtimeHint) {
            let from = WallMinute(iso: start)!
            var stages: [SleepStage] = [], t = from
            for (stage, m) in [("light", light), ("deep", deep), ("rem", rem), ("awake", 10)] {
                stages.append(SleepStage(start: t, stage: stage, minutes: m))
                t = t.adding(minutes: m)!
            }
            let record = SleepRecord(start: from, end: t, stages: stages)
            let sleep = Scores.sleepScore(record)
            let daily = DailyScores(date: day, metrics: DayMetrics(date: day, sleep: record), sleep: sleep,
                                    activity: .empty,
                                    readiness: ReadinessScore(score: nil, parts: [], calibrating: true, nights: 0),
                                    hypnogram: stages)
            return (Scores.insights(daily, sleepRecord: record).sleep,
                    Scores.bedtimeHint(noteSuggestion: "none", sleep: sleep, sleepRecord: record))
        }
        // Too long, and its REM share is low as well (95 minutes of 10 h 05 m): no last sentence, no hint.
        let long = night("2026-11-14T21:00", light: 380, deep: 130, rem: 95)
        XCTAssertEqual(long.line, "10h 05m asleep. Held back by long night (10h 05m vs 7\u{2013}9h target) "
            + "and low REM (95 min).")
        XCTAssertEqual(long.hint, BedtimeHint.none)
        // One minute over 9 hours with low REM only: the line names the REM and stops there.
        let over = night("2026-11-14T22:00", light: 371, deep: 120, rem: 50)
        XCTAssertEqual(over.line, "9h 01m asleep. Held back by low REM (50 min).")
        XCTAssertEqual(over.hint, BedtimeHint.none)
        // Exactly 9 hours: the last sentence and the hint are there, as on any shorter night.
        let nine = night("2026-11-14T22:00", light: 370, deep: 120, rem: 50)
        XCTAssertEqual(nine.line, "9h 00m asleep. Held back by low REM (50 min). Aim for an earlier bedtime tonight.")
        XCTAssertEqual(nine.hint, .earlier)
    }
}
