// RingKitTests: the phone's dashboard reads against the Mac's dashboard (build_dashboard.build_data).
// Golden/dashboard.json is synthetic (tools/make_dashboard_golden.py): three pages of the e2e.json
// database. The test replays e2e.json's batches and battery readings through RingHistory, then
// compares the list of days, every day's scores, Readiness's normal-range status and status lines,
// insights, baseline, stage totals, sleep window and intraday series, and the battery section, value
// for value.
import Foundation
import XCTest
import RingKit
import RingScores
import RingStore
import RingTime
@testable import RingTestSupport

final class DashboardGoldenTests: XCTestCase {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")

    func json(_ name: String) throws -> GoldenJSON {
        let g = try GoldenJSON.parse(try Data(contentsOf: Self.folder.appendingPathComponent(name)))
        XCTAssertTrue(g["about"].string?.hasPrefix("Synthetic data only") ?? false, name)
        return g
    }

    func minute(_ j: GoldenJSON, file: StaticString = #filePath, line: UInt = #line) -> WallMinute {
        guard let s = j.string, let m = WallMinute(iso: s) else {
            XCTFail("bad minute \(j)", file: file, line: line)
            return WallMinute(minutesSince1970: 0)!
        }
        return m
    }

    /// The e2e database: every batch and battery reading of e2e.json, through the live path.
    func e2eHistory() throws -> RingHistory {
        let g = try json("e2e.json")
        let history = try RingHistory.inMemory()
        for batch in g["batches"].array {
            let label = try XCTUnwrap(RingLabel(text: batch.array[0].string ?? ""))
            let packets = batch.array[2].array.map { PacketHex.decode($0.string ?? "") ?? [] }
            try history.record(label, packets: packets, at: minute(batch.array[1]))
        }
        for row in g["battery_log"].array {
            try history.recordBattery(percent: row.array[1].int ?? -1, charging: row.array[2].bool,
                                      at: minute(row.array[0]), source: row.array[3].string ?? "")
        }
        return history
    }

    func testDashboardMatchesTheMac() throws {
        let g = try json("dashboard.json")
        let history = try e2eHistory()
        XCTAssertTrue(try history.hasReadings())
        let pages = g["pages"].array
        XCTAssertEqual(pages.count, 3)
        var fullDays = 0
        for p in pages {
            let today = try XCTUnwrap(RingDay(iso: p["today"].string ?? ""))
            let now = minute(p["now"])
            let count = try XCTUnwrap(p["days_count"].int)
            let ctx = "page \(today.iso)"
            let days = try history.dashboardDays(through: today, count: count)
            XCTAssertEqual(days.map(\.date.iso), p["dates"].array.map { $0.string ?? "" }, ctx)
            XCTAssertEqual(days.last?.date, today, ctx)
            let byDate = Dictionary(uniqueKeysWithValues: days.map { ($0.date.iso, $0) })
            for e in p["days"].array {
                let iso = e["date"].string ?? ""
                let got = try XCTUnwrap(byDate[iso], "\(ctx) \(iso)")
                try checkDay(e, got, history, "\(ctx) \(iso)")
                XCTAssertEqual(try history.dashboardDay(for: got.date), got, "\(ctx) \(iso)")
                XCTAssertEqual(try history.bodyDrift(for: got.date), got.drift, "drift \(ctx) \(iso)")
                fullDays += 1
            }
            try checkBattery(p, try history.batteryOverview(through: today, count: count, now: now), ctx)
        }
        XCTAssertGreaterThan(fullDays, 15)
    }

