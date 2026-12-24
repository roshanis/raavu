// RingKitTests: the whole phone pipeline against the Mac's own code, end to end.
//   reply packets -> RingHistory.record (RingIngest + RingDecode) -> RingStore -> RingScores
// Golden/e2e.json is synthetic (tools/make_e2e_golden.py): a made-up fortnight of morning syncs.
// The Mac stored and decoded the same batches with store.add_raw and ingest.ingest, then computed
// store.day_metrics, scores.daily, scores.insights, day_baseline, the plain note and the battery
// projection, in the same layout as the RingScores golden files. Every number must be exactly equal
// and every sentence identical.
import Foundation
import XCTest
import RingKit
import RingScores
import RingStore
import RingTime
@testable import RingTestSupport

final class EndToEndTests: XCTestCase {
    static let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Golden").appendingPathComponent("e2e.json")

    func load() throws -> GoldenJSON {
        let g = try GoldenJSON.parse(try Data(contentsOf: Self.golden))
        XCTAssertTrue(g["about"].string?.hasPrefix("Synthetic data only") ?? false)
        return g
    }

    func minute(_ j: GoldenJSON, file: StaticString = #filePath, line: UInt = #line) -> WallMinute {
        guard let s = j.string, let m = WallMinute(iso: s) else {
            XCTFail("bad minute \(j)", file: file, line: line)
            return WallMinute(minutesSince1970: 0)!
        }
        return m
    }

    /// Replays every batch and battery reading of the golden file into a fresh in-memory history.
    func replay(_ g: GoldenJSON) throws -> RingHistory {
        let history = try RingHistory.inMemory()
        XCTAssertTrue(history.ingestor.decoder is RingDecodeAdapter)
        for batch in g["batches"].array {
            let label = batch.array[0].string ?? ""
            let packets = batch.array[2].array.map { hex -> [UInt8] in
                let bytes = PacketHex.decode(hex.string ?? "")
                XCTAssertNotNil(bytes, label)
                return bytes ?? []
            }
            if let parsed = RingLabel(text: label) {
                try history.record(parsed, packets: packets, at: minute(batch.array[1]))
            } else {
                XCTFail("unknown label \(label)")
            }
        }
        for row in g["battery_log"].array {
            try history.recordBattery(percent: row.array[1].int ?? -1, charging: row.array[2].bool,
                                      at: minute(row.array[0]), source: row.array[3].string ?? "")
        }
        return history
    }

    func testPacketsToScoresMatchTheMac() throws {
        let g = try load()
        let history = try replay(g)
        let counts = g["counts"]
        XCTAssertEqual(try history.database.rawPackets().count, counts["raw_packets"].int)
        XCTAssertEqual(g["batches"].array.count, counts["batches"].int)
        XCTAssertGreaterThan(counts["batches"].int ?? 0, 100)

        try checkStoredRows(g, history, "live")
        try checkDays(g, history, "live")
        try checkBattery(g, history)
    }

    /// A re-parse of the same raw rows must leave exactly the same derived rows and scores.
    func testReparseGivesTheSameDays() throws {
        let g = try load()
        let history = try replay(g)
        let result = try history.reparse()
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(result.totals["sleep_sessions"].map { $0 > 0 }, true)
        try checkStoredRows(g, history, "reparse")
        try checkDays(g, history, "reparse")
    }

    // MARK: the store

