import XCTest
@testable import RingDiaryCore

final class FirstSetupTests: XCTestCase {
    func testSetupShowsUntilItsLastScreenAndNeverOnAPhoneInUse() {
        XCTAssertTrue(FirstSetup.isShown(step: nil, inUse: false, newerDatabase: false))
        // A phone that used Raavu before this version stored no step.
        XCTAssertFalse(FirstSetup.isShown(step: nil, inUse: true, newerDatabase: false))
        // Once the ring is saved the phone is in use, and the last screen is still to come.
        for step in [FirstSetup.Step.ring, .next] {
            XCTAssertTrue(FirstSetup.isShown(step: step, inUse: true, newerDatabase: false))
            XCTAssertFalse(FirstSetup.isShown(step: step, inUse: true, newerDatabase: true))
        }
        XCTAssertFalse(FirstSetup.isShown(step: nil, inUse: false, newerDatabase: true))
    }

    func testTheMainButtonGoesOnOnlyWithARingSaved() {
        XCTAssertEqual(FirstSetup.action(ringSaved: false, searched: false), .look)
        XCTAssertEqual(FirstSetup.action(ringSaved: false, searched: true), .lookAgain)
        XCTAssertEqual(FirstSetup.action(ringSaved: true, searched: false), .goOn)
        XCTAssertEqual(FirstSetup.action(ringSaved: true, searched: true), .goOn)
    }

    func testTheResultSaysOnlyWhatIsKnown() {
        XCTAssertEqual(FirstSetup.result(loggingIsOn: true, clockSet: true),
                       "Overnight logging is on. The ring's clock is set.")
        for logging in [Bool?.none, false] {
            XCTAssertFalse(FirstSetup.result(loggingIsOn: logging, clockSet: false).contains("logging is on"))
            XCTAssertFalse(FirstSetup.result(loggingIsOn: logging, clockSet: false).contains("clock"))
        }
    }

    func testTheChangesOnTheRingAreSaidBeforeTheTap() {
        XCTAssertEqual(FirstSetup.changes.count, 2)
        XCTAssertTrue(FirstSetup.changes[0].contains("logging"))
        XCTAssertTrue(FirstSetup.changes[1].contains("clock"))
    }

    func testOnlyAnotherModelsNameIsMarked() {
        for name in ["R09_AB12", " r09_ab12", nil, "", "  "] { XCTAssertFalse(FirstSetup.isOtherModel(name), name ?? "nil") }
        for name in ["R02_AB12", "R10_AB12", "Ring"] { XCTAssertTrue(FirstSetup.isOtherModel(name), name) }
    }

    func testTheWords() {
        let texts = [FirstSetup.promise, FirstSetup.supported, FirstSetup.changesTitle, FirstSetup.pairing, FirstSetup.done]
            + FirstSetup.steps + FirstSetup.changes + FirstSetup.nextLines.flatMap { [$0.title, $0.detail] }
        for text in texts {
            for word in ["Mac", "\u{2014}", "diagnos", "vilya", "Roshi"] {
                XCTAssertFalse(text.contains(word), "\(word): \(text)")
            }
        }
    }
}
