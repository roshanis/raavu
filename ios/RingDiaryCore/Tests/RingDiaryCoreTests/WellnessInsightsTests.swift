import Foundation
import XCTest
@testable import RingDiaryCore

final class WellnessInsightsTests: XCTestCase {
    // MARK: - Data coverage calendar

    func testCoverageCalendarIdentifiesRecordedPartialAndMissingCells() {
        // 2026-11-15 is a Sunday; 7-day window is Mon 2026-11-09 .. Sun 2026-11-15
        let days = [
            CoverageDayInput(iso: "2026-11-09", sleepMinutes: 450, hasSleepScore: true, restingHR: 56, hrv: 44, steps: 8200, temperature: 36.2),
            CoverageDayInput(iso: "2026-11-10", sleepMinutes: 440, hasSleepScore: true, restingHR: 55, hrv: 46, steps: 9100, temperature: 36.3),
            CoverageDayInput(iso: "2026-11-11", sleepMinutes: 120, hasSleepScore: false, restingHR: nil, hrv: nil, steps: 0, temperature: nil),
            CoverageDayInput(iso: "2026-11-12", sleepMinutes: 460, hasSleepScore: true, restingHR: 57, hrv: 42, steps: 7500, temperature: 36.2),
            CoverageDayInput(iso: "2026-11-13", sleepMinutes: 430, hasSleepScore: true, restingHR: 58, hrv: nil, steps: 10200, temperature: 36.1),
            CoverageDayInput(iso: "2026-11-14", sleepMinutes: 480, hasSleepScore: true, restingHR: 54, hrv: 50, steps: 11000, temperature: 36.2),
            CoverageDayInput(iso: "2026-11-15", sleepMinutes: 470, hasSleepScore: true, restingHR: 55, hrv: 48, steps: 6400, temperature: 36.2),
        ]

        let grid = DataCoverageCalendar.build(days: days, throughISO: "2026-11-15", windowDays: 7)
        XCTAssertEqual(grid.dayHeaders.map(\.weekdayShort), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(grid.totalCells, 35)
        XCTAssertEqual(grid.recordedCount, 29) // Wed missed 5 (2 partial, 3 missing), Fri missed HRV
        XCTAssertEqual(grid.coveragePercent, 83)

        let sleepRow = grid.rows.first { $0.metric == .sleep }!
        XCTAssertEqual(sleepRow.cells[0].state, .recorded)
        XCTAssertEqual(sleepRow.cells[2].state, .partial)
        XCTAssertTrue(sleepRow.cells[2].explanation.contains("partial record"))

        let stepsRow = grid.rows.first { $0.metric == .steps }!
        XCTAssertEqual(stepsRow.cells[2].state, .partial) // 0 steps = partial/not worn

        let hrvRow = grid.rows.first { $0.metric == .hrv }!
        XCTAssertEqual(hrvRow.cells[2].state, .missing)
        XCTAssertEqual(hrvRow.cells[4].state, .missing)
        XCTAssertFalse(grid.summaryLine.contains("\u{2014}"))
    }

    func testCoverageCalendarExplanationsFollowPassedLocaleDateOrder() {
        let day = CoverageDayInput(
            iso: "2026-11-16",
            sleepMinutes: 450,
            hasSleepScore: true,
            restingHR: 56,
            hrv: 44,
            steps: 8200,
            temperature: 36.2
        )
        let usGrid = DataCoverageCalendar.build(
            days: [day],
            throughISO: "2026-11-16",
            windowDays: 1,
            units: .metric,
            locale: Locale(identifier: "en-US")
        )
        let gbGrid = DataCoverageCalendar.build(
            days: [day],
            throughISO: "2026-11-16",
            windowDays: 1,
            units: .metric,
            locale: Locale(identifier: "en-GB")
        )
        let usSleep = usGrid.rows.first { $0.metric == .sleep }!.cells[0].explanation
        let gbSleep = gbGrid.rows.first { $0.metric == .sleep }!.cells[0].explanation
        XCTAssertTrue(usSleep.contains("Nov 16"), "Expected US date order in: \(usSleep)")
        XCTAssertTrue(gbSleep.contains("16 Nov"), "Expected GB date order in: \(gbSleep)")
        XCTAssertNotEqual(usSleep, gbSleep)
    }

    // MARK: - Time-of-day step pace

    func testStepPaceMatchesWeekdaysAndProjectsEndOfDay() throws {
        // 2026-11-13 is a Friday (weekday)
        func makeHourly(morningPerHour: Int, afternoonPerHour: Int) -> [Int] {
            var h = [Int](repeating: 0, count: 24)
            for hr in 7...10 { h[hr] = morningPerHour }      // 4 hours up through 10:00
            for hr in 11...20 { h[hr] = afternoonPerHour }   // 10 hours after 10:00
            return h
        }

        // 4 prior weekdays: 2,200 by 10:00 + 6,400 after 10:00 = 8,600 total
        let weekdays = ["2026-11-09", "2026-11-10", "2026-11-11", "2026-11-12"].map {
            HourlyStepDay(iso: $0, hourly: makeHourly(morningPerHour: 550, afternoonPerHour: 640))
        }
        // Weekend days with very different schedule should not skew Friday's weekday comparison
        let weekends = ["2026-11-07", "2026-11-08"].map {
            HourlyStepDay(iso: $0, hourly: makeHourly(morningPerHour: 50, afternoonPerHour: 1200))
        }

        let todayHourly = makeHourly(morningPerHour: 710, afternoonPerHour: 0) // 2,840 by 10:00
        let pace = try XCTUnwrap(StepPaceComparison.compute(
            todayISO: "2026-11-13",
            todayHourly: todayHourly,
            throughHour: 10,
            history: weekdays + weekends
        ))
        XCTAssertTrue(pace.matchedDayType)
        XCTAssertFalse(pace.isWeekend)
        XCTAssertEqual(pace.sampleDays, 4)
        XCTAssertEqual(pace.stepsSoFar, 2840)
        XCTAssertEqual(pace.usualByNow, 2200)
        XCTAssertEqual(pace.delta, 640)
        XCTAssertEqual(pace.projectedTotal, 9200) // 2840 + 6400 = 9240 -> rounded to 9,200
        XCTAssertTrue(pace.summaryLine.contains("640 steps ahead of your usual weekday pace"), pace.summaryLine)
        XCTAssertTrue(pace.summaryLine.contains("~9,200 steps"), pace.summaryLine)
        XCTAssertFalse(pace.summaryLine.contains("\u{2014}"))

        // Early morning (04:00) or too few baseline days returns nil
        XCTAssertNil(StepPaceComparison.compute(todayISO: "2026-11-13", todayHourly: todayHourly, throughHour: 4, history: weekdays))
        XCTAssertNil(StepPaceComparison.compute(todayISO: "2026-11-13", todayHourly: todayHourly, throughHour: 10, history: Array(weekdays.prefix(2))))
    }

    // MARK: - Weekend vs weekday sleep

    func testWeekendSleepHandlesMidnightWrapAndShiftSummary() throws {
        // Mon-Fri wake days: bed 23:15 (1395), wake 06:30 (390), 408 min asleep
        // Sat-Sun wake days: bed 00:30 (30), wake 08:15 (495), 450 min asleep
        let days = [
            SleepTimingDay(iso: "2026-11-09", bedtimeMinute: 23 * 60 + 15, wakeMinute: 6 * 60 + 30, inBedMinutes: 435, asleepMinutes: 408),
            SleepTimingDay(iso: "2026-11-10", bedtimeMinute: 23 * 60 + 10, wakeMinute: 6 * 60 + 25, inBedMinutes: 435, asleepMinutes: 405),
            SleepTimingDay(iso: "2026-11-11", bedtimeMinute: 23 * 60 + 20, wakeMinute: 6 * 60 + 35, inBedMinutes: 435, asleepMinutes: 410),
            SleepTimingDay(iso: "2026-11-12", bedtimeMinute: 23 * 60 + 15, wakeMinute: 6 * 60 + 30, inBedMinutes: 435, asleepMinutes: 409),
            SleepTimingDay(iso: "2026-11-13", bedtimeMinute: 23 * 60 + 15, wakeMinute: 6 * 60 + 30, inBedMinutes: 435, asleepMinutes: 408),
            SleepTimingDay(iso: "2026-11-14", bedtimeMinute: 0 * 60 + 30, wakeMinute: 8 * 60 + 15, inBedMinutes: 465, asleepMinutes: 450),
            SleepTimingDay(iso: "2026-11-15", bedtimeMinute: 0 * 60 + 30, wakeMinute: 8 * 60 + 15, inBedMinutes: 465, asleepMinutes: 450),
        ]

        let summary = try XCTUnwrap(WeekendSleepComparison.compute(days: days))
        XCTAssertEqual(summary.weekdayBedtime, "23:15")
        XCTAssertEqual(summary.weekendBedtime, "00:30")
        XCTAssertEqual(summary.weekdayWake, "06:30")
        XCTAssertEqual(summary.weekendWake, "08:15")
        XCTAssertEqual(summary.bedtimeShiftMinutes, 75)   // 1h 15m later across midnight!
        XCTAssertEqual(summary.wakeShiftMinutes, 105)     // 1h 45m later
        XCTAssertEqual(summary.durationShiftMinutes, 42)  // 42m longer
        XCTAssertTrue(summary.usesAsleepMinutes)
        XCTAssertTrue(summary.summaryLine.contains("42\u{00A0}m longer"), summary.summaryLine)
        XCTAssertFalse(summary.summaryLine.contains("0\u{00A0}h"), summary.summaryLine)
        XCTAssertTrue(summary.summaryLine.contains("1\u{00A0}h\u{00A0}45\u{00A0}m later"), summary.summaryLine)
        XCTAssertFalse(summary.summaryLine.contains("\u{2014}"))
        XCTAssertFalse(summary.summaryLine.contains("AM"))
        XCTAssertFalse(summary.summaryLine.contains("PM"))
    }

    func testWeekendSleepSubHourShiftsUseShortMinutesWithoutZeroHours() throws {
        // Mon-Fri: 23:00..06:30 (450m), Sat-Sun: 23:12..07:01 (469m) -> +19m duration, +31m wake
        let days = [
            SleepTimingDay(iso: "2026-11-09", bedtimeMinute: 23 * 60, wakeMinute: 6 * 60 + 30, inBedMinutes: 450, asleepMinutes: 450),
            SleepTimingDay(iso: "2026-11-10", bedtimeMinute: 23 * 60, wakeMinute: 6 * 60 + 30, inBedMinutes: 450, asleepMinutes: 450),
            SleepTimingDay(iso: "2026-11-11", bedtimeMinute: 23 * 60, wakeMinute: 6 * 60 + 30, inBedMinutes: 450, asleepMinutes: 450),
            SleepTimingDay(iso: "2026-11-12", bedtimeMinute: 23 * 60, wakeMinute: 6 * 60 + 30, inBedMinutes: 450, asleepMinutes: 450),
            SleepTimingDay(iso: "2026-11-13", bedtimeMinute: 23 * 60, wakeMinute: 6 * 60 + 30, inBedMinutes: 450, asleepMinutes: 450),
            SleepTimingDay(iso: "2026-11-14", bedtimeMinute: 23 * 60 + 12, wakeMinute: 7 * 60 + 1, inBedMinutes: 469, asleepMinutes: 469),
            SleepTimingDay(iso: "2026-11-15", bedtimeMinute: 23 * 60 + 12, wakeMinute: 7 * 60 + 1, inBedMinutes: 469, asleepMinutes: 469),
        ]

        let summary = try XCTUnwrap(WeekendSleepComparison.compute(days: days))
        XCTAssertEqual(summary.durationShiftMinutes, 19)
        XCTAssertEqual(summary.wakeShiftMinutes, 31)
        XCTAssertEqual(
            summary.summaryLine,
            "On weekends you sleep 19\u{00A0}m longer and wake 31\u{00A0}m later than on weekdays."
        )
        XCTAssertFalse(summary.summaryLine.contains("0\u{00A0}h"))
    }
}