    func checkStoredRows(_ g: GoldenJSON, _ history: RingHistory, _ ctx: String) throws {
        let samples = g["inputs"]["samples"]
        var total = 0
        for (kind, rows) in samples.object {
            let expected = rows.array
            guard let first = expected.first, let last = expected.last else { continue }
            let end = minute(last.array[0]).adding(minutes: 1)!
            let got = try history.database.series(kind: kind, start: minute(first.array[0]), end: end)
            XCTAssertEqual(got.count, expected.count, "\(ctx) \(kind)")
            for (e, p) in zip(expected, got) {
                XCTAssertEqual(e.array[0].string, p.ts.iso, "\(ctx) \(kind)")
                XCTAssertEqual(e.array[1].double, p.value, "\(ctx) \(kind) \(p.ts.iso)")
            }
            total += got.count
        }
        XCTAssertEqual(total, g["counts"]["samples"].int, ctx)

        let sessions = try history.database.connection.query("SELECT start, end, wake_day FROM sleep_sessions ORDER BY start")
        XCTAssertEqual(sessions.map { $0.map { $0.string ?? "" } },
                       g["sleep_sessions"].array.map { $0.array.map { $0.string ?? "?" } }, ctx)
        let stages = try history.database.connection.scalar("SELECT COUNT(*) FROM sleep_stages")
        XCTAssertEqual(stages?.int, g["counts"]["sleep_stages"].int, ctx)

        for (dayText, rec) in g["inputs"]["sleep"].object {
            let day = RingDay(iso: dayText)!
            guard let got = try history.sleepRecord(for: day) else {
                XCTFail("\(ctx) no night for \(dayText)")
                continue
            }
            XCTAssertEqual(rec["start"].string, got.start.iso, ctx)
            XCTAssertEqual(rec["end"].string, got.end.iso, ctx)
            XCTAssertEqual(rec["stages"].array.map { "\($0.array[0].string ?? "") \($0.array[1].string ?? "") \($0.array[2].int ?? -1)" },
                           got.stages.map { "\($0.start.iso) \($0.stage) \($0.minutes)" }, "\(ctx) \(dayText)")
        }
    }

    // MARK: the days

    func checkDays(_ g: GoldenJSON, _ history: RingHistory, _ ctx: String) throws {
        let days = g["days"].array
        XCTAssertGreaterThanOrEqual(days.count, 17)
        var calibrating = 0
        for expected in days {
            let day = RingDay(iso: expected["date"].string ?? "")!
            let c = "\(ctx) \(day.iso)"
            let report = try history.report(for: day)
            let r = report.scores
            checkMetrics(expected["metrics"], r.metrics, c)
            XCTAssertEqual(try history.metrics(for: day), r.metrics, c)
            checkScore(expected["sleep"], r.sleep.score, r.sleep.parts, c + " sleep")
            checkScore(expected["activity"], r.activity.score, r.activity.parts, c + " activity")
            checkScore(expected["readiness"], r.readiness.score, r.readiness.parts, c + " readiness")
            XCTAssertEqual(expected["readiness"]["calibrating"].bool, r.readiness.calibrating, c)
            XCTAssertEqual(expected["readiness"]["nights"].int, r.readiness.nights, c)
            if r.readiness.calibrating { calibrating += 1 }
            XCTAssertEqual(expected["hypnogram"].array.map { "\($0.array[0].string ?? "") \($0.array[1].string ?? "") \($0.array[2].int ?? -1)" },
                           r.hypnogram.map { "\($0.start.iso) \($0.stage) \($0.minutes)" }, c)

            XCTAssertEqual(expected["insights"]["sleep"].string, report.insights.sleep, c)
            XCTAssertEqual(expected["insights"]["readiness"].string, report.insights.readiness, c)
            XCTAssertEqual(expected["insights"]["activity"].string, report.insights.activity, c)

            let eb = expected["day_baseline"]
            checkStat(eb["resting_hr"], report.baseline.restingHR, c + " baseline resting_hr")
            checkStat(eb["hrv_night"], report.baseline.hrvNight, c + " baseline hrv_night")
            checkStat(eb["temp_night"], report.baseline.tempNight, c + " baseline temp_night")
            checkStat(eb["spo2_night"], report.baseline.spo2Night, c + " baseline spo2_night")
            checkStat(eb["stress_day"], report.baseline.stressDay, c + " baseline stress_day")

            let note = expected["note"]
            XCTAssertEqual(note["plain_text"].string, report.noteText, c)
            XCTAssertEqual(note["fixed_sentence"].string, report.noteFixedSentence, c)
            XCTAssertEqual(note["plain_sentences"].string, RingScores.MorningNote.plainSentences(report.note), c)
            XCTAssertEqual(note["body_sentence"].string, RingScores.MorningNote.bodySentence(report.note), c)
            let facts = note["bundle"]["facts"]
            XCTAssertEqual(facts["data_stage"].string, report.note.facts.dataStage, c)
            XCTAssertEqual(facts["suggestion"].string, report.note.facts.suggestion, c)
            XCTAssertEqual(facts["steps_yesterday"].string, report.note.facts.stepsYesterday, c)
            XCTAssertEqual(note["bundle"]["local"]["nights_recorded"].int, report.note.local.nightsRecorded, c)
        }
        XCTAssertGreaterThan(calibrating, 0, "the first days must still be calibrating")
        XCTAssertLessThan(calibrating, days.count, "later days must have a baseline")

        let kc = g["kcal_today"]
        if let today = RingDay(iso: g["today"].string ?? ""), let next = today.adding(days: 1) {
            let cal = try history.database.series(kind: "calories", start: today.midnight, end: next.midnight).map(\.value)
            let small = cal.isEmpty ? nil : cal.reduce(0, +)   // whole numbers: exact in any order
            checkDouble(kc["small_calories"], small, ctx + " calories")
            checkDouble(kc["kcal"], Scores.kcal(smallCalories: small), ctx + " kcal")
        } else {
            XCTFail("bad today")
        }
    }

