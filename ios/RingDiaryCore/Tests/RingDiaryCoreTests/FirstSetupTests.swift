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

    func testTheFirstSyncStaysPendingUntilTheRingConfirmedAndTheTimeWasSent() {
        typealias Row = (running: Bool, logging: Bool?, time: Bool, FirstSetup.FirstSync)
        let rows: [Row] = [
            (true, nil, false, .running), (true, true, true, .running),
            (false, nil, false, .pending), (false, nil, true, .pending),
            (false, true, false, .pending),       // the clock step was skipped: the history was not read in whole
            (false, false, false, .unconfirmed),  // the ring read back other settings, with no sync error
            (false, false, true, .unconfirmed),
            (false, true, true, .done),
        ]
        for row in rows {
            let sync = FirstSetup.firstSync(running: row.running, loggingIsOn: row.logging, timeSent: row.time)
            XCTAssertEqual(sync, row.3, "\(row)")
            XCTAssertEqual(sync.offersSync, !row.running && row.3 != .done, "\(row)")
        }
    }

    /// Continue while the sync runs, the connection drops, the app is closed and opened again: the last screen
    /// has the stored step and the same two facts, so it still says what is missing.
    func testContinueThenAnInterruptedSyncIsStillSaidAfterARelaunch() throws {
        let stored = FirstSetup.Step.next.rawValue
        let step = try XCTUnwrap(FirstSetup.Step(rawValue: stored))
        XCTAssertTrue(FirstSetup.isShown(step: step, inUse: true, newerDatabase: false))
        let sync = FirstSetup.firstSync(running: false, loggingIsOn: nil, timeSent: false)
        XCTAssertTrue(sync.offersSync)
        XCTAssertFalse(FirstSetup.nextLines(sync)[0].detail.contains("doesn't have to be open"))
        XCTAssertTrue(FirstSetup.nextLines(.done)[0].detail.contains("doesn't have to be open"))
    }

    func testTheResultSaysOnlyWhatIsKnown() {
        XCTAssertEqual(FirstSetup.result(loggingIsOn: true, timeSent: true),
                       ["The ring confirmed its settings. It records overnight.", "Raavu sent the time to your ring."])
        for logging in [Bool?.none, false] {
            let lines = FirstSetup.result(loggingIsOn: logging, timeSent: false)
            XCTAssertTrue(lines[0].contains("may not record"), lines[0])
            XCTAssertTrue(lines[0].contains("next sync that reads"), "a steps-only sync skips the settings")
            XCTAssertTrue(lines[1].contains("hasn't been sent"), lines[1])
        }
        // A ring needn't answer when the time is sent, so its clock is never called set.
        XCTAssertFalse(FirstSetup.result(loggingIsOn: true, timeSent: true).joined().contains("clock"))
        // A saved ring can be out of reach.
        XCTAssertEqual(FirstSetup.ringSaved("R09 one"), "Ring saved: R09 one")
    }

    func testARingThatIsNotKnownToBeAnR09IsMarked() {
        for name in ["R09_TEST", " r09_test"] { XCTAssertNil(FirstSetup.modelNote(name), name) }
        for name in ["R02_TEST", "R10_TEST", "Ring"] { XCTAssertEqual(FirstSetup.modelNote(name), FirstSetup.otherModel, name) }
        for name in [nil, "", "  "] { XCTAssertEqual(FirstSetup.modelNote(name), FirstSetup.unknownModel) }
    }

    func testRingsThatReadTheSameAreSaid() {
        XCTAssertTrue(FirstSetup.sameNames(["R09 one", "R02", "R09 one"]))
        XCTAssertTrue(FirstSetup.sameNames([nil, " "]))
        for names in [[], ["R09 one"], ["R09 one", nil, "R09 two"]] as [[String?]] { XCTAssertFalse(FirstSetup.sameNames(names)) }
    }

    func testTheWords() {
        var texts = [FirstSetup.promise, FirstSetup.supported, FirstSetup.changesTitle, FirstSetup.pairing, FirstSetup.done,
                     FirstSetup.syncRunning, FirstSetup.canContinue, FirstSetup.unknownModel, FirstSetup.sameNamesNote]
        texts += FirstSetup.steps
        texts += RingWording.firstSyncChanges(.standard)
        for sync in [FirstSetup.FirstSync.pending, .done] {
            for line in FirstSetup.nextLines(sync) { texts += [line.title, line.detail] }
        }
        for logging in [Bool?.none, false, true] {
            texts += FirstSetup.result(loggingIsOn: logging, timeSent: logging == true)
        }
        for text in texts {
            for word in ["Mac", "\u{2014}", "diagnos"] {
                XCTAssertFalse(text.contains(word), "\(word): \(text)")
            }
        }
    }
}
