import XCTest
@testable import RingDiaryCore

final class ReleaseNotesTests: XCTestCase {
    func testTheNotesShowOnlyInTheVersionTheyWereWrittenFor() {
        XCTAssertEqual(ReleaseNotes.shown(appVersion: ReleaseNotes.current.version), .current)
        for other in [ReleaseNotes.current.version + "1", "0.6.0", "0.5.2", "0.6", "?", ""] {
            XCTAssertNil(ReleaseNotes.shown(appVersion: other), other)
        }
    }

    func testTheVersionLineNamesTheBuild() {
        XCTAssertEqual(ReleaseNotes.versionText(app: "0.6.0", build: "202612230500"), "0.6.0 (202612230500)")
    }

    func testTheDateIsTheReleaseDayInThePhonesLanguage() {
        let notes = ReleaseNotes(version: "1.2.3", day: "2026-01-01", changes: [])
        XCTAssertEqual(notes.dayText(locale: Locale(identifier: "en_US")), "January 1, 2026")
        XCTAssertEqual(notes.dayText(locale: Locale(identifier: "en_GB")), "1 January 2026")
        // A phone whose own calendar is the Buddhist one still shows the year the changelog has.
        XCTAssertEqual(notes.dayText(locale: Locale(identifier: "en_US@calendar=buddhist"))?.contains("2026"), true)
        XCTAssertNotNil(ReleaseNotes.current.dayText())
    }

    func testADayThatIsNoDateShowsNothing() {
        for day in ["", "soon", "2026-13-40", "2026-02-29", "2026-04-31"] {
            XCTAssertNil(ReleaseNotes(version: "1.2.3", day: day, changes: []).dayText(), day)
        }
    }

    func testWhatsNewIsShortAndPlain() {
        let changes = ReleaseNotes.current.changes
        XCTAssertTrue((1...6).contains(changes.count))
        XCTAssertEqual(Set(changes).count, changes.count)
        for change in changes {
            XCTAssertTrue(change.hasSuffix("."), change)
            XCTAssertLessThanOrEqual(change.count, 110, change)
            for word in ["Mac", "Xcode", "Apple ID", "install", "`", "issue", "PR "] {
                XCTAssertFalse(change.contains(word), "\(word) in: \(change)")
            }
        }
    }
}
