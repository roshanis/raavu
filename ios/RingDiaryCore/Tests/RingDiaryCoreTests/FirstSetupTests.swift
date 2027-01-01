import XCTest
@testable import RingDiaryCore

final class FirstSetupTests: XCTestCase {
    func testSetupShowsUntilItsLastScreenAndNeverOnAPhoneInUse() {
        XCTAssertTrue(FirstSetup.isShown(step: nil, inUse: false, newerDatabase: false))
        // A phone that used Raavu before this version stored no step.
        XCTAssertFalse(FirstSetup.isShown(step: nil, inUse: true, newerDatabase: false))
        // Once the ring is saved the phone is in use, and the tour is still to come.
        for step in [FirstSetup.Step.ring, .example, .tour] {
            XCTAssertTrue(FirstSetup.isShown(step: step, inUse: true, newerDatabase: false))
            XCTAssertFalse(FirstSetup.isShown(step: step, inUse: true, newerDatabase: true))
        }
        XCTAssertFalse(FirstSetup.isShown(step: nil, inUse: false, newerDatabase: true))
    }

    func testAnInterruptedSetupGoesOnWhereItWas() {
        for step in [FirstSetup.Step.ring, .example, .tour] { XCTAssertEqual(FirstSetup.Step(stored: step.rawValue), step) }
        // Updated in the middle of a setup: 0.7.1's last screen is the ring's screen now.
        XCTAssertEqual(FirstSetup.Step(stored: "next"), .ring)
        for other in [nil, "", "later"] { XCTAssertNil(FirstSetup.Step(stored: other)) }
    }

    /// One thing at a time: get it ready, look, tap it, pair it, and the ring that is saved.
    func testTheRingsScreenFollowsTheSearchAndTheTap() {
        func phase(_ saved: Bool = false, finding: Bool = false, connecting: Bool = false, searched: Bool = false, found: Int = 0) -> FirstSetup.RingPhase {
            FirstSetup.phase(ringSaved: saved, finding: finding, connecting: connecting, searched: searched, found: found)
        }
        XCTAssertEqual(phase(), .ready)
        XCTAssertEqual(phase(finding: true), .looking)
        XCTAssertEqual(phase(searched: true), .nothingFound)
        XCTAssertEqual(phase(searched: true, found: 1), .found)
        // The tap keeps the list, and the model searches or connects under one flag.
        XCTAssertEqual(phase(finding: true, connecting: true, searched: true, found: 2), .connecting)
        XCTAssertEqual(phase(true), .saved)
        // After a tap on the wrong ring: the list shows again while the search runs and after it.
        XCTAssertEqual(phase(true, finding: true), .looking)
        XCTAssertEqual(phase(true, searched: true, found: 1), .found)
        XCTAssertEqual(phase(true, searched: true), .nothingFound)
    }

    func testTheSearchStartsWithAButtonAndSaysTheChangesBeforeATap() {
        XCTAssertEqual(FirstSetup.RingPhase.ready.search, "Look for my ring")
        XCTAssertTrue(FirstSetup.steps[2].contains("Tap Look for my ring."), "the step names the button")
        for phase in FirstSetup.RingPhase.allCases {
            XCTAssertFalse(phase.title.isEmpty)
            // A ring can be tapped in one phase only, and what that changes is said there and on the screen before it.
        }
        for phase in [FirstSetup.RingPhase.looking, .connecting, .saved] { XCTAssertNil(phase.search) }
        for phase in [FirstSetup.RingPhase.nothingFound, .found] { XCTAssertEqual(phase.search, "Look again") }
    }

    /// Three steps, never back to an earlier one on the way to a saved ring.
    func testTheSignSaysHowFarAlongSetupIs() {
        let way: [FirstSetup.RingPhase] = [.ready, .looking, .nothingFound, .looking, .found, .connecting, .saved]
        XCTAssertEqual(way.map(\.position), ["Step 1 of 3"] + Array(repeating: "Step 2 of 3", count: 5) + ["Step 3 of 3"])
        XCTAssertEqual(Set(way), Set(FirstSetup.RingPhase.allCases))
    }

    /// Which finger, which way round, how snug, and charged first (#238). General advice: it promises nothing about the readings.
    func testHowToWearTheRing() {
        let words = FirstSetup.wearing.joined(separator: " ")
        for part in ["Charge it fully before the first night", "index finger", "palm side", "snug but comfortable"] {
            XCTAssertTrue(words.contains(part), part)
        }
        for promise in ["accura", "precis", "reading", "better", "correct"] { XCTAssertFalse(words.lowercased().contains(promise), promise) }
        for line in FirstSetup.wearing { XCTAssertLessThanOrEqual(line.count, 115, line) }
    }

