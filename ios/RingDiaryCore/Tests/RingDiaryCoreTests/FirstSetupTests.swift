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

    private func sync(running: Bool = false, stepsOnly: Bool = false, whole: Bool, logging: Bool?, time: Bool) -> FirstSetup.FirstSync {
        FirstSetup.FirstSync(running: running, stepsOnly: stepsOnly, readInWhole: whole, loggingIsOn: logging, timeSent: time)
    }

    /// Every mix of the three facts, with nothing running, a whole sync and a steps-only read.
    func testTheFirstSyncIsDoneOnlyWithAllThreeFacts() {
        for whole in [true, false] {
            for logging in [Bool?.none, false, true] {
                for time in [true, false] {
                    let allDone = whole && logging == true && time
                    let still = sync(whole: whole, logging: logging, time: time)
                    XCTAssertEqual(still.isDone, allDone, "\(still)")
                    XCTAssertEqual(still.offersSync, !allDone, "\(still)")
                    // A steps-only read can't finish what is missing, so it changes nothing here.
                    XCTAssertEqual(sync(running: true, stepsOnly: true, whole: whole, logging: logging, time: time), still)
                    // A whole sync shows as running, also one tried again later, and what is done stays said.
                    let running = sync(running: true, whole: whole, logging: logging, time: time)
                    XCTAssertTrue(running.isRunning, "\(running)")
                    XCTAssertEqual(running.isDone, allDone)
                    XCTAssertFalse(running.offersSync)
                    var done: [String] = []
                    if logging == true { done.append("The ring confirmed its settings. It records overnight.") }
                    if time { done.append("Raavu sent the time to your ring.") }
                    XCTAssertEqual(running.result, done)
                    XCTAssertTrue(Set(done).isSubset(of: still.result))
                    XCTAssertEqual(running.tonight, still.tonight)
                }
            }
        }
    }

    /// The settings are confirmed and the time is sent, then the connection drops at the last request (the
    /// battery): both stay, and the app that is opened again still offers the sync. RingKit's
    /// `testADropAtTheLastRequestKeepsTheSettingsAndTheTimeButIsNotComplete` runs that sync.
    func testADropAtTheEndOfTheFirstSyncIsStillSaidAfterARelaunch() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        func relaunched(_ log: PhoneSyncLog) throws -> PhoneSyncLog {
            try JSONDecoder().decode(PhoneSyncLog.self, from: JSONEncoder().encode(log))
        }
        XCTAssertEqual(FirstSetup.Step(rawValue: FirstSetup.Step.next.rawValue), .next)
        for outcome in [PhoneSyncLog.Outcome.failed, .partial] {
            let log = try relaunched(PhoneSyncLog().recording(outcome, full: true, startedAt: start, heldBySystem: false, stepsRead: true))
            let stopped = sync(whole: log.lastFullSync != nil, logging: true, time: true)
            XCTAssertTrue(stopped.offersSync, "\(outcome)")
            XCTAssertEqual(stopped.result, ["The ring confirmed its settings. It records overnight.", "Raavu sent the time to your ring.",
                                            "Raavu hasn't finished a full sync yet."])
            // A steps-only read in between finishes nothing; the retry does.
            let opened = try relaunched(log.recording(.complete, full: false, startedAt: start + 1900, heldBySystem: false,
                                                      stepsRead: true, stepsOnly: true))
            XCTAssertFalse(sync(whole: opened.lastFullSync != nil, logging: true, time: true).isDone)
            let retried = try relaunched(opened.recording(.complete, full: true, startedAt: start + 2000, heldBySystem: false))
            XCTAssertTrue(sync(whole: retried.lastFullSync != nil, logging: true, time: true).isDone)
        }
    }

    func testTheResultSaysOnlyWhatIsKnown() {
        XCTAssertEqual(sync(whole: true, logging: true, time: true).result,
                       ["The ring confirmed its settings. It records overnight.", "Raavu sent the time to your ring."])
        for logging in [Bool?.none, false] {
            let lines = sync(whole: false, logging: logging, time: false).result
            XCTAssertTrue(lines[0].contains("may not record"), lines[0])
            XCTAssertTrue(lines[0].contains("next sync that reads"), "a steps-only sync skips the settings")
        }
        // Without a note of it, the time may still have gone out and the settings may have been read.
        let unknown = sync(whole: false, logging: nil, time: false).result
        XCTAssertTrue(unknown[1].hasPrefix("The clock update is still pending."), unknown[1])
        for word in ["hasn't been sent", "haven't been read"] { XCTAssertFalse(unknown.joined().contains(word), word) }
        // A ring needn't answer when the time is sent, so its clock is never called set.
        XCTAssertFalse(sync(whole: true, logging: true, time: true).result.joined().contains("clock"))
        // A saved ring can be out of reach.
        XCTAssertEqual(FirstSetup.ringSaved("R09 one"), "Ring saved: R09 one")
    }

    /// The card and the paragraph under it agree: what the settings say about tonight, and the clock apart.
    func testTonightSaysTheSameAsTheResult() {
        for whole in [true, false] {
            for time in [true, false] {
                let confirmed = sync(whole: whole, logging: true, time: time)
                XCTAssertTrue(confirmed.result[0].contains("It records overnight"))
                XCTAssertTrue(confirmed.tonight.hasPrefix("It records by itself."))
                XCTAssertEqual(confirmed.tonight.contains("clock update"), !time)
                XCTAssertEqual(FirstSetup.nextLines(confirmed)[0].detail, confirmed.tonight)
                for logging in [Bool?.none, false] {
                    let open = sync(whole: whole, logging: logging, time: time)
                    XCTAssertTrue(open.tonight.contains("may not record"))
                    XCTAssertFalse((open.result + [open.tonight]).joined().contains("It records"))
                }
            }
        }
    }

    /// After a tap on the wrong ring: the list shows again while the search runs and after it, and goes once a ring answers.
    func testASavedRingCanBeChosenAgain() {
        XCTAssertTrue(FirstSetup.isChoosing(ringSaved: false, finding: false, searched: false))
        XCTAssertFalse(FirstSetup.isChoosing(ringSaved: true, finding: false, searched: false))
        XCTAssertTrue(FirstSetup.isChoosing(ringSaved: true, finding: true, searched: false))
        XCTAssertTrue(FirstSetup.isChoosing(ringSaved: true, finding: false, searched: true))
        // The saved ring stays until then, so Continue does too.
        XCTAssertEqual(FirstSetup.action(ringSaved: true, searched: true), .goOn)
    }

    /// Choose my ring is on the Ring tab, so a problem that names it says what to tap here, or the way there.
    func testAProblemThatNeedsTheRingTabSaysHowToGetThere() throws {
        for problem in [SyncProblem.anotherRingPaired, .ringNotRecognised] {
            let usual = try XCTUnwrap(RingWording.text(for: problem))
            // On the setup screen only its own button is named, once.
            let here = try XCTUnwrap(FirstSetup.problemText(problem, step: .ring))
            XCTAssertTrue(here.contains(", tap Choose another ring and ") || here.contains(", then tap Choose another ring and "), here)
            for word in ["Choose my ring", "Ring tab"] { XCTAssertFalse(here.contains(word), here) }
            XCTAssertEqual(here.prefix(100), usual.prefix(100))
            XCTAssertEqual(FirstSetup.problemText(problem, step: .next), usual + " To get there from here, tap Start using Raavu. Then open the Ring tab and tap Choose my ring again.")
        }
        // Somebody else's ring may have been read already: its readings don't go by themselves.
        for words in ["stays on this iPhone and counts as yours", "someone else's", "Ring tab > Settings > Delete all my data"] {
            XCTAssertTrue(FirstSetup.chooseAnotherNote.contains(words), words)
        }
        // An answer is missing, but not necessarily one with history.
        let partial = try XCTUnwrap(FirstSetup.problemText(.partial, step: .next))
        for word in ["gap", "data didn't come"] { XCTAssertFalse(partial.contains(word), word) }
        for problem in [nil, .notFound, .interrupted, .bluetoothOff] as [SyncProblem?] {
            XCTAssertEqual(FirstSetup.problemText(problem, step: .next), RingWording.text(for: problem))
        }
    }

    func testARingThatIsNotKnownToBeAnR09IsMarked() {
        for name in ["R09_TEST", " r09_test", "COLMI R09_TEST"] { XCTAssertNil(FirstSetup.modelNote(name), name) }
        for name in ["R02_TEST", "R10_TEST", "Ring", "COLMI Ringlight"] { XCTAssertEqual(FirstSetup.modelNote(name), FirstSetup.otherModel, name) }
        for name in [nil, "", "  "] { XCTAssertEqual(FirstSetup.modelNote(name), FirstSetup.unknownModel) }
        // The name of a new R09, seen on a real ring; its model isn't in it.
        for name in ["COLMI Ring 2", " COLMI Ring"] { XCTAssertEqual(FirstSetup.modelNote(name), FirstSetup.brandName, name) }
    }

    /// Only the rings that read the same wait; the others can be tapped.
    func testRingsThatReadTheSameCantBeChosenBeforeOneIsAlone() {
        let names: [String?] = ["COLMI Ring 2", "R09 one", " COLMI RING 2", nil, " "]
        XCTAssertEqual(names.map { FirstSetup.mustBeAlone($0, among: names) }, [true, false, true, true, true])
        for name in names { XCTAssertFalse(FirstSetup.mustBeAlone(name, among: [name, "R09 two"])) }
    }

    func testTheWords() {
        var texts = [FirstSetup.promise, FirstSetup.supported, FirstSetup.changesTitle, FirstSetup.pairing, FirstSetup.done,
                     FirstSetup.syncRunning, FirstSetup.laterSyncRunning, FirstSetup.partial, FirstSetup.canContinue, FirstSetup.unknownModel, FirstSetup.sameNamesNote, FirstSetup.looksTheSame]
        texts += FirstSetup.steps
        texts += RingWording.firstSyncChanges(.standard)
        for logging in [Bool?.none, false, true] {
            let state = sync(whole: logging == true, logging: logging, time: logging == true)
            texts += state.result
            for line in FirstSetup.nextLines(state) { texts += [line.title, line.detail] }
        }
        for text in texts {
            for word in ["Mac", "\u{2014}", "diagnos"] {
                XCTAssertFalse(text.contains(word), "\(word): \(text)")
            }
        }
    }
}