    func checkDay(_ e: GoldenJSON, _ d: DashboardDay, _ history: RingHistory, _ c: String) throws {
        checkScore(e["sleep"], d.scores.sleep.score, d.scores.sleep.parts, c + " sleep")
        checkScore(e["activity"], d.scores.activity.score, d.scores.activity.parts, c + " activity")
        checkScore(e["readiness"], d.scores.readiness.score, d.scores.readiness.parts, c + " readiness")
        XCTAssertEqual(e["readiness"]["calibrating"].bool, d.scores.readiness.calibrating, c)
        XCTAssertEqual(e["readiness"]["nights"].int, d.scores.readiness.nights, c)
        checkRanges(e, d, c)
        XCTAssertEqual(e["insights"]["sleep"].string, d.insights.sleep, c)
        XCTAssertEqual(e["insights"]["readiness"].string, d.insights.readiness, c)
        XCTAssertEqual(e["insights"]["activity"].string, d.insights.activity, c)
        let b = e["baseline"]
        checkStat(b["resting_hr"], d.baseline.restingHR, c + " resting_hr")
        checkStat(b["hrv_night"], d.baseline.hrvNight, c + " hrv_night")
        checkStat(b["temp_night"], d.baseline.tempNight, c + " temp_night")
        checkStat(b["spo2_night"], d.baseline.spo2Night, c + " spo2_night")
        checkStat(b["stress_day"], d.baseline.stressDay, c + " stress_day")
        XCTAssertEqual(e["stage_totals"].array.map { "\($0.array[0].string ?? "") \($0.array[1].int ?? -1)" },
                       d.stageTotals.map { "\($0.stage) \($0.minutes)" }, c)
        if e["sleep_window"].isNull {
            XCTAssertNil(d.night, c)
        } else {
            XCTAssertEqual(e["sleep_window"].array.map { $0.string ?? "" },
                           [d.night?.start.iso ?? "", d.night?.end.iso ?? ""], c)
        }

        let i = e["intraday"]
        let got = try history.intraday(for: d.date)
        XCTAssertEqual(got.day, d.date, c)
        XCTAssertEqual(got.start.iso, d.date.adding(days: -1)!.iso + "T18:00", c)
        XCTAssertEqual(got.end, d.date.adding(days: 1)!.midnight, c)
        for (key, series) in [("hr", got.hr), ("hrv", got.hrv), ("spo2", got.spo2), ("stress", got.stress),
                              ("temp", got.temp)] {
            let rows = i[key].array
            XCTAssertEqual(rows.map { $0.array[0].string ?? "" }, series.map(\.time.iso), "\(c) \(key)")
            XCTAssertEqual(rows.map { $0.array[1].double ?? .nan }, series.map(\.value), "\(c) \(key)")
        }
        if i["steps_hourly"].isNull {
            XCTAssertNil(got.stepsHourly, c)
        } else {
            XCTAssertEqual(i["steps_hourly"].array.map { $0.int ?? -1 }, got.stepsHourly, c)
        }
        checkDouble(i["kcal"], got.kcal, c + " kcal")
    }

    func checkBattery(_ p: GoldenJSON, _ b: BatteryOverview, _ c: String) throws {
        XCTAssertEqual(p["battery"].array.map { $0.array[0].string ?? "" }, b.levels.map(\.time.iso), c)
        XCTAssertEqual(p["battery"].array.map { $0.array[1].double ?? .nan }, b.levels.map(\.percent), c)
        XCTAssertEqual(p["battery_label"].string, b.label, c)
        if p["last_battery"].isNull { XCTAssertNil(b.lastPercent, c) } else { XCTAssertEqual(p["last_battery"].int, b.lastPercent, c) }
        let proj = p["battery_proj"]
        checkDouble(proj["rate_pct_per_h"], b.projection.ratePercentPerHour, c + " rate")
        checkDouble(proj["hours_left"], b.projection.hoursLeft, c + " hours left")
        checkDouble(proj["days_left"], b.projection.daysLeft, c + " days left")
        XCTAssertEqual(proj["warn"].bool, b.projection.warn, c)
        // The Mac writes the midpoints to the minute.
        XCTAssertEqual(p["battery_rates"].array.map { $0.array[0].string ?? "" }, b.drainRates.map(\.midpoint.minute.iso), c)
        XCTAssertEqual(p["battery_rates"].array.map { $0.array[1].double ?? .nan }, b.drainRates.map(\.percentPerHour), c)
    }

