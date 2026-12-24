// RingScoresTests: the early-warning nudge (BodyDrift) against body_drift.py, on the made-up weeks of
// Golden/body_drift.json (tools/make_drift_golden.py). Synthetic data only.
import Foundation
import RingTime
import XCTest
@testable import RingScores
@testable import RingTestSupport

final class BodyDriftGoldenTests: XCTestCase {
    private func loadGolden() throws -> GoldenJSON {
        let url = RingScoresGoldenTests.goldenDir.appendingPathComponent("body_drift.json")
        let golden = try GoldenJSON.parse(Data(contentsOf: url))
        XCTAssertTrue(golden["about"].string?.hasPrefix("Synthetic data only") ?? false)
        return golden
    }

    func testConstantsMatchBodyDriftPy() throws {
        let c = try loadGolden()["constants"]
        XCTAssertEqual(c["rhr_up_bpm"].double, BodyDrift.rhrUpBpm)
        XCTAssertEqual(c["hrv_down_fraction"].double, BodyDrift.hrvDownFraction)
        XCTAssertEqual(c["temp_up_c"].double, BodyDrift.tempUpC)
        XCTAssertEqual(c["usual_days"].int, BodyDrift.usualDays)
        XCTAssertEqual(c["usual_gap_days"].int, BodyDrift.usualGapDays)
        XCTAssertEqual(c["min_usual_nights"].int, BodyDrift.minUsualNights)
        XCTAssertEqual(c["min_signals_off"].int, BodyDrift.minSignalsOff)
        XCTAssertEqual(c["min_nights"].int, BodyDrift.minNights)
        XCTAssertEqual(c["doctor_line_nights"].int, BodyDrift.doctorLineNights)
        XCTAssertEqual(c["look_back_nights"].int, BodyDrift.lookBackNights)
    }

    func testEveryScenarioMatchesBodyDriftPy() throws {
        let golden = try loadGolden()
        var nudges = 0
        var doctorLines = 0
        for (name, scenario) in golden["scenarios"].object {
            var days: [RingDay: DayMetrics] = [:]
            for row in scenario["days"].array {
                let r = row.array
                let day = try XCTUnwrap(RingDay(iso: r[0].string ?? ""), name)
                days[day] = DayMetrics(date: day, restingHR: r[1].double, hrvNight: r[2].double, tempNight: r[3].double)
            }
            let metricsFor = { (d: RingDay) in days[d] ?? DayMetrics(date: d) }
            for (iso, want) in scenario["results"].object {
                let day = try XCTUnwrap(RingDay(iso: iso))
                let got = BodyDrift.compute(day: day, metricsFor: metricsFor)
                let ctx = "\(name) \(iso)"
                if want.isNull {
                    XCTAssertNil(got, ctx)
                    continue
                }
                let drift = try XCTUnwrap(got, ctx)
                nudges += 1
                XCTAssertEqual(want["nights"].int, drift.nights, ctx)
                XCTAssertEqual(want["signals"].array.compactMap(\.string), drift.signals.map(\.rawValue), ctx)
                XCTAssertEqual(want["headline"].string, drift.headline, ctx)
                XCTAssertEqual(want["doctor_line"].string, drift.doctorLine, ctx)
                if !drift.doctorLine.isEmpty { doctorLines += 1 }
            }
        }
        XCTAssertGreaterThan(nudges, 5)
        XCTAssertGreaterThan(doctorLines, 0)
    }

    /// The wording rules (FDA general wellness, docs/SCORES.md "Early-warning nudge"): no illness, no
    /// "abnormal", nothing about treatment.
    func testWordingNamesNoIllness() {
        let texts = [BodyDrift(nights: 3, signals: DriftSignal.allCases).headline,
                     BodyDrift(nights: 6, signals: []).doctorLine] + DriftSignal.allCases.map(\.words)
        let banned = ["abnormal", "sick", "ill", "infection", "fever", "covid", "flu", "disease", "diagnos",
                      "symptom", "treat", "medic", "warning", "alert"]
        for text in texts {
            let words = text.lowercased().split { !$0.isLetter }.map(String.init)
            for b in banned {
                XCTAssertFalse(words.contains { $0.hasPrefix(b) && (b != "ill" || $0 == "ill") }, "\(b) in \(text)")
            }
        }
    }
}
