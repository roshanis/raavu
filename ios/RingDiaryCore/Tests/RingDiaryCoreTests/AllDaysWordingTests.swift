import XCTest
@testable import RingDiaryCore

final class AllDaysWordingTests: XCTestCase {
    func testTheTextsSayWhereTheFileGoesAndWhatIsNotInIt() {
        XCTAssertTrue(AllDaysWording.about.contains { $0.contains("leaves it only when you share it") })
        XCTAssertTrue(AllDaysWording.about.contains { $0.contains("dreams are not in it") })
        XCTAssertEqual(AllDaysWording.progress(60, of: 400), "Making the file\u{2026} 60 of 400 days")
        for text in AllDaysWording.all { XCTAssertTrue(text.canBeConverted(to: .utf8) && !text.contains("\u{2014}"), text) }
    }

    func testADaysTagsAreNamedInTheCardsOrder() {
        var log = DayTagLog(days: ["2026-12-01": ["travel", "from_a_newer_app", "alcohol"]])
        XCTAssertEqual(log.names(on: "2026-12-01"),
                       TagKind.allCases.filter { [.travel, .alcohol].contains($0) }.map(\.label) + ["from_a_newer_app"])
        log.toggleNothing(on: "2026-12-02")
        XCTAssertEqual(log.names(on: "2026-12-02"), ["Nothing to tag"])
        XCTAssertEqual(log.names(on: "2026-12-03"), [])
    }
}