    /// Readiness's normal-range status per kind (state, method, night counts) and the status line, as
    /// the Mac's build_data stores them (`readiness["ranges"]`, `range_text`), through the database path.
    func checkRanges(_ e: GoldenJSON, _ d: DashboardDay, _ c: String) {
        guard let ranges = d.scores.readiness.ranges else { return XCTFail("no ranges \(c)") }
        for kind in NormalRangeKind.allCases {
            let want = e["readiness"]["ranges"][kind.partName]
            let got = ranges[kind]
            let ctx = c + " ranges " + kind.partName
            XCTAssertEqual(want["state"].string, got.state.rawValue, ctx)
            XCTAssertEqual(want["method"].string, got.method?.rawValue, ctx + " method")
            XCTAssertEqual(want["recent_nights"].int, got.recentNights, ctx + " recent_nights")
            XCTAssertEqual(want["baseline_nights"].int, got.baselineNights, ctx + " baseline_nights")
            let text = e["range_text"][kind.partName]
            XCTAssertEqual(text.isNull ? nil : text.string, d.rangeText[kind.partName], ctx + " range_text")
        }
    }

    // MARK: comparisons

    func checkDouble(_ e: GoldenJSON, _ v: Double?, _ ctx: String, file: StaticString = #filePath, line: UInt = #line) {
        if e.isNull { XCTAssertNil(v, ctx, file: file, line: line) } else { XCTAssertEqual(e.double, v, ctx, file: file, line: line) }
    }

    func checkScore(_ e: GoldenJSON, _ score: Int?, _ parts: [ScorePart], _ ctx: String) {
        if e["score"].isNull { XCTAssertNil(score, ctx) } else { XCTAssertEqual(e["score"].int, score, ctx) }
        let ep = e["parts"].array
        XCTAssertEqual(ep.map { $0.array[0].string ?? "" }, parts.map(\.name), ctx)
        XCTAssertEqual(ep.map { $0.array[1].int ?? -999 }, parts.map(\.value), ctx)
    }

    func checkStat(_ e: GoldenJSON, _ s: BaselineStat?, _ ctx: String) {
        if e.isNull { return XCTAssertNil(s, ctx) }
        guard let s else { return XCTFail("missing \(ctx)") }
        XCTAssertEqual(e["m"].double, s.mean, ctx)
        XCTAssertEqual(e["sd"].double, s.sd, ctx)
        XCTAssertEqual(e["n"].int, s.count, ctx)
    }
}

/// The dashboard reads on hand-made rows: the edge cases the golden's synthetic syncs do not reach.
final class DashboardReadTests: XCTestCase {
    func m(_ iso: String) -> WallMinute { WallMinute(iso: iso)! }
    func day(_ iso: String) -> RingDay { RingDay(iso: iso)! }

    func testEmptyHistory() throws {
        let h = try RingHistory.inMemory()
        XCTAssertFalse(try h.hasReadings())
        let days = try h.dashboardDays(through: day("2026-11-16"))
        XCTAssertEqual(days.map(\.date.iso), ["2026-11-16"])   // today is always listed
        XCTAssertFalse(days[0].hasData)
        XCTAssertEqual(days[0].stageTotals, [])
        let i = try h.intraday(for: day("2026-11-16"))
        XCTAssertEqual(i.start.iso, "2026-11-15T18:00")
        XCTAssertEqual(i.end.iso, "2026-11-17T00:00")
        XCTAssertNil(i.stepsHourly)
        XCTAssertNil(i.kcal)
        let b = try h.batteryOverview(through: day("2026-11-16"), now: m("2026-11-16T09:00"))
        XCTAssertEqual(b.levels, [])
        XCTAssertEqual(b.label, "unknown")
        XCTAssertNil(b.lastPercent)
        XCTAssertEqual(b.projection, .unavailable)
    }

