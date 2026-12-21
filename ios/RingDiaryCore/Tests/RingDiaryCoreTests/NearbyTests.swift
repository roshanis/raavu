import Foundation
import XCTest
@testable import RingDiaryCore

// Ring nearby's rules that do not depend on the meter: when a session may start, the daily limit, the
// "connected now" line, how a session ended, and every text. Numbers and days are made up.

final class NearbyPolicyTests: XCTestCase {
    func testMayStartOnlyWhenTheLinkIsFree() {
        XCTAssertTrue(NearbyPolicy.mayStart(syncRunning: false, choosingRing: false, linkHeld: false, testRunning: false))
        // Each of the four alone blocks.
        XCTAssertFalse(NearbyPolicy.mayStart(syncRunning: true, choosingRing: false, linkHeld: false, testRunning: false))
        XCTAssertFalse(NearbyPolicy.mayStart(syncRunning: false, choosingRing: true, linkHeld: false, testRunning: false))
        XCTAssertFalse(NearbyPolicy.mayStart(syncRunning: false, choosingRing: false, linkHeld: true, testRunning: false))
        XCTAssertFalse(NearbyPolicy.mayStart(syncRunning: false, choosingRing: false, linkHeld: false, testRunning: true))
        // And any mix of them.
        for mask in 1 ..< 16 {
            XCTAssertFalse(NearbyPolicy.mayStart(syncRunning: mask & 1 != 0, choosingRing: mask & 2 != 0,
                                                 linkHeld: mask & 4 != 0, testRunning: mask & 8 != 0), "\(mask)")
        }
    }

    func testLimits() {
        XCTAssertEqual(NearbyPolicy.connectSeconds, 20)
        XCTAssertEqual(NearbyPolicy.sessionSeconds, 180)
        XCTAssertEqual(NearbyPolicy.readIntervalSeconds, 1)
        XCTAssertEqual(NearbyPolicy.quietAfterTimeoutSeconds, 3)
        XCTAssertEqual(NearbyPolicy.readTimeoutSeconds, 2)
        XCTAssertEqual(NearbyPolicy.maxMisses, 5)
        XCTAssertEqual(NearbyPolicy.rangePollSeconds, 3)
        XCTAssertEqual(NearbyPolicy.maxSessionsPerDay, 10)
    }

    func testSessionsLeft() {
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: nil, today: "2026-11-19"), 10)
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: (day: "2026-11-19", count: 10), today: "2026-11-19"), 0)
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: (day: "2026-11-18", count: 10), today: "2026-11-19"), 10)
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: (day: "2026-11-19", count: 0), today: "2026-11-19"), 10)
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: (day: "2026-11-19", count: 3), today: "2026-11-19"), 7)
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: (day: "2026-11-19", count: 9), today: "2026-11-19"), 1)
        // Out-of-range counts and another day, also a later one.
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: (day: "2026-11-19", count: 12), today: "2026-11-19"), 0)
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: (day: "2026-11-19", count: -2), today: "2026-11-19"), 10)
        XCTAssertEqual(NearbyPolicy.sessionsLeft(stored: (day: "2026-11-20", count: 10), today: "2026-11-19"), 10)
    }
}

final class NearbyRangeTests: XCTestCase {
    func testOrder() {
        // Not allowed wins over everything.
        for power in [true, false, nil] as [Bool?] {
            for paired in [true, false, nil] as [Bool?] {
                XCTAssertEqual(NearbyRange.decide(notAllowed: true, poweredOn: power, paired: paired), .allowedNot)
            }
        }
        // Then off, whatever the paired answer.
        for paired in [true, false, nil] as [Bool?] {
            XCTAssertEqual(NearbyRange.decide(notAllowed: false, poweredOn: false, paired: paired), .off)
        }
        // Then power not known gives unknown, whatever the paired answer.
        for paired in [true, false, nil] as [Bool?] {
            XCTAssertEqual(NearbyRange.decide(notAllowed: false, poweredOn: nil, paired: paired), .unknown)
        }
        // Then paired: true, false, nil.
        XCTAssertEqual(NearbyRange.decide(notAllowed: false, poweredOn: true, paired: true), .inRange)
        XCTAssertEqual(NearbyRange.decide(notAllowed: false, poweredOn: true, paired: false), .notInRange)
        XCTAssertEqual(NearbyRange.decide(notAllowed: false, poweredOn: true, paired: nil), .unknown)
    }

