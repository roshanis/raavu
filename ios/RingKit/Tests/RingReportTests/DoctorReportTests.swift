// RingReportTests: the report's days, summaries, typical sleep times, formats and fixed texts.
// Synthetic data only.
import Foundation
import XCTest
import RingReport
import RingScores
import RingTime

final class DoctorReportTests: XCTestCase {
    private func day(_ iso: String) -> RingDay { RingDay(iso: iso)! }
    private func minute(_ iso: String) -> WallMinute { WallMinute(iso: iso)! }

    func testWindowCoversTheChosenNumberOfDaysEndingOnTheLastDay() {
        for length in ReportLength.allCases {
            let w = ReportWindow(lastDay: day("2026-11-22"), length: length)
            XCTAssertEqual(w.count, length.rawValue)
            XCTAssertEqual(w.days.count, length.rawValue)
            XCTAssertEqual(w.days.last, day("2026-11-22"))
            XCTAssertEqual(w.days.first, w.firstDay)
        }
        XCTAssertEqual(ReportWindow(lastDay: day("2026-11-22"), length: .days30).firstDay, day("2026-10-24"))
        XCTAssertEqual(ReportLength.days90.label, "90 days")
    }

    func testDayFromMetricsKeepsOnlyValidNights() {
        let d = day("2026-11-20")
        func metrics(_ start: String, _ end: String) -> DayMetrics {
            DayMetrics(date: d, steps: 4000, restingHR: 55, hrvNight: 41.5, tempNight: 33.4, spo2Night: 96.5,
                       sleep: SleepRecord(start: minute(start), end: minute(end), stages: []))
        }
        let ok = ReportDay(metrics("2026-11-19T23:00", "2026-11-20T06:30"))
        XCTAssertEqual(ok.night?.minutes, 450)
        XCTAssertEqual(ok.value(.sleep), 450)
        XCTAssertEqual(ok.value(.steps), 4000)
        XCTAssertEqual(ok.value(.hrv), 41.5)
        XCTAssertEqual(ok.value(.spo2), 96.5)
        XCTAssertEqual(ok.value(.skinTemp), 33.4)
        XCTAssertEqual(ok.value(.restingHR), 55)
        // Under 3 hours and over 16 hours: no night, the night readings stay.
        let short = ReportDay(metrics("2026-11-20T03:00", "2026-11-20T05:59"))
        XCTAssertNil(short.night)
        XCTAssertEqual(short.restingHR, 55)
        XCTAssertEqual(short.value(.hrv), 41.5)
        XCTAssertEqual(ReportDay(metrics("2026-11-20T03:00", "2026-11-20T06:00")).night?.minutes, 180)
        XCTAssertNil(ReportDay(metrics("2026-11-19T13:00", "2026-11-20T05:01")).night)
        XCTAssertEqual(ReportDay(metrics("2026-11-19T13:00", "2026-11-20T05:00")).night?.minutes, 960)
        XCTAssertFalse(ReportDay(DayMetrics(date: d)).hasData)
        XCTAssertTrue(ReportDay(DayMetrics(date: d, steps: 0)).hasData)   // zero steps is a reading
    }

    func testSummaryAverageLowestHighestAndDaysWithData() {
        let w = ReportWindow(lastDay: day("2026-11-10"), length: .days30)
        let days = w.days.enumerated().map { i, d in
            ReportDay(date: d, restingHR: i % 3 == 0 ? nil : Double(50 + i % 7))
        }
        let s = ReportSummary(metric: .restingHR, days: days)
        let values = days.compactMap(\.restingHR)
        XCTAssertEqual(s.daysWithData, values.count)
        XCTAssertEqual(s.lowest, values.min())
        XCTAssertEqual(s.highest, values.max())
        XCTAssertEqual(s.average!, values.reduce(0, +) / Double(values.count), accuracy: 1e-9)
        let none = ReportSummary(metric: .hrv, days: days)
        XCTAssertEqual(none.daysWithData, 0)
        XCTAssertNil(none.average)
        XCTAssertNil(none.lowest)
        XCTAssertEqual(none.change, .tooFewDays)
    }