    /// The short words name everything the ring is set to record, and nothing that is turned off.
    func testTheChangesNameWhatTheRingWillRecord() {
        for stress in [true, false] {
            for oxygen in [true, false] {
                var prefs = RingLoggingPreferences.standard
                prefs.stressEnabled = stress
                prefs.spo2Enabled = oxygen
                let changes = FirstSetup.changes(prefs)
                XCTAssertEqual(changes.count, RingWording.firstSyncChanges(prefs).count)
                for always in ["heart rate", "HRV", "skin temperature", "overnight", "earlier settings are replaced"] {
                    XCTAssertTrue(changes[0].contains(always), changes[0])
                }
                XCTAssertEqual(changes[0].contains("stress"), stress)
                XCTAssertEqual(changes[0].contains("blood oxygen"), oxygen)
                for word in ["as your readings", "time"] { XCTAssertTrue(changes[1].contains(word), changes[1]) }
            }
        }
    }

    func testTheRingIsCalledReadyOnlyWhenEverythingIsDone() {
        XCTAssertEqual(FirstSetup.savedTitle(sync(whole: true, logging: true, time: true)), "Your ring is ready")
        XCTAssertEqual(FirstSetup.savedTitle(sync(running: true, whole: false, logging: nil, time: false)), "Getting your ring ready")
        for state in [sync(whole: false, logging: true, time: true), sync(whole: true, logging: false, time: true), sync(whole: true, logging: true, time: false)] {
            XCTAssertEqual(FirstSetup.savedTitle(state), "Your ring needs another sync")
            XCTAssertTrue(state.offersSync)
            XCTAssertEqual(FirstSetup.nextLines(state).map(\.title), ["Wear your ring tonight"])
        }
        XCTAssertEqual(FirstSetup.nextLines(sync(whole: true, logging: true, time: true)).count, 3)
        XCTAssertTrue(FirstSetup.FirstSync.unfinished.contains(FirstSetup.syncAgain))
    }

    func testTheTourComesOnce() {
        XCTAssertEqual(FirstSetup.goOn(tourSeen: false), "See what Raavu can do")
        XCTAssertEqual(FirstSetup.goOn(tourSeen: true), FirstSetup.done)
    }

    /// Today before the first night. "Set up" is said only when all three facts are known: a ring with nothing stored can end a
    /// whole sync without confirming that it records overnight (Codex on PR 259). Then nothing sends a person to pull down.
    func testTheFirstDayIsNotAnError() {
        for running in [true, false] {
            for whole in [true, false] {
                for logging in [Bool?.none, false, true] {
                    for time in [true, false] {
                        let state = sync(running: running, whole: whole, logging: logging, time: time)
                        let line = FirstSetup.firstDay(hasRing: true, sync: state)
                        XCTAssertEqual(line.contains("is set up"), whole && logging == true && time, line)
                        XCTAssertEqual(line.contains("pull down to sync"), state.offersSync, line)
                        XCTAssertEqual(line.contains("is reading your ring"), running && !state.isDone, line)
                        XCTAssertEqual(line.contains("needs another sync"), whole && !running && !state.isDone, line)
                        XCTAssertTrue(FirstSetup.firstDay(hasRing: false, sync: state).contains("set up a ring"))
                    }
                }
            }
        }
    }

