// RingScoresTests: Readiness's normal range alone (scores.normal_range and scores.range_text), on the
// hand-made lists of Golden/normal_range.json, written by tools/make_scores_golden.py. Synthetic data.
// States, counts, methods and text must match exactly. Resting heart rate uses only + - * / and
// sqrt, so its numbers match bit for bit; HRV goes through log and exp, which Apple's and Linux's
// C libraries may round differently in the last bit, so its numbers match to 1e-12 (relative).
import Foundation
import XCTest
@testable import RingScores
@testable import RingTestSupport

/// Compares one number of a normal-range status with the golden value.
func checkRangeNumber(_ e: GoldenJSON, _ v: Double?, _ kind: NormalRangeKind, _ ctx: String,
                      file: StaticString = #filePath, line: UInt = #line) {
    if e.isNull {
        XCTAssertNil(v, ctx, file: file, line: line)
        return
    }
    guard let want = e.double, let got = v else {
        XCTFail("missing \(ctx)", file: file, line: line)
        return
    }
    if kind == .restingHR {
        XCTAssertEqual(want, got, ctx, file: file, line: line)
    } else {
        // relative 1e-12; a value near 0 (the SD of equal nights on the log scale) uses 1e-12 absolute
        XCTAssertLessThanOrEqual(abs(want - got), 1e-12 * max(abs(want), 1.0), ctx, file: file, line: line)
    }
}

/// Compares a whole status (`readiness["ranges"][kind]`, or `normal_range`'s result with `method`).
func checkRangeStatus(_ e: GoldenJSON, _ s: NormalRangeStatus?, _ kind: NormalRangeKind, _ ctx: String,
                      method: GoldenJSON? = nil, file: StaticString = #filePath, line: UInt = #line) {
    guard let s else {
        XCTFail("missing status \(ctx)", file: file, line: line)
        return
    }
    XCTAssertEqual(e["state"].string, s.state.rawValue, ctx, file: file, line: line)
    let m = method ?? e["method"]
    XCTAssertEqual(m.string, s.method?.rawValue, ctx + " method", file: file, line: line)
    XCTAssertEqual(e["recent_nights"].int, s.recentNights, ctx + " recent_nights", file: file, line: line)
    XCTAssertEqual(e["baseline_nights"].int, s.baselineNights, ctx + " baseline_nights", file: file, line: line)
    checkRangeNumber(e["avg7"], s.avg7, kind, ctx + " avg7", file: file, line: line)
    checkRangeNumber(e["low"], s.low, kind, ctx + " low", file: file, line: line)
    checkRangeNumber(e["high"], s.high, kind, ctx + " high", file: file, line: line)
    checkRangeNumber(e["points"], s.points, kind, ctx + " points", file: file, line: line)
    checkRangeNumber(e["m7"], s.m7, kind, ctx + " m7", file: file, line: line)
    checkRangeNumber(e["mean"], s.mean, kind, ctx + " mean", file: file, line: line)
    checkRangeNumber(e["sd"], s.sd, kind, ctx + " sd", file: file, line: line)
    checkRangeNumber(e["half"], s.half, kind, ctx + " half", file: file, line: line)
    if let points = s.points {
        // the contributor's rounded part must match exactly on every platform
        if let want = e["points"].double { XCTAssertEqual(Py.roundToInt(want), Py.roundToInt(points), ctx) }
    }
}

final class NormalRangeGoldenTests: XCTestCase {
    func testEveryCase() throws {
        let url = RingScoresGoldenTests.goldenDir.appendingPathComponent("normal_range.json")
        let golden = try GoldenJSON.parse(Data(contentsOf: url))
        XCTAssertTrue(golden["about"].string?.hasPrefix("Synthetic data only") ?? false)
        let cases = golden["cases"].array
        XCTAssertGreaterThanOrEqual(cases.count, 40)
        var states = Set<String>()
        for c in cases {
            let name = c["name"].string ?? "?"
            guard let kind = NormalRangeKind(rawValue: c["kind"].string ?? "") else {
                XCTFail("bad kind in \(name)")
                continue
            }
            let nights: [Double?] = c["nights"].array.map { $0.isNull ? nil : $0.double }
            var status = Scores.normalRange(kind, nights: nights)
            XCTAssertNil(status.method, name)
            checkRangeStatus(c["expected"], status, kind, name, method: GoldenJSON.null)
            status.method = c["method"].string.flatMap(ContributorMethod.init(rawValue:))
            XCTAssertEqual(c["method"].string, status.method?.rawValue, name)
            if c["text"].isNull {
                XCTAssertNil(Scores.rangeText(kind, status), name)
            } else {
                XCTAssertEqual(c["text"].string, Scores.rangeText(kind, status), name)
            }
            states.insert(kind.rawValue + " " + status.state.rawValue)
        }
        for kind in ["hrv", "resting_hr"] {
            for state in ["below", "within", "above", "learning", "missing"] {
                XCTAssertTrue(states.contains(kind + " " + state), "\(kind) \(state) not covered")
            }
        }
    }
}