    func testHalvesCompareWithTheAllowanceAndNeedFiveDaysEach() {
        let w = ReportWindow(lastDay: day("2026-11-10"), length: .days30)
        func summary(first: Double, second: Double, firstDays: Int = 15) -> ReportSummary {
            let days = w.days.enumerated().map { i, d in
                ReportDay(date: d, restingHR: i < 15 ? (i < firstDays ? first : nil) : second)
            }
            return ReportSummary(metric: .restingHR, days: days)
        }
        XCTAssertEqual(summary(first: 55, second: 57.9).change, .aboutTheSame)
        XCTAssertEqual(summary(first: 55, second: 58).change, .higher)        // exactly the allowance counts
        XCTAssertEqual(summary(first: 58, second: 55).change, .lower)
        XCTAssertEqual(summary(first: 55, second: 60, firstDays: 4).change, .tooFewDays)
        XCTAssertEqual(summary(first: 55, second: 60, firstDays: 5).change, .higher)
        XCTAssertEqual(HalvesChange.higher.text(.sleep), "Longer in the second half")
        XCTAssertEqual(HalvesChange.lower.text(.steps), "Fewer in the second half")
        XCTAssertEqual(HalvesChange.lower.text(.hrv), "Lower in the second half")
        XCTAssertEqual(HalvesChange.tooFewDays.text(.hrv), "Too few days to compare")
    }

    func testOddWindowGivesTheExtraDayToTheSecondHalf() {
        let days = (0..<11).map { i in
            ReportDay(date: RingDay(daysSince1970: 20000 + i)!, steps: i < 5 ? 1000 : 9000)
        }
        let s = ReportSummary(metric: .steps, days: days)
        XCTAssertEqual(s.firstHalfAverage, 1000)
        XCTAssertEqual(s.secondHalfAverage, 9000)
        XCTAssertEqual(s.change, .higher)
    }

    func testUsualSleepTimesHandleMidnight() {
        func night(_ day: String, _ start: String, _ end: String) -> ReportDay {
            ReportDay(date: self.day(day), night: ReportNight(start: minute(start), end: minute(end)))
        }
        let t = ReportSleepTimes(days: [
            night("2026-11-02", "2026-11-01T23:30", "2026-11-02T07:00"),
            night("2026-11-03", "2026-11-03T00:30", "2026-11-03T08:00"),
        ])!
        XCTAssertEqual(t.bedtime, 0)            // 23:30 and 00:30: the middle is 00:00, not 12:00
        XCTAssertEqual(t.wakeTime, 7 * 60 + 30)
        XCTAssertEqual(t.nights, 2)
        let three = ReportSleepTimes(days: [
            night("2026-11-02", "2026-11-01T22:00", "2026-11-02T06:00"),
            night("2026-11-03", "2026-11-02T23:00", "2026-11-03T06:30"),
            night("2026-11-04", "2026-11-04T01:00", "2026-11-04T09:00"),
            ReportDay(date: day("2026-11-05")),
        ])!
        XCTAssertEqual(three.bedtime, 23 * 60)
        XCTAssertEqual(three.wakeTime, 6 * 60 + 30)
        XCTAssertNil(ReportSleepTimes(days: [ReportDay(date: day("2026-11-05"))]))
    }

    func testReportFillsEveryWindowDayInOrderAndTrimsTheName() {
        let w = ReportWindow(lastDay: day("2026-11-22"), length: .days30)
        let given = [ReportDay(date: day("2026-11-21"), steps: 10), ReportDay(date: day("2026-11-01"), steps: 20),
                     ReportDay(date: day("2026-09-01"), steps: 30)]   // outside the window: dropped
        let r = DoctorReport(window: w, made: minute("2026-11-22T08:00"), name: "  A Person \n", days: given)
        XCTAssertEqual(r.days.map(\.date), w.days)
        XCTAssertEqual(r.daysWithData, 2)
        XCTAssertEqual(r.name, "A Person")
        XCTAssertNil(DoctorReport(window: w, made: r.made, name: "   ", days: []).name)
        XCTAssertNil(DoctorReport(window: w, made: r.made, name: nil, days: []).name)
        XCTAssertTrue(DoctorReport(window: w, made: r.made, name: nil, days: []).isEmpty)
        XCTAssertEqual(DoctorReport(window: w, made: r.made, name: String(repeating: "x", count: 200), days: []).name?.count,
                       DoctorReport.maxNameLength)
        XCTAssertEqual(r.summaries.map(\.metric), ReportMetric.allCases)
        XCTAssertEqual(r.summary(.steps).daysWithData, 2)
        XCTAssertEqual(r.fileStem, "Ring report 2026-10-24 to 2026-11-22")
    }

