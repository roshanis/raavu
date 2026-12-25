// RingScoresTests: the battery used each night (battery_stats.nights) alone, on the hand-made battery
// logs of Golden/battery_nights.json, written by tools/make_scores_golden.py. Synthetic data.
// Days, times, levels and reasons must match exactly, and the rates bit for bit (only + - * /).
// Some logs carry seconds, as rows recovered from early logs do; the file's "drain_cases" hold
// battery_stats.drain_rates and battery_stats.projection on such logs.
import Foundation
import RingTime
import XCTest
@testable import RingScores
@testable import RingTestSupport

final class BatteryNightsGoldenTests: XCTestCase {
    private func loadGolden() throws -> GoldenJSON {
        let url = RingScoresGoldenTests.goldenDir.appendingPathComponent("battery_nights.json")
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

    func testEveryCase() throws {
        let cases = try loadGolden()["cases"].array
        XCTAssertGreaterThanOrEqual(cases.count, 67)
        var reasons = Set<String>()
        var rated = 0
        var withSeconds = 0
        for c in cases {
            let name = c["name"].string ?? "?"
            let readings = parseReadings(c, name, withSeconds: &withSeconds)
            let got = BatteryStats.nights(readings)
            let want = c["expected"].array
            XCTAssertEqual(got.count, want.count, name + " count")
            for (k, e) in want.enumerated() where k < got.count {
                let n = got[k]
                let ctx = name + " night \(k)"
                XCTAssertEqual(e["day"].string, n.day.iso, ctx + " day")
                XCTAssertEqual(e["start"].string, n.start.iso, ctx + " start")
                XCTAssertEqual(e["start_pct"].int, n.startPercent, ctx + " start_pct")
                XCTAssertEqual(e["end"].string, n.end.iso, ctx + " end")
                XCTAssertEqual(e["end_pct"].int, n.endPercent, ctx + " end_pct")
                if e["rate"].isNull {
                    XCTAssertNil(n.percentPerHour, ctx + " rate")
                } else {
                    XCTAssertEqual(e["rate"].double, n.percentPerHour, ctx + " rate")
                    rated += 1
                }
                if e["reason"].isNull {
                    XCTAssertNil(n.reason, ctx + " reason")
                } else {
                    XCTAssertEqual(e["reason"].string, n.reason, ctx + " reason")
                    reasons.insert(e["reason"].string ?? "")
                }
                XCTAssertTrue((n.percentPerHour == nil) != (n.reason == nil), ctx + " one of rate and reason")
            }
        }
        XCTAssertGreaterThan(rated, 0)
        XCTAssertGreaterThanOrEqual(withSeconds, 24, "readings with seconds")
        for reason in ["charging", "rose", "after-charge", "low", "short"] {
            XCTAssertTrue(reasons.contains(reason), "\(reason) not covered")
        }
    }

    /// battery_stats.drain_rates and battery_stats.projection on logs with seconds: the midpoints to
    /// the second, the rates and the time left bit for bit.
    func testDrainCases() throws {
        let cases = try loadGolden()["drain_cases"].array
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
                XCTAssertEqual(e.array[0].string, r.midpoint.iso, name + " midpoint")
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