    func checkBattery(_ g: GoldenJSON, _ history: RingHistory) throws {
        let readings = try history.batteryReadings()
        XCTAssertEqual(readings.count, g["inputs"]["battery"].array.count)
        let rates = BatteryStats.drainRates(readings)
        let er = g["battery"]["drain_rates"].array
        XCTAssertEqual(er.count, rates.count)
        for (e, r) in zip(er, rates) {
            XCTAssertEqual(e.array[0].string, r.midpoint.iso)
            XCTAssertEqual(e.array[1].double, r.percentPerHour)
        }
        let projections = g["battery"]["projections"].array
        XCTAssertFalse(projections.isEmpty)
        for e in projections {
            let now = minute(e["now"])
            let p = try history.batteryProjection(now: now)
            checkDouble(e["rate_pct_per_h"], p.ratePercentPerHour, "projection \(now.iso)")
            checkDouble(e["hours_left"], p.hoursLeft, "projection \(now.iso)")
            checkDouble(e["days_left"], p.daysLeft, "projection \(now.iso)")
            XCTAssertEqual(e["warn"].bool, p.warn, "projection \(now.iso)")
        }
    }

    // MARK: comparisons

    func checkDouble(_ e: GoldenJSON, _ v: Double?, _ ctx: String, file: StaticString = #filePath, line: UInt = #line) {
        if e.isNull { XCTAssertNil(v, ctx, file: file, line: line) } else { XCTAssertEqual(e.double, v, ctx, file: file, line: line) }
    }

    func checkInt(_ e: GoldenJSON, _ v: Int?, _ ctx: String, file: StaticString = #filePath, line: UInt = #line) {
        if e.isNull { XCTAssertNil(v, ctx, file: file, line: line) } else { XCTAssertEqual(e.int, v, ctx, file: file, line: line) }
    }

    func checkMetrics(_ e: GoldenJSON, _ m: RingScores.DayMetrics, _ ctx: String) {
        XCTAssertEqual(e["date"].string, m.date.iso, ctx)
        checkInt(e["steps"], m.steps, ctx + " steps")
        checkInt(e["distance_m"], m.distanceM, ctx + " distance_m")
        checkInt(e["active_hours"], m.activeHours, ctx + " active_hours")
        checkDouble(e["resting_hr"], m.restingHR, ctx + " resting_hr")
        checkDouble(e["hrv_night"], m.hrvNight, ctx + " hrv_night")
        checkDouble(e["temp_night"], m.tempNight, ctx + " temp_night")
        checkDouble(e["spo2_night"], m.spo2Night, ctx + " spo2_night")
        checkDouble(e["stress_day"], m.stressDay, ctx + " stress_day")
        XCTAssertEqual(e.object.count, 9, ctx)
    }

    func checkScore(_ e: GoldenJSON, _ score: Int?, _ parts: [ScorePart], _ ctx: String) {
        checkInt(e["score"], score, ctx)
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