    func testEachRangeHasItsLine() {
        XCTAssertEqual(NearbyWording.line(for: NearbyRange.allowedNot), RingWording.bluetoothNotAllowed)
        XCTAssertEqual(NearbyWording.line(for: NearbyRange.off), RingWording.bluetoothOff)
        XCTAssertEqual(NearbyWording.line(for: NearbyRange.unknown), NearbyWording.rangeUnknown)
        XCTAssertEqual(NearbyWording.line(for: NearbyRange.inRange), NearbyWording.inRange)
        XCTAssertEqual(NearbyWording.line(for: NearbyRange.notInRange), NearbyWording.notInRange)
    }
}

final class NearbyEndTests: XCTestCase {
    func testEachEndingHasItsLine() {
        XCTAssertEqual(NearbyWording.line(for: NearbyEnd.timeUp), NearbyWording.timeUp)
        XCTAssertEqual(NearbyWording.line(for: NearbyEnd.notHeld), NearbyWording.notInRange)
        XCTAssertEqual(NearbyWording.line(for: NearbyEnd.notReached), NearbyWording.notReached)
        XCTAssertEqual(NearbyWording.line(for: NearbyEnd.bluetoothOff), RingWording.bluetoothOff)
        XCTAssertEqual(NearbyWording.line(for: NearbyEnd.bluetoothNotAllowed), RingWording.bluetoothNotAllowed)
        XCTAssertEqual(NearbyWording.line(for: NearbyEnd.linkDropped), NearbyWording.linkLost)
        XCTAssertEqual(NearbyWording.line(for: NearbyEnd.signalUnreadable), NearbyWording.unreadable)
        XCTAssertEqual(NearbyWording.line(for: NearbyEnd.cancelled), NearbyWording.stopped)
        XCTAssertNil(NearbyWording.line(for: NearbyEnd.alreadyRunning))
    }
}

final class NearbyWordingTests: XCTestCase {
    /// Every text, with the functions' answers for a few values.
    private var allTexts: [String] {
        [NearbyWording.entry, NearbyWording.title, NearbyWording.about, NearbyWording.limits,
         NearbyWording.inRange, NearbyWording.notInRange, NearbyWording.rangeUnknown, NearbyWording.start,
         NearbyWording.again, NearbyWording.stop, NearbyWording.connecting, NearbyWording.starting,
         NearbyWording.closer, NearbyWording.further, NearbyWording.steady, NearbyWording.waiting,
         NearbyWording.hintSteady, NearbyWording.timeUp, NearbyWording.notReached, NearbyWording.linkLost,
         NearbyWording.unreadable, NearbyWording.busy, NearbyWording.dailyLimit, NearbyWording.stopped,
         NearbyWording.sampleMode,
         NearbyWording.timeLeft(seconds: 180), NearbyWording.timeLeft(seconds: 161), NearbyWording.timeLeft(seconds: 5),
         NearbyWording.signalBarValue(0), NearbyWording.signalBarValue(3), NearbyWording.signalBarValue(5)]
    }