    /// All three things a tap does are said before one is possible, in the same words before the search and above the rings.
    func testWhatATapDoesIsSaidInOneLine() {
        for words in ["its readings to yours", "what it records", "its clock"] {
            XCTAssertTrue(FirstSetup.changesInShort.contains(words), words)
        }
        XCTAssertTrue(FirstSetup.beforeTheSearch.hasSuffix(FirstSetup.changesInShort))
        XCTAssertTrue(FirstSetup.onlyYours.hasSuffix(FirstSetup.changesInShort))
        XCTAssertLessThanOrEqual(FirstSetup.onlyYours.count, 115)   // a ring is near it at the largest text size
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
        XCTAssertEqual(FirstSetup.Step(stored: FirstSetup.Step.ring.rawValue), .ring)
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

    /// The birds make the ring only when the title says the same in words, and never fly for a sync that has stopped.
    func testTheBirdsSayNoMoreThanTheWords() {
        let nothing = sync(whole: false, logging: nil, time: false)
        for phase in FirstSetup.RingPhase.allCases where phase != .saved {
            let waits = phase == .looking || phase == .connecting
            XCTAssertEqual(FirstSetup.birds(phase, sync: nothing), waits ? .flying : nil, "\(phase)")
        }
        for running in [true, false] {
            for whole in [true, false] {
                for logging in [true, false, nil] {
                    for time in [true, false] {
                        let now = sync(running: running, whole: whole, logging: logging, time: time)
                        let birds = FirstSetup.birds(.saved, sync: now)
                        XCTAssertEqual(birds == .ring, now.isDone)
                        XCTAssertEqual(birds == nil, now.offersSync)
                        if birds == .ring { XCTAssertEqual(FirstSetup.savedTitle(now), FirstSetup.RingPhase.saved.title) }
                    }
                }
            }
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
                XCTAssertEqual(confirmed.tonight.contains("clock is set"), !time)
                XCTAssertEqual(FirstSetup.nextLines(confirmed)[0].detail, confirmed.tonight)
                for logging in [Bool?.none, false] {
                    let open = sync(whole: whole, logging: logging, time: time)
                    XCTAssertTrue(open.tonight.contains("may not record"))
                    XCTAssertFalse((open.result + [open.tonight]).joined().contains("It records"))
                }
            }
        }
    }

    /// Choose my ring is on the Ring tab, so a problem that names it says what to tap here.
    func testAProblemThatNeedsTheRingTabNamesTheButtonHere() throws {
        for problem in [SyncProblem.anotherRingPaired, .ringNotRecognised] {
            let usual = try XCTUnwrap(RingWording.text(for: problem))
            let here = try XCTUnwrap(FirstSetup.problemText(problem))
            XCTAssertTrue(here.contains(", tap Choose another ring and ") || here.contains(", then tap Choose another ring and "), here)
            for word in ["Choose my ring", "Ring tab"] { XCTAssertFalse(here.contains(word), here) }
            XCTAssertEqual(here.prefix(100), usual.prefix(100))
        }
        // Somebody else's ring may have been read already: its readings don't go by themselves.
        for words in ["stays on this iPhone and counts as yours", "someone else's", "Raavu's Settings > Delete all my data"] {
            XCTAssertTrue(FirstSetup.chooseAnotherNote.contains(words), words)
        }
        // An answer is missing, but not necessarily one with history.
        let partial = try XCTUnwrap(FirstSetup.problemText(.partial))
        for word in ["gap", "data didn't come"] { XCTAssertFalse(partial.contains(word), word) }
        for problem in [nil, .notFound, .interrupted, .bluetoothOff] as [SyncProblem?] {
            XCTAssertEqual(FirstSetup.problemText(problem), RingWording.text(for: problem))
        }
    }

    /// Before the first ring: what a wrong tap would do, to both people, and the way out.
    func testTheQuestionBeforeTheFirstRing() {
        for words in ["can't tell whose ring", "read their data as yours", "could change their ring's settings", "Tap Cancel", "away from other rings"] {
            XCTAssertTrue(FirstSetup.firstRing.contains(words), words)
        }
        XCTAssertTrue(FirstSetup.keepClose.contains("other rings away"))
        // iOS keeps a wrongly chosen ring paired, also after Raavu's data is deleted.
        XCTAssertTrue(FirstSetup.chooseAnotherNote.contains("Forget This Device"))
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
                     FirstSetup.laterSyncRunning, FirstSetup.question, FirstSetup.yes, FirstSetup.no, FirstSetup.onlyYours, FirstSetup.openSettings,
                     FirstSetup.keepSaved, FirstSetup.beforeTheSearch, FirstSetup.pairedFirst, FirstSetup.keepClose, FirstSetup.allowBluetooth, FirstSetup.allowBluetoothHow, FirstSetup.openWithoutRing, FirstSetup.haveRing, FirstSetup.FirstSync.unfinished, FirstSetup.partial, FirstSetup.canContinue, FirstSetup.unknownModel, FirstSetup.sameNamesNote, FirstSetup.looksTheSame, FirstSetup.firstRingTitle, FirstSetup.firstRing, FirstSetup.firstRingYes]
        texts += FirstSetup.steps
        texts += RingWording.firstSyncChanges(.standard) + FirstSetup.changes(.standard)
        texts += FirstSetup.RingPhase.allCases.map(\.title)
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
        // Which ring works is said by its model.
        XCTAssertEqual(FirstSetup.supported, "Raavu is made for the R09 ring. Other rings haven't been tested yet.")
    }
}