    func test_S3_S13_zeroStepsAloneIsARecordedDay() throws {
        let h = try RingHistory.inMemory()
        // A stored zero-step slot distinguishes this day from every missing day before it.
        try h.database.upsertSteps([StepRow(start: m("2026-11-14T10:00"), steps: 0, calories: 0, distance: 0)])
        try h.database.upsertSeries(kind: "stress", rows: [SeriesPoint(ts: m("2026-11-15T10:00"), value: 30)])
        XCTAssertTrue(try h.hasReadings())
        let days = try h.dashboardDays(through: day("2026-11-16"))
        XCTAssertEqual(days.map(\.date.iso), ["2026-11-14", "2026-11-15", "2026-11-16"])
        XCTAssertEqual(days.first?.scores.activity.score, 0)
        XCTAssertNil(days.last?.scores.activity.score)
        // The zero-steps day still has an hourly chart of zeros and 0 kcal.
        let i = try h.intraday(for: day("2026-11-14"))
        XCTAssertEqual(i.stepsHourly, [Int](repeating: 0, count: 24))
        XCTAssertEqual(i.kcal, 0)
    }

    func testIntradayWindowAndHourlySteps() throws {
        let h = try RingHistory.inMemory()
        try h.database.upsertSeries(kind: "hr", rows: [
            SeriesPoint(ts: m("2026-11-15T17:59"), value: 70),   // before the window
            SeriesPoint(ts: m("2026-11-15T18:00"), value: 68),
            SeriesPoint(ts: m("2026-11-16T03:10"), value: 51),
            SeriesPoint(ts: m("2026-11-16T03:40"), value: 51),
            SeriesPoint(ts: m("2026-11-16T23:59"), value: 60),
            SeriesPoint(ts: m("2026-11-17T00:00"), value: 61),   // after the window
        ])
        try h.database.upsertSteps([
            StepRow(start: m("2026-11-15T23:45"), steps: 500, calories: 9000, distance: 300),   // not the day
            StepRow(start: m("2026-11-16T09:00"), steps: 120, calories: 4000, distance: 80),
            StepRow(start: m("2026-11-16T09:15"), steps: 130, calories: 4100, distance: 90),
            StepRow(start: m("2026-11-16T17:30"), steps: 40, calories: 1000, distance: 20),
        ])
        let i = try h.intraday(for: day("2026-11-16"))
        XCTAssertEqual(i.hr.map(\.time.iso), ["2026-11-15T18:00", "2026-11-16T03:10", "2026-11-16T03:40",
                                              "2026-11-16T23:59"])
        var hourly = [Int](repeating: 0, count: 24)
        hourly[9] = 250
        hourly[17] = 40
        XCTAssertEqual(i.stepsHourly, hourly)
        XCTAssertEqual(i.kcal, 9.1)   // round(9100 / 1000, 1)
        // Without a night: the day's readings before 09:00. The lowest is the first of equals.
        let overnight = i.overnightHR(night: nil)
        XCTAssertEqual(overnight.map(\.time.iso), ["2026-11-16T03:10", "2026-11-16T03:40"])
        XCTAssertEqual(DayIntraday.lowest(overnight)?.time.iso, "2026-11-16T03:10")
        // With a night from 23:20 to 03:40: from 23:00 (the start of that hour) to the end, inclusive.
        let night = SleepRecord(start: m("2026-11-15T23:20"), end: m("2026-11-16T03:40"), stages: [])
        XCTAssertEqual(i.overnightHR(night: night).map(\.time.iso), ["2026-11-16T03:10", "2026-11-16T03:40"])
        let late = SleepRecord(start: m("2026-11-15T18:30"), end: m("2026-11-16T03:10"), stages: [])
        XCTAssertEqual(i.overnightHR(night: late).map(\.time.iso), ["2026-11-15T18:00", "2026-11-16T03:10"])
        XCTAssertNil(DayIntraday.lowest([]))
    }

