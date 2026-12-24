// RingScoresTests: the promises (docs/PROMISES.md) on the phone. Golden/promises.json holds forty random
// made-up months and six short ones (tools/make_promise_golden.py) and what the reference copy's reference/scores.py and reference/body_drift.py make of
// their last days. Scores.daily and BodyDrift.compute must give exactly the same numbers (S5), and what
// they give must keep S1, N1 and N2. Synthetic data only.
import Foundation
import RingTime
import XCTest
@testable import RingScores
@testable import RingTestSupport

final class PromiseGoldenTests: XCTestCase {
    private func loadGolden() throws -> GoldenJSON {
        let url = RingScoresGoldenTests.goldenDir.appendingPathComponent("promises.json")
        let golden = try GoldenJSON.parse(Data(contentsOf: url))
        XCTAssertTrue(golden["about"].string?.hasPrefix("Synthetic data only") ?? false)
        return golden
    }

    private func minute(_ j: GoldenJSON, _ ctx: String) throws -> WallMinute {
        try XCTUnwrap(j.string.flatMap { WallMinute(iso: $0) }, "bad minute in \(ctx)")
    }

    private func month(_ rows: [GoldenJSON], _ ctx: String) throws -> [RingDay: DayMetrics] {
        var days: [RingDay: DayMetrics] = [:]
        for row in rows {
            let r = row.array
            let day = try XCTUnwrap(RingDay(iso: r[0].string ?? ""), ctx)
            var sleep: SleepRecord?
            if !r[7].isNull {
                let stages = try r[7]["stages"].array.map {
                    SleepStage(start: try minute($0.array[0], ctx), stage: $0.array[1].string ?? "",
                               minutes: $0.array[2].int ?? -1)
                }
                sleep = SleepRecord(start: try minute(r[7]["start"], ctx), end: try minute(r[7]["end"], ctx),
                                    stages: stages)
            }
            days[day] = DayMetrics(date: day, steps: r[1].int, distanceM: r[2].int, activeHours: r[3].int,
                                   restingHR: r[4].double, hrvNight: r[5].double, tempNight: r[6].double,
                                   sleep: sleep)
        }
        return days
    }

    private func parts(_ j: GoldenJSON) -> [ScorePart] {
        j.array.map { ScorePart(name: $0.array[0].string ?? "", value: $0.array[1].int ?? -1) }
    }

    /// S1: a score and each of its parts is 0...100, or the score is blank.
    private func assertInRange(_ score: Int?, _ parts: [ScorePart], _ ctx: String) {
        if let score { XCTAssertTrue((0...100).contains(score), "S1 \(ctx) score \(score)") }
        for p in parts { XCTAssertTrue((0...100).contains(p.value), "S1 \(ctx) \(p.name) \(p.value)") }
    }

    func testEveryMonthMatchesTheMacAndKeepsThePromises() throws {
        let golden = try loadGolden()
        var checked = 0
        var nudges = 0
        var doctorLines = 0
        var blankReadiness = 0
        var learning = 0
        for (name, m) in golden["months"].object {
            let days = try month(m["days"].array, name)
            let metricsFor = { (d: RingDay) in days[d] ?? DayMetrics(date: d) }
            for (iso, want) in m["results"].object {
                let day = try XCTUnwrap(RingDay(iso: iso))
                let ctx = "\(name) \(iso)"
                let got = Scores.daily(day: day, metricsFor: metricsFor)

                // S5: the same numbers as the Mac.
                XCTAssertEqual(got.sleep.score, want["sleep"]["score"].int, "S5 sleep \(ctx)")
                XCTAssertEqual(got.sleep.parts, parts(want["sleep"]["parts"]), "S5 sleep parts \(ctx)")
                XCTAssertEqual(got.activity.score, want["activity"]["score"].int, "S5 activity \(ctx)")
                XCTAssertEqual(got.activity.parts, parts(want["activity"]["parts"]), "S5 activity parts \(ctx)")
                XCTAssertEqual(got.readiness.score, want["readiness"]["score"].int, "S5 readiness \(ctx)")
                XCTAssertEqual(got.readiness.parts, parts(want["readiness"]["parts"]), "S5 readiness parts \(ctx)")
                XCTAssertEqual(got.readiness.calibrating, want["readiness"]["calibrating"].bool, "S5 learning \(ctx)")
                XCTAssertEqual(got.readiness.nights, want["readiness"]["nights"].int, "S5 nights \(ctx)")

                // S1 on the phone's own numbers.
                assertInRange(got.sleep.score, got.sleep.parts, "sleep \(ctx)")
                assertInRange(got.activity.score, got.activity.parts, "activity \(ctx)")
                assertInRange(got.readiness.score, got.readiness.parts, "readiness \(ctx)")
                if got.readiness.score == nil { blankReadiness += 1 }
                if got.readiness.calibrating { learning += 1 }

                let drift = BodyDrift.compute(day: day, metricsFor: metricsFor)
                let wantDrift = want["drift"]
                if wantDrift.isNull {
                    XCTAssertNil(drift, "S5 nudge \(ctx)")
                } else {
                    let d = try XCTUnwrap(drift, "S5 nudge \(ctx)")
                    XCTAssertEqual(d.nights, wantDrift["nights"].int, "S5 nudge nights \(ctx)")
                    XCTAssertEqual(d.signals.map(\.rawValue), wantDrift["signals"].array.compactMap(\.string), ctx)
                    XCTAssertEqual(d.headline, wantDrift["headline"].string, ctx)
                    XCTAssertEqual(d.doctorLine, wantDrift["doctor_line"].string, ctx)
                    // N1 and N2 on the phone's own nudge.
                    XCTAssertTrue((3...14).contains(d.nights), "N1 \(ctx)")   // the promise's numbers, not the code's
                    XCTAssertEqual(!d.doctorLine.isEmpty, d.nights >= 5, "N2 \(ctx)")
                    nudges += 1
                    if !d.doctorLine.isEmpty { doctorLines += 1 }
                }
                checked += 1
            }
        }
        // The months really reach the interesting cases, so the checks above are not empty.
        XCTAssertGreaterThanOrEqual(checked, 400)
        XCTAssertGreaterThan(nudges, 10)
        XCTAssertGreaterThan(doctorLines, 2)
        XCTAssertGreaterThan(blankReadiness, 0)
        XCTAssertGreaterThan(learning, 5)   // the short months: Readiness still learning (S4)
    }
}
