// RingReportTests: every day in one CSV file. Synthetic data only.
import XCTest
@testable import RingReport
import RingScores
import RingTime

final class AllDaysExportTests: XCTestCase {
    private let made = WallMinute(iso: "2026-11-20T09:00")!

    private func row(_ iso: String) -> AllDaysRow { AllDaysRow(numbers: ReportDay(date: RingDay(iso: iso)!)) }

    private var full: AllDaysRow {
        let night = ReportNight(start: WallMinute(iso: "2026-11-19T23:10")!, end: WallMinute(iso: "2026-11-20T06:52")!)
        return AllDaysRow(numbers: ReportDay(date: RingDay(iso: "2026-11-20")!, night: night, restingHR: 54.4, hrv: 41.26,
                                             spo2: 96.44, skinTempC: 33.456, steps: 8412),
                          stages: ["light": 240, "deep": 80, "rem": 90, "awake": 52], stress: 31.6, distanceM: 6100,
                          activeHours: 9, sleep: 82, readiness: 77, activity: 90, tags: ["Alcohol", "Late meal"], felt: "Good",
                          tagAmounts: ["Alcohol: 3 or more", "Late meal: No"])
    }

    /// The columns of layout 1. This list only ever grows at the end: an old file must keep opening the same way.
    func testTheColumnsStayAndOnlyGrowAtTheEnd() {
        let layout1 = ["date", "bed_start", "bed_end", "time_in_bed_min", "asleep_min", "light_min", "deep_min", "rem_min",
                       "awake_min", "resting_hr_bpm", "hrv_ms", "spo2_pct", "skin_temp_c", "stress", "steps", "distance_m",
                       "active_hours", "sleep_score", "readiness_score", "activity_score", "tags", "felt", "tag_amounts"]
        XCTAssertEqual(Array(AllDaysExport.columns.map(\.name).prefix(layout1.count)), layout1)
        XCTAssertEqual(Set(AllDaysExport.columns.map(\.name)).count, AllDaysExport.columns.count)
        // The same names as the export of the report's days, where both have the number.
        for field in DataExport.fields { XCTAssertTrue(layout1.contains(field.name), field.name) }
    }

    func testARowPerDayThenTheExplanation() throws {
        let text = try XCTUnwrap(AllDaysExport.csv([row("2026-11-19"), full], made: made))
        let lines = text.components(separatedBy: "\r\n")
        XCTAssertTrue(lines[0].hasPrefix("date,bed_start,"))
        XCTAssertEqual(lines[1], "2026-11-19" + String(repeating: ",", count: AllDaysExport.columns.count - 1))
        XCTAssertEqual(lines[2], "2026-11-20,2026-11-19 23:10,2026-11-20 06:52,462,410,240,80,90,52,54,41.3,96.4,33.46,32,"
                       + "8412,6100,9,82,77,90,Alcohol; Late meal,Good,Alcohol: 3 or more; Late meal: No")
        XCTAssertEqual(lines[3], "")
        XCTAssertEqual(lines[4], "About this file")
        XCTAssertTrue(lines[5].contains("2026-11-19 to 2026-11-20") && lines[5].contains("on 2026-11-20 09:00."), lines[5])
        XCTAssertTrue(text.contains("A night under 3 hours or over 16 hours has no sleep times and no minutes here."))
        // Every column is explained, in its order, after the title.
        let start = try XCTUnwrap(lines.firstIndex(of: "What the columns mean")) + 1
        let explained = lines[start..<(start + AllDaysExport.columns.count)].map { String($0.prefix { $0 != "," }) }
        XCTAssertEqual(explained, AllDaysExport.columns.map(\.name))
        XCTAssertEqual(Array(lines.dropFirst(start + AllDaysExport.columns.count)), [""])
        // Plain ASCII, so that every program shows it right without asking for an encoding.
        XCTAssertTrue(text.unicodeScalars.allSatisfy(\.isASCII))
        XCTAssertNil(AllDaysExport.csv([], made: made))
        XCTAssertEqual(AllDaysExport.fileName(last: RingDay(iso: "2026-11-20")!), "Raavu all days to 2026-11-20.csv")
    }

    func testAMissingReadingIsEmptyAndZeroStepsAreZero() throws {
        var day = row("2026-11-20")
        day.numbers = ReportDay(date: day.numbers.date, restingHR: 0, hrv: .nan, steps: 0)
        day.stress = 0
        day.stages = ["deep": 80]   // its sleep record is left out (shorter than 3 hours), so its stages are too
        let cells = try XCTUnwrap(AllDaysExport.csv([day], made: made)).components(separatedBy: "\r\n")[1]
        XCTAssertEqual(cells, "2026-11-20,,,,,,,,,,,,,,0,,,,,,,,")
    }

    func testACellIsQuotedWhenNeededAndNeverAFormula() {
        XCTAssertEqual(AllDaysExport.cell("Late meal"), "Late meal")
        XCTAssertEqual(AllDaysExport.cell("a,b"), "\"a,b\"")
        XCTAssertEqual(AllDaysExport.cell("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(AllDaysExport.cell("a\r\nb"), "\"a\r\nb\"")
        // A comma or a quote with an accent after it is one character, and still ends or opens a cell.
        XCTAssertEqual(AllDaysExport.cell("a,\u{301}b"), "\"a,\u{301}b\"")
        XCTAssertEqual(AllDaysExport.cell("a\"\u{301}b"), "\"a\"\"\u{301}b\"")
        XCTAssertEqual(AllDaysExport.cell("=\u{301}1"), "'=\u{301}1")
        for bad in ["=1+1", "+1", "-1", "@x"] { XCTAssertEqual(AllDaysExport.cell(bad), "'" + bad) }
    }

    func testNothingInTheFileNamesARingOrAPerson() throws {
        let text = try XCTUnwrap(AllDaysExport.csv([full], made: made))
        for word in ["Patient", "Device", "R09", "Colmi", "urn:uuid"] { XCTAssertFalse(text.contains(word), word) }
        XCTAssertNil(text.range(of: #"[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}"#, options: .regularExpression))
    }
}