    func testBuildReadsEachWindowDayOnce() {
        let w = ReportWindow(lastDay: day("2026-11-22"), length: .days60)
        var asked: [RingDay] = []
        let r = DoctorReport.build(window: w, made: minute("2026-11-22T08:00"), name: nil) { d in
            asked.append(d)
            return DayMetrics(date: d, steps: d.day)
        }
        XCTAssertEqual(asked, w.days)
        XCTAssertEqual(r.daysWithData, 60)
        XCTAssertEqual(r.days.last?.steps, 22)
    }

    func testFormats() {
        XCTAssertEqual(ReportFormat.date(day("2026-11-02")), "2 Nov 2026")
        XCTAssertEqual(ReportFormat.shortDate(day("2026-01-31")), "31 Jan")
        XCTAssertEqual(ReportFormat.clock(minuteOfDay: 0), "00:00")
        XCTAssertEqual(ReportFormat.clock(minuteOfDay: 23 * 60 + 5), "23:05")
        XCTAssertEqual(ReportFormat.duration(minutes: 452), "7 h 32 min")
        XCTAssertEqual(ReportFormat.duration(minutes: 45), "45 min")
        XCTAssertEqual(ReportFormat.duration(minutes: 480), "8 h")
        XCTAssertEqual(ReportFormat.grouped(8412), "8,412")
        XCTAssertEqual(ReportFormat.grouped(999), "999")
        XCTAssertEqual(ReportFormat.grouped(1234567), "1,234,567")
        XCTAssertEqual(ReportFormat.number(33.45, decimals: 1), "33.5")
        XCTAssertEqual(ReportFormat.number(33.449, decimals: 1), "33.4")
        XCTAssertEqual(ReportFormat.number(2.5, decimals: 0), "3")
        XCTAssertEqual(ReportFormat.number(-0.04, decimals: 1), "0.0")
        XCTAssertEqual(ReportFormat.number(-1.25, decimals: 1), "-1.3")
        XCTAssertEqual(ReportFormat.number(96.04, decimals: 2), "96.04")
        XCTAssertEqual(ReportFormat.value(452, .sleep), "7 h 32 min")
        XCTAssertEqual(ReportFormat.value(57.6, .restingHR), "58 bpm")
        XCTAssertEqual(ReportFormat.value(41.2, .hrv), "41 ms")
        XCTAssertEqual(ReportFormat.value(96.4, .spo2), "96%")
        XCTAssertEqual(ReportFormat.value(33.8, .skinTemp), "33.8 \u{00B0}C (92.8 \u{00B0}F)")
        XCTAssertEqual(ReportFormat.value(8412, .steps), "8,412")
    }

    func testSampleIsSyntheticAndHasGaps() {
        let r = ReportSample.report(lastDay: day("2026-11-22"), length: .days90)
        XCTAssertEqual(r.days.count, 90)
        XCTAssertGreaterThan(r.daysWithData, 70)
        XCTAssertLessThan(r.daysWithData, 90)
        XCTAssertTrue(r.days.suffix(10).allSatisfy { $0.spo2 == nil })
        XCTAssertEqual(r, ReportSample.report(lastDay: day("2026-11-22"), length: .days90))   // fixed seed
        XCTAssertNotNil(r.sleepTimes)
    }

    func testFixedTextsHoldNoBannedOrJudgementWord() {
        let banned = try! NSRegularExpression(pattern:
            #"(?i)\b(diagnos\w*|disease\w*|illness\w*|ill|sick\w*|treat\w*|symptom\w*|medical advice|"#
            + #"normal|abnormal|healthy|unhealthy|risk\w*|warning|danger\w*|good|bad|poor|concern\w*)\b|—"#)
        let texts = ReportWording.all
        XCTAssertGreaterThan(texts.count, 30)
        for t in texts {
            XCTAssertFalse(t.isEmpty)
            XCTAssertNil(banned.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), t)
        }
        XCTAssertTrue(ReportWording.wellnessNote.contains("not a medical device"))
    }
}
