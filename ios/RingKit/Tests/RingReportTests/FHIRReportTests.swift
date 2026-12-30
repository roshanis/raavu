// RingReportTests: the FHIR R4 file. Its shape, codes, units, times and identifiers, read back with
// JSONSerialization. Synthetic data only. With REPORT_SAMPLE_DIR set, the sample files are also
// written there, for the HL7 validator (not part of the test run).
import Foundation
import XCTest
import RingReport
import RingScores
import RingTime

final class FHIRReportTests: XCTestCase {
    private let chicago: (WallMinute) -> Int = { w in
        // A fixed rule for tests: -05:00 before 2026-11-01T02:00, -06:00 from then on.
        w < WallMinute(iso: "2026-11-01T02:00")! ? -5 * 3600 : -6 * 3600
    }

    private func parse(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func resources(_ bundle: [String: Any]) -> [[String: Any]] {
        ((bundle["entry"] as? [[String: Any]]) ?? []).compactMap { $0["resource"] as? [String: Any] }
    }

    func testBundleHoldsPatientDeviceAndOneObservationPerReading() throws {
        let report = ReportSample.report(lastDay: RingDay(iso: "2026-11-22")!, length: .days30)
        let bundle = try parse(FHIRReport.json(report, seed: "test", offsetSeconds: chicago))
        XCTAssertEqual(bundle["resourceType"] as? String, "Bundle")
        XCTAssertEqual(bundle["type"] as? String, "collection")
        XCTAssertEqual(bundle["timestamp"] as? String, "2026-11-22T08:15:00-06:00")
        let all = resources(bundle)
        XCTAssertEqual(all[0]["resourceType"] as? String, "Patient")
        XCTAssertEqual((all[0]["name"] as? [[String: Any]])?.first?["text"] as? String, "Sample Person")
        XCTAssertEqual(all[1]["resourceType"] as? String, "Device")
        XCTAssertEqual(all[1]["modelNumber"] as? String, "R09")
        XCTAssertNil(all[1]["manufacturer"])   // the app never names the ring's maker
        XCTAssertEqual((all[1]["deviceName"] as? [[String: Any]])?.first?["name"] as? String, "R09 smart ring")
        XCTAssertNil(String(describing: bundle).range(of: "colmi", options: .caseInsensitive))
        let observations = all.dropFirst(2)
        let expected = ReportMetric.allCases.reduce(0) { n, m in n + report.days.filter { $0.value(m) != nil }.count }
        XCTAssertEqual(observations.count, expected)
        XCTAssertTrue(observations.allSatisfy { $0["resourceType"] as? String == "Observation" })
        XCTAssertTrue(observations.allSatisfy { $0["status"] as? String == "final" })
        // Every reference points at an entry of the bundle.
        let urls = Set(((bundle["entry"] as? [[String: Any]]) ?? []).compactMap { $0["fullUrl"] as? String })
        XCTAssertEqual(urls.count, all.count)
        for o in observations {
            XCTAssertTrue(urls.contains(((o["subject"] as? [String: Any])?["reference"] as? String) ?? ""))
            XCTAssertTrue(urls.contains(((o["device"] as? [String: Any])?["reference"] as? String) ?? ""))
        }
    }

    func testEachMeasureHasItsCodesUnitAndCategory() throws {
        let d = RingDay(iso: "2026-11-20")!
        let night = ReportNight(start: WallMinute(iso: "2026-11-19T23:10")!, end: WallMinute(iso: "2026-11-20T06:52")!)
        let day = ReportDay(date: d, night: night, restingHR: 54, hrv: 41.26, spo2: 96.44, skinTempC: 33.456, steps: 8412)
        let report = DoctorReport(window: ReportWindow(lastDay: d, length: .days30),
                                  made: WallMinute(iso: "2026-11-20T09:00")!, name: nil, days: [day])
        let text = FHIRReport.json(report, seed: "s", offsetSeconds: chicago)
        let all = resources(try parse(text))
        XCTAssertNil(all[0]["name"])   // no name typed: a Patient with no name
        var byID: [String: [String: Any]] = [:]
        for r in all { if let id = r["id"] as? String { byID[id] = r } }
        func check(_ id: String, codes: [String], system: String, value: String, ucum: String, category: String,
                   file: StaticString = #filePath, line: UInt = #line) {
            guard let o = byID[id] else { return XCTFail("no \(id)", file: file, line: line) }
            let coding = ((o["code"] as? [String: Any])?["coding"] as? [[String: Any]]) ?? []
            XCTAssertEqual(coding.compactMap { $0["code"] as? String }, codes, file: file, line: line)
            XCTAssertTrue(coding.allSatisfy { $0["system"] as? String == system }, file: file, line: line)
            let q = (o["valueQuantity"] as? [String: Any]) ?? [:]
            // The writer rounds each value itself, so the file holds exactly this text. Check the
            // text, not a number read back: Apple's reader can turn 96.4 into 96.40000000000001.
            XCTAssertTrue(text.contains("\"value\": \(value),") || text.contains("\"value\": \(value)\n"),
                          "no value \(value) in the file", file: file, line: line)
            XCTAssertEqual((q["value"] as? NSNumber)?.doubleValue ?? .nan, Double(value)!, accuracy: 1e-9,
                           file: file, line: line)
            XCTAssertEqual(q["code"] as? String, ucum, file: file, line: line)
            XCTAssertEqual(q["system"] as? String, "http://unitsofmeasure.org", file: file, line: line)
            let cat = ((o["category"] as? [[String: Any]])?.first?["coding"] as? [[String: Any]])?.first
            XCTAssertEqual(cat?["code"] as? String, category, file: file, line: line)
        }
        check("sleep-2026-11-20", codes: ["93832-4"], system: FHIRReport.loinc, value: "462", ucum: "min", category: "activity")
        check("restingHR-2026-11-20", codes: ["40443-4"], system: FHIRReport.loinc, value: "54", ucum: "/min", category: "activity")
        check("hrv-2026-11-20", codes: ["hrv-night"], system: FHIRReport.localSystem, value: "41.3", ucum: "ms", category: "activity")
        check("spo2-2026-11-20", codes: ["spo2-night"], system: FHIRReport.localSystem, value: "96.4", ucum: "%", category: "activity")
        check("skinTemp-2026-11-20", codes: ["39106-0"], system: FHIRReport.loinc, value: "33.46", ucum: "Cel", category: "activity")
        check("steps-2026-11-20", codes: ["41950-7"], system: FHIRReport.loinc, value: "8412", ucum: "/d", category: "activity")
        // Times: the night for night measures, midnight to midnight for steps, with the offset.
        let sleep = byID["sleep-2026-11-20"]?["effectivePeriod"] as? [String: String]
        XCTAssertEqual(sleep, ["start": "2026-11-19T23:10:00-06:00", "end": "2026-11-20T06:52:00-06:00"])
        XCTAssertEqual(byID["hrv-2026-11-20"]?["effectivePeriod"] as? [String: String], sleep)
        XCTAssertEqual(byID["steps-2026-11-20"]?["effectivePeriod"] as? [String: String],
                       ["start": "2026-11-20T00:00:00-06:00", "end": "2026-11-21T00:00:00-06:00"])
        XCTAssertEqual(all.count, 2 + 6)   // only the day with data
        // General wellness: no value is filed as a vital sign, none claims arterial blood or pulse oximetry,
        // and every observation carries the wellness note itself.
        for (id, o) in byID where o["resourceType"] as? String == "Observation" {
            let notes = ((o["note"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }
            XCTAssertTrue(notes.contains(ReportWording.wellnessNote), id)
            let text = String(describing: o).lowercased()
            for word in ["vital-signs", "arterial", "oximetry", "59408-5", "2708-6"] {
                XCTAssertFalse(text.contains(word), "\(id): \(word)")
            }
        }
    }

    func testEveryWrittenValueHasAtMostTwoDecimals() throws {
        // Pins the writer on every system: no value in the file carries float noise.
        let r = ReportSample.report(lastDay: RingDay(iso: "2026-11-22")!, length: .days90)
        let text = FHIRReport.json(r, seed: "s", offsetSeconds: chicago)
        let re = try NSRegularExpression(pattern: "\"value\": (-?[0-9.eE+-]+)")
        let ns = text as NSString
        let found = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        XCTAssertGreaterThan(found.count, 100)
        for m in found {
            let literal = ns.substring(with: m.range(at: 1))
            XCTAssertFalse(literal.contains("e") || literal.contains("E"), literal)
            let decimals = literal.split(separator: ".").dropFirst().first?.count ?? 0
            XCTAssertLessThanOrEqual(decimals, 2, literal)
        }
    }

    func testNightReadingsWithoutASleepRecordUseMidnightToSeven() throws {
        let d = RingDay(iso: "2026-10-30")!
        let report = DoctorReport(window: ReportWindow(lastDay: d, length: .days30), made: d.midnight,
                                  name: nil, days: [ReportDay(date: d, restingHR: 58)])
        let all = resources(try parse(FHIRReport.json(report, seed: "s", offsetSeconds: chicago)))
        let o = try XCTUnwrap(all.first { $0["id"] as? String == "restingHR-2026-10-30" })
        XCTAssertEqual(o["effectivePeriod"] as? [String: String],
                       ["start": "2026-10-30T00:00:00-05:00", "end": "2026-10-30T07:00:00-05:00"])
        XCTAssertNil(all.first { $0["id"] as? String == "sleep-2026-10-30" })
    }

    func testOffsetsAreWrittenWithSignHoursAndMinutes() {
        let w = WallMinute(iso: "2026-11-22T07:05")!
        XCTAssertEqual(FHIRReport.instant(w) { _ in 0 }, "2026-11-22T07:05:00+00:00")
        XCTAssertEqual(FHIRReport.instant(w) { _ in 19800 }, "2026-11-22T07:05:00+05:30")    // India
        XCTAssertEqual(FHIRReport.instant(w) { _ in -21600 }, "2026-11-22T07:05:00-06:00")
        XCTAssertEqual(FHIRReport.instant(w) { _ in 45 * 60 + 12 * 3600 }, "2026-11-22T07:05:00+12:45")
    }

    func testIdentifiersAreStablePerSeedAndDifferAcrossSeeds() throws {
        let shape = try NSRegularExpression(pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
        let a = FHIRReport.uuid("seed", "patient")
        XCTAssertEqual(a, FHIRReport.uuid("seed", "patient"))
        XCTAssertNotEqual(a, FHIRReport.uuid("seed", "device"))
        XCTAssertNotEqual(a, FHIRReport.uuid("other", "patient"))
        XCTAssertNotNil(shape.firstMatch(in: a, range: NSRange(a.startIndex..., in: a)))
        let report = ReportSample.report(lastDay: RingDay(iso: "2026-11-22")!, length: .days90)
        let text = FHIRReport.json(report, seed: "x", offsetSeconds: chicago)
        XCTAssertEqual(text, FHIRReport.json(report, seed: "x", offsetSeconds: chicago))   // same bytes
        let urls = ((try parse(text)["entry"] as? [[String: Any]]) ?? []).compactMap { $0["fullUrl"] as? String }
        XCTAssertEqual(Set(urls).count, urls.count)
        for u in urls {
            let id = String(u.dropFirst("urn:uuid:".count))
            XCTAssertTrue(u.hasPrefix("urn:uuid:"))
            XCTAssertNotNil(shape.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)), u)
        }
    }

    func testJSONTextEscapesAndKeepsKeyOrder() throws {
        let v = JSONText.object([("b", .string("q\"\\\n\u{01}é")), ("a", .array([.number("1.5"), .bool(true)])),
                                 ("e", .array([])), ("o", .object([]))])
        let text = v.text()
        XCTAssertEqual(text, "{\n  \"b\": \"q\\\"\\\\\\n\\u0001é\",\n  \"a\": [\n    1.5,\n    true\n  ],\n  \"e\": [],\n  \"o\": {}\n}\n")
        let back = try parse(text)
        XCTAssertEqual(back["b"] as? String, "q\"\\\n\u{01}é")
        // A name with quotes and other scripts survives the file.
        let d = RingDay(iso: "2026-11-20")!
        let report = DoctorReport(window: ReportWindow(lastDay: d, length: .days30), made: d.midnight,
                                  name: "Ann \"A\" \u{0D30}\u{0D4B}", days: [])
        let p = resources(try parse(FHIRReport.json(report, seed: "s", offsetSeconds: chicago)))[0]
        XCTAssertEqual((p["name"] as? [[String: Any]])?.first?["text"] as? String, "Ann \"A\" \u{0D30}\u{0D4B}")
    }

    func testWritesSampleFilesForTheValidatorWhenAsked() throws {
        guard let dir = ProcessInfo.processInfo.environment["REPORT_SAMPLE_DIR"] else { return }
        for length in ReportLength.allCases {
            for name in ["Sample Person", nil] as [String?] {
                let r = ReportSample.report(lastDay: RingDay(iso: "2026-11-22")!, length: length, name: name)
                let file = "\(dir)/sample-\(length.rawValue)\(name == nil ? "-noname" : "").fhir.json"
                try FHIRReport.json(r, seed: "sample", offsetSeconds: chicago)
                    .write(toFile: file, atomically: true, encoding: .utf8)
            }
        }
    }

    /// The ring's own HRV and SpO2 codes keep the code system they had before the app was renamed, so a
    /// reader matching (system, code) sees one key across reports made before and after the rename.
    func testTheLocalCodeSystemKeepsItsSpellingFromBeforeTheRename() {
        XCTAssertEqual(FHIRReport.localSystem, "https://github.com/roshanis/vilya/fhir/measure")
    }
}