    func testEveryTextIsExact() {
        let expected: [(String, String, String)] = [
            ("entry", NearbyWording.entry, "Ring nearby"),
            ("title", NearbyWording.title, "Ring nearby"),
            ("about", NearbyWording.about,
             "Walk around slowly with your phone. About once a second, Raavu reads how strong your ring's Bluetooth signal is and gives a rough idea whether you are getting closer or further. Raavu sends no command to the ring for this."),
            ("limits", NearbyWording.limits,
             "It works only while your ring is paired to this iPhone and within Bluetooth range. It shows no map and no distance, and it can't find a ring that is out of range, out of battery or connected to another phone or computer. Walls, your body and how you hold the phone change the signal, so give it a few seconds."),
            ("inRange", NearbyWording.inRange,
             "This iPhone is connected to your ring now, so it is within Bluetooth range."),
            ("notInRange", NearbyWording.notInRange,
             "This iPhone isn't connected to your ring right now. It may be out of range, out of battery or connected to another phone or computer."),
            ("rangeUnknown", NearbyWording.rangeUnknown, "Checking whether this iPhone is connected to your ring…"),
            ("start", NearbyWording.start, "Start looking"),
            ("again", NearbyWording.again, "Look again"),
            ("stop", NearbyWording.stop, "Stop"),
            ("connecting", NearbyWording.connecting, "Connecting to your ring…"),
            ("starting", NearbyWording.starting, "Reading the signal…"),
            ("closer", NearbyWording.closer, "Closer"),
            ("further", NearbyWording.further, "Further"),
            ("steady", NearbyWording.steady, "About the same"),
            ("waiting", NearbyWording.waiting, "No new reading. Hold still for a moment."),
            ("hintSteady", NearbyWording.hintSteady, "Move a few steps and watch the word."),
            ("timeUp", NearbyWording.timeUp,
             "Stopped after 3 minutes to save battery. Tap Look again to go on."),
            ("notReached", NearbyWording.notReached,
             "Raavu couldn't reach your ring. It may be out of range, out of battery or connected to another phone or computer. Try again from another room."),
            ("linkLost", NearbyWording.linkLost,
             "The connection to your ring dropped. It may now be out of range. Go back to where the signal was stronger and tap Look again."),
            ("unreadable", NearbyWording.unreadable,
             "This iPhone is connected to your ring, so it is within Bluetooth range, but it can't read how strong the signal is right now."),
            ("busy", NearbyWording.busy, "Your ring is syncing. You can start when the sync is done."),
            ("dailyLimit", NearbyWording.dailyLimit,
             "That's 10 looks today. To save your ring's battery, Ring nearby can look again tomorrow."),
            ("stopped", NearbyWording.stopped, "Stopped."),
            ("sampleMode", NearbyWording.sampleMode, "Ring nearby needs your own ring."),
        ]
        for (name, text, exact) in expected {
            XCTAssertEqual(text, exact, name)
        }
        XCTAssertTrue(NearbyWording.about.hasSuffix(" Raavu sends no command to the ring for this."))
        XCTAssertEqual(NearbyWording.dailyLimit,
                       "That's 10 looks today. To save your ring's battery, Ring nearby can look again tomorrow.")
        XCTAssertEqual(NearbyWording.signalBarValue(3), "Signal 3 of 5")
    }

    func testNoEmDash() {
        for text in allTexts {
            XCTAssertFalse(text.contains("\u{2014}"), text)
        }
    }

    func testNoFindMy() {
        for text in allTexts {
            XCTAssertFalse(text.lowercased().contains("find my"), text)
        }
    }

    func testNoClaims() {
        let words = ["accurate", "precise", "safe", "safety", "harmless", "lost", "stolen", "metres", "meters",
                     "doctor", "nothing is sent"]
        for text in allTexts {
            for word in words {
                XCTAssertFalse(text.lowercased().contains(word), "\(word): \(text)")
            }
        }
    }

    func testTimeLeft() {
        XCTAssertEqual(NearbyWording.timeLeft(seconds: 161), "2:41 left")
        XCTAssertEqual(NearbyWording.timeLeft(seconds: 5), "0:05 left")
        XCTAssertEqual(NearbyWording.timeLeft(seconds: 180), "3:00 left")
        XCTAssertEqual(NearbyWording.timeLeft(seconds: 60), "1:00 left")
        XCTAssertEqual(NearbyWording.timeLeft(seconds: 0), "0:00 left")
        XCTAssertEqual(NearbyWording.timeLeft(seconds: -3), "0:00 left")
    }
}