    func testStageTotalsKeepFirstSeenOrder() {
        let s = { (stage: String, minutes: Int) in
            RingScores.SleepStage(start: WallMinute(iso: "2026-11-16T00:00")!, stage: stage, minutes: minutes)
        }
        let totals = DashboardDay.stageTotals([s("awake", 5), s("light", 40), s("deep", 20), s("light", 30),
                                               s("0x07", 9), s("awake", 3)])
        XCTAssertEqual(totals, [StageTotal(stage: "awake", minutes: 8), StageTotal(stage: "light", minutes: 70),
                                StageTotal(stage: "deep", minutes: 20), StageTotal(stage: "0x07", minutes: 9)])
    }

    func testBatteryOverviewMergesAMinuteAndLeavesOutLaterReadings() throws {
        let h = try RingHistory.inMemory()
        try h.recordBattery(percent: 90, charging: false, at: m("2026-11-10T08:00"), source: "sync")
        try h.recordBattery(percent: 80, charging: false, at: m("2026-11-15T08:00"), source: "link")
        try h.recordBattery(percent: 81, charging: false, at: m("2026-11-15T08:00"), source: "sync")   // wins
        try h.recordBattery(percent: 70, charging: false, at: m("2026-11-16T08:00"), source: "sync")
        try h.recordBattery(percent: 60, charging: false, at: m("2026-11-16T20:00"), source: "sync")   // after now
        let b = try h.batteryOverview(through: day("2026-11-16"), count: 3, now: m("2026-11-16T09:00"))
        XCTAssertEqual(b.levels, [BatteryLevel(time: m("2026-11-15T08:00"), percent: 81),
                                  BatteryLevel(time: m("2026-11-16T08:00"), percent: 70)])
        XCTAssertEqual(b.label, "70%")
        XCTAssertEqual(b.lastPercent, 70)
        // The drain between 15th and 16th, at its midpoint; the pair from the 10th is outside the window.
        XCTAssertEqual(b.drainRates.map(\.midpoint.iso), ["2026-11-15T20:00:00"])
        XCTAssertNotNil(b.projection.ratePercentPerHour)
    }

    func testBatteryOverviewListsTheNightsInTheWindow() throws {
        let h = try RingHistory.inMemory()
        // the window starts at 2026-11-13T00:00: this night's evening reading is before it
        try h.recordBattery(percent: 90, charging: false, at: m("2026-11-12T22:00"), source: "sync")
        try h.recordBattery(percent: 80, charging: false, at: m("2026-11-13T07:00"), source: "sync")
        // inside the window: 8% over 8 hours
        try h.recordBattery(percent: 70, charging: false, at: m("2026-11-14T23:00"), source: "sync")
        try h.recordBattery(percent: 62, charging: false, at: m("2026-11-15T07:00"), source: "sync")
        // the morning reading is after now, so this night has no end yet
        try h.recordBattery(percent: 60, charging: false, at: m("2026-11-15T22:00"), source: "sync")
        try h.recordBattery(percent: 50, charging: false, at: m("2026-11-16T10:00"), source: "sync")
        let b = try h.batteryOverview(through: day("2026-11-16"), count: 3, now: m("2026-11-16T09:00"))
        XCTAssertEqual(b.nights, [BatteryNight(day: day("2026-11-15"), start: m("2026-11-14T23:00"), startPercent: 70,
                                               end: m("2026-11-15T07:00"), endPercent: 62, percentPerHour: 1.0,
                                               reason: nil)])
    }

    func testBatteryOverviewFallsBackToStoredSamples() throws {
        let h = try RingHistory.inMemory()
        try h.database.upsertSeries(kind: "battery", rows: [SeriesPoint(ts: m("2026-11-16T07:00"), value: 64),
                                                            SeriesPoint(ts: m("2026-11-16T10:00"), value: 60)])
        let b = try h.batteryOverview(through: day("2026-11-16"), now: m("2026-11-16T09:00"))
        XCTAssertEqual(b.levels, [BatteryLevel(time: m("2026-11-16T07:00"), percent: 64)])
        // The label reads the battery log only. (The Mac's page would go on to the last sync's level.)
        XCTAssertEqual(b.label, "unknown")
        XCTAssertNil(b.lastPercent)
    }
}
