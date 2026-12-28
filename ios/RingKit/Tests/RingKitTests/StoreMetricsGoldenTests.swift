// RingKitTests: store.py's day_metrics against the phone's one port of it, `RingHistory.metrics(for:)`
// (RingScores' DayMetrics.compute over RingStore's rows).
// Golden: Tests/Golden/store_ops.json, written by tools/make_store_golden.py (synthetic only). Its
// script includes a night of three temperatures whose mean needs Python's compensated sum().
import Foundation
import XCTest
import RingKit
import RingStore
@testable import RingTestSupport

final class StoreMetricsGoldenTests: XCTestCase {
    static var golden: URL {
        let primary = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Golden").appendingPathComponent("store_ops.json")
        return TestPaths.resolve(primary: primary, repoRelative: "ios/RingKit/Tests/Golden/store_ops.json")
    }

    func minute(_ j: GoldenJSON, file: StaticString = #filePath, line: UInt = #line) -> WallMinute {
        guard let s = j.string, let m = WallMinute(iso: s) else {
            XCTFail("bad minute \(j)", file: file, line: line)
            return WallMinute(minutesSince1970: 0)!
        }
        return m
    }

    /// Replays the golden's writes that day_metrics reads (series, steps, sleep).
    func replay(_ ops: [GoldenJSON], into db: RingDatabase) throws {
        for op in ops {
            switch op["op"].string ?? "" {
            case "series":
                try db.upsertSeries(kind: op["kind"].string ?? "", rows: op["rows"].array.map {
                    SeriesPoint(ts: minute($0.array[0]), value: $0.array[1].double ?? .nan)
                })
            case "steps":
                try db.upsertSteps(op["rows"].array.map { r in
                    StepRow(start: minute(r.array[0]), steps: r.array[1].int ?? -1, calories: r.array[2].int ?? -1,
                            distance: r.array[3].int ?? -1)
                })
            case "sleep":
                try db.upsertSleep(op["sessions"].array.map { s in
                    RingStore.SleepSession(start: minute(s["start"]), end: minute(s["end"]),
                                           stages: s["stages"].array.map { st in
                                               RingStore.SleepStage(start: st.array[0].string.flatMap(WallMinute.init(iso:)),
                                                                    stage: st.array[1].string ?? "",
                                                                    minutes: st.array[2].int ?? -1)
                                           })
                })
            default:
                continue   // raw replies, runs, battery and notes do not change day_metrics
            }
        }
    }

    func check(_ e: GoldenJSON, _ v: Double?, _ ctx: String) {
        if e.isNull { XCTAssertNil(v, ctx) } else { XCTAssertEqual(e.double, v, ctx) }
    }

    func check(_ e: GoldenJSON, _ v: Int?, _ ctx: String) {
        if e.isNull { XCTAssertNil(v, ctx) } else { XCTAssertEqual(e.int, v, ctx) }
    }

    func testMetricsMatchStorePyDayMetrics() throws {
        let g = try GoldenJSON.parse(try Data(contentsOf: Self.golden))
        let history = try RingHistory.inMemory()
        try replay(g["ops"].array, into: history.database)

        var checked = 0
        for e in g["day_metrics"].array {
            let day = try XCTUnwrap(RingDay(iso: e["date"].string ?? ""))
            let m = try history.metrics(for: day)
            let c = day.iso
            check(e["steps"], m.steps, c + " steps")
            check(e["distance_m"], m.distanceM, c + " distance_m")
            check(e["active_hours"], m.activeHours, c + " active_hours")
            check(e["resting_hr"], m.restingHR, c + " resting_hr")
            check(e["hrv_night"], m.hrvNight, c + " hrv_night")
            check(e["temp_night"], m.tempNight, c + " temp_night")
            check(e["spo2_night"], m.spo2Night, c + " spo2_night")
            check(e["stress_day"], m.stressDay, c + " stress_day")
            XCTAssertEqual(e["sleep"]["start"].string, m.sleep?.start.iso, c)
            XCTAssertEqual(e["sleep"]["end"].string, m.sleep?.end.iso, c)
            XCTAssertEqual(e["sleep"]["stages"].array.map { "\($0.array[0].string ?? "") \($0.array[1].string ?? "") \($0.array[2].int ?? -1)" },
                           (m.sleep?.stages ?? []).map { "\($0.start.iso) \($0.stage) \($0.minutes)" }, c)
            checked += 1
        }
        XCTAssertEqual(checked, 6)

        // The three-reading night: Python's sum() gives 105.2, a plain left-to-right sum does not, so
        // this golden fails any port that sums without compensation.
        let night = try XCTUnwrap(g["day_metrics"].array.first { $0["date"].string == "2026-11-11" })
        let expected = try XCTUnwrap(night["temp_night"].double)
        XCTAssertEqual(try history.metrics(for: RingDay(iso: "2026-11-11")!).tempNight, expected)
        XCTAssertNotEqual([35.0, 35.1, 35.1].reduce(0, +) / 3, expected)
    }
}
