// RingScoresTests: the battery's drain (battery_stats.drain_rates) and its time left
// (battery_stats.projection) on the hand-made battery logs of Golden/battery_drain.json, written by
// tools/make_scores_golden.py. Synthetic data. Some logs carry seconds, as rows recovered from early logs
// do. Times must match exactly, and the rates bit for bit (only + - * /).
import Foundation
import RingTime
import XCTest
@testable import RingScores
@testable import RingTestSupport

extension BatteryStats {
    /// `battery_stats.drain_rates` out of `intervals`: each valid pair's midpoint to the second and its % per
    /// hour. The app shows only the time left, which adds the pairs up; the tests compare each one.
    static func drainRates(_ readings: [BatteryReading]) -> [(midpoint: String, percentPerHour: Double)] {
        intervals(readings).compactMap { iv in
            WallMinute(minutesSince1970: Py.floorDiv(iv.midSeconds, 60))
                .flatMap { WallSecond(minute: $0, second: Py.floorMod(iv.midSeconds, 60)) }
                .map { (midpoint: $0.iso, percentPerHour: Py.round(Double(iv.used) / iv.hours, 2)) }
        }
    }
}

final class BatteryDrainGoldenTests: XCTestCase {
    private func loadGolden() throws -> GoldenJSON {
        let url = RingScoresGoldenTests.goldenDir.appendingPathComponent("battery_drain.json")
        let golden = try GoldenJSON.parse(Data(contentsOf: url))
        XCTAssertTrue(golden["about"].string?.hasPrefix("Synthetic data only") ?? false)
        return golden
    }

    /// The readings of one case, as the app reads battery_log: "YYYY-MM-DDTHH:MM" or with ":SS".
    private func parseReadings(_ c: GoldenJSON, _ name: String, withSeconds: inout Int) -> [BatteryReading] {
        var out: [BatteryReading] = []
        for row in c["readings"].array {
            let text = row.array[0].string ?? ""
            guard let second = WallSecond(iso: text) else {
                XCTFail("bad reading time in \(name)")
                continue
            }
            if text.utf8.count == 19 { withSeconds += 1 }
            out.append(BatteryReading(second: second, percent: row.array[1].int, charging: row.array[2].bool))
        }
        return out
    }

    private func check(_ want: GoldenJSON, _ got: Double?, _ ctx: String) {
        if want.isNull {
            XCTAssertNil(got, ctx)
        } else {
            XCTAssertEqual(want.double, got, ctx)
        }
    }

    /// battery_stats.drain_rates and battery_stats.projection on logs with seconds: the midpoints to
    /// the second, the rates and the time left bit for bit.
    func testEveryCase() throws {
        let cases = try loadGolden()["cases"].array
        XCTAssertGreaterThanOrEqual(cases.count, 20)
        var withSeconds = 0
        var withRate = 0, withoutRate = 0
        for c in cases {
            let name = c["name"].string ?? "?"
            let readings = parseReadings(c, name, withSeconds: &withSeconds)
            let rates = BatteryStats.drainRates(readings)
            let want = c["drain_rates"].array
            XCTAssertEqual(want.count, rates.count, name + " rates")
            for (e, r) in zip(want, rates) {
                XCTAssertEqual(e.array[0].string, r.midpoint, name + " midpoint")
                XCTAssertEqual(e.array[1].double, r.percentPerHour, name + " rate")
            }
            guard let now = WallMinute(iso: c["now"].string ?? "") else {
                XCTFail("bad now in \(name)")
                continue
            }
            let e = c["projection"]
            let p = BatteryStats.projection(readings, now: now)
            check(e["rate_pct_per_h"], p.ratePercentPerHour, name + " rate_pct_per_h")
            check(e["hours_left"], p.hoursLeft, name + " hours_left")
            check(e["days_left"], p.daysLeft, name + " days_left")
            XCTAssertEqual(e["warn"].bool, p.warn, name + " warn")
            if p.ratePercentPerHour == nil { withoutRate += 1 } else { withRate += 1 }
        }
        XCTAssertGreaterThanOrEqual(withSeconds, 29, "readings with seconds")
        XCTAssertGreaterThanOrEqual(withRate, 9)
        XCTAssertGreaterThanOrEqual(withoutRate, 6)
    }
}
