import Foundation
import XCTest
@testable import RingDiaryCore

// Ring nearby's meter (the meter's block in NearbySignal.swift): SignalTrend, AnnouncementGate,
// NearbyReading, NearbyMeter and the refusal line. Every reading is made up.

/// Feeds `values` to `trend`, one every `step` seconds from `start`, and returns each event with its time.
@discardableResult
private func feed(_ trend: inout SignalTrend, _ values: [Int?], from start: Double, step: Double = 1)
    -> [(at: Double, event: SignalEvent)] {
    var events: [(at: Double, event: SignalEvent)] = []
    for (i, value) in values.enumerated() {
        let t = start + Double(i) * step
        if let event = trend.add(dBm: value, at: t) { events.append((t, event)) }
    }
    return events
}

/// A trend whose first level is `dBm`: three equal readings at 0, 1 and 2 s.
private func settled(at dBm: Int) -> SignalTrend {
    var trend = SignalTrend()
    feed(&trend, [dBm, dBm, dBm], from: 0)
    return trend
}

final class NearbySignalTests: XCTestCase {
    func testTheNumbers() {
        XCTAssertEqual(SignalTrend.validRange, -110 ... -1)
        XCTAssertEqual(SignalTrend.windowSeconds, 8)
        XCTAssertEqual(SignalTrend.windowCount, 5)
        XCTAssertEqual(SignalTrend.stepDB, 6)
        XCTAssertEqual(SignalTrend.settleSeconds, 5)
        XCTAssertEqual(SignalTrend.barSteps, [-60, -70, -80, -90])
        XCTAssertEqual(AnnouncementGate.spacingSeconds, 3)
    }

    func testStartsWithoutALevelUntilThreeReadings() {
        var trend = SignalTrend()
        XCTAssertEqual(trend.state, .starting)
        XCTAssertNil(trend.level)
        XCTAssertEqual(trend.bars, 0)
        XCTAssertNil(trend.add(dBm: -70, at: 0))
        XCTAssertEqual(trend.state, .starting)
        XCTAssertNil(trend.level)
        XCTAssertNil(trend.add(dBm: -70, at: 1))
        XCTAssertEqual(trend.state, .starting)
        XCTAssertNil(trend.level)
        XCTAssertEqual(trend.bars, 0)
        // The third reading makes the first level: About the same, and no event.
        XCTAssertNil(trend.add(dBm: -70, at: 2))
        XCTAssertEqual(trend.state, .steady)
        XCTAssertEqual(trend.level, -70)
        XCTAssertEqual(trend.reference, -70)
        XCTAssertEqual(trend.bars, 4)
    }

    func testMedianIgnoresOneSpike() {
        var trend = SignalTrend()
        XCTAssertTrue(feed(&trend, [-70, -70, -45, -70, -70], from: 0).isEmpty)
        XCTAssertEqual(trend.state, .steady)
        XCTAssertEqual(trend.level, -70)
        // A spike down is ignored the same way.
        XCTAssertTrue(feed(&trend, [-95, -70, -70], from: 5).isEmpty)
        XCTAssertEqual(trend.state, .steady)
        XCTAssertEqual(trend.level, -70)
    }

    func testSixDecibelsUpIsCloserFiveIsNot() {
        var five = settled(at: -80)
        XCTAssertTrue(feed(&five, [-75, -75, -75, -75, -75], from: 3).isEmpty)
        XCTAssertEqual(five.level, -75)
        XCTAssertEqual(five.state, .steady)
        XCTAssertEqual(five.reference, -80)

        var six = settled(at: -80)
        let events = feed(&six, [-74, -74, -74], from: 3)
        XCTAssertEqual(events.map(\.event), [.closer])
        XCTAssertEqual(events.map(\.at), [5])   // when the median reaches -74
        XCTAssertEqual(six.state, .closer)
        XCTAssertEqual(six.level, -74)
        XCTAssertEqual(six.reference, -74)
    }

    func testSixDecibelsDownIsFurther() {
        var five = settled(at: -70)
        XCTAssertTrue(feed(&five, [-75, -75, -75, -75, -75], from: 3).isEmpty)
        XCTAssertEqual(five.state, .steady)

        var six = settled(at: -70)
        let events = feed(&six, [-76, -76, -76], from: 3)
        XCTAssertEqual(events.map(\.event), [.further])
        XCTAssertEqual(six.state, .further)
        XCTAssertEqual(six.reference, -76)
    }

    func testReferenceMovesAfterEachChange() {
        var trend = settled(at: -80)
        let events = feed(&trend, [-74, -74, -74, -68, -68, -68], from: 3)
        // Walking steadily towards the ring: one event per 6 dB, also while already Closer.
        XCTAssertEqual(events.map(\.event), [.closer, .closer])
        XCTAssertEqual(events.map(\.at), [5, 8])
        XCTAssertEqual(trend.reference, -68)
        XCTAssertEqual(trend.state, .closer)
        // And back: one event per 6 dB down.
        let back = feed(&trend, [-74, -74, -74, -80, -80, -80], from: 9)
        XCTAssertEqual(back.map(\.event), [.further, .further])
        XCTAssertEqual(trend.reference, -80)
    }

    func testSettlingIsNoEvent() {
        var trend = settled(at: -80)
        XCTAssertEqual(feed(&trend, [-74, -74, -74], from: 3).map(\.event), [.closer])   // at 5 s
        XCTAssertTrue(feed(&trend, [-74, -74, -74, -74, -74], from: 6).isEmpty)          // 6 to 10 s
        XCTAssertEqual(trend.state, .steady)
    }

    func testSettlesToAboutTheSameAfterFiveSeconds() {
        var trend = settled(at: -80)
        feed(&trend, [-74, -74, -74], from: 3)   // Closer at 5 s
        feed(&trend, [-74, -74, -74, -74], from: 6)
        XCTAssertEqual(trend.state, .closer)     // 9 s: 4 s since the step
        XCTAssertNil(trend.add(dBm: -74, at: 10))
        XCTAssertEqual(trend.state, .steady)     // 10 s: exactly 5 s since the step

        var further = settled(at: -70)
        feed(&further, [-76, -76, -76], from: 3)   // Further at 5 s
        XCTAssertNil(further.add(dBm: -76, at: 10))
        XCTAssertEqual(further.state, .steady)
    }

    func testDoesNotSettleBeforeFiveSeconds() {
        var trend = settled(at: -80)
        feed(&trend, [-74, -74, -74], from: 3)   // Closer at 5 s
        XCTAssertNil(trend.add(dBm: -74, at: 9.9))
        XCTAssertEqual(trend.state, .closer)
        // A new step restarts the 5 s.
        feed(&trend, [-68, -68, -68], from: 10)   // Closer again at 12 s
        XCTAssertNil(trend.add(dBm: -68, at: 16.5))
        XCTAssertEqual(trend.state, .closer)
        XCTAssertNil(trend.add(dBm: -68, at: 17))
        XCTAssertEqual(trend.state, .steady)
    }

    func testAMissStillMovesTheClock() {
        // The settle check runs at every call that leaves a level, a miss included.
        var trend = settled(at: -80)
        feed(&trend, [-74, -74, -74], from: 3)   // Closer at 5 s
        XCTAssertNil(trend.add(dBm: nil, at: 10))
        XCTAssertEqual(trend.level, -74)
        XCTAssertEqual(trend.state, .steady)
    }

    func testInvalidValuesAreIgnored() {
        var trend = SignalTrend()
        XCTAssertNil(trend.add(dBm: -70, at: 0))
        XCTAssertTrue(feed(&trend, [127, 0, 5, -111, nil], from: 1).isEmpty)
        XCTAssertEqual(trend.state, .starting)   // still one reading in the window
        XCTAssertNil(trend.level)
        XCTAssertNil(trend.add(dBm: -70, at: 6))
        XCTAssertNil(trend.level)                // two
        XCTAssertNil(trend.add(dBm: -70, at: 7))
        XCTAssertEqual(trend.level, -70)         // three
        // Once there is a level, invalid values do not move it.
        XCTAssertTrue(feed(&trend, [127, 0, 5, -111, 127], from: 7.1, step: 0.1).isEmpty)
        XCTAssertEqual(trend.level, -70)
        XCTAssertEqual(trend.state, .steady)
        // The ends of the valid range are readings.
        var ends = SignalTrend()
        feed(&ends, [-110, -1, -1], from: 0)
        XCTAssertEqual(ends.level, -1)
        XCTAssertTrue(SignalTrend.validRange.contains(-110) && SignalTrend.validRange.contains(-1))
        for value in [127, 0, 5, -111] { XCTAssertFalse(SignalTrend.validRange.contains(value), "\(value)") }
    }

    func testOldReadingsDropOutAfterEightSeconds() {
        var trend = settled(at: -70)               // readings at 0, 1 and 2 s
        XCTAssertNil(trend.add(dBm: nil, at: 8))
        XCTAssertEqual(trend.level, -70)           // the reading at 0 s is exactly 8 s old: still in
        XCTAssertNil(trend.add(dBm: nil, at: 8.5))
        XCTAssertNil(trend.level)                  // it is now more than 8 s old: two readings left
        XCTAssertEqual(trend.state, .waiting)
        XCTAssertEqual(trend.bars, 0)

        // Old readings drop out also when they would change the level: -50 at 0 s goes before it counts.
        var old = SignalTrend()
        feed(&old, [-50, nil, nil, nil, nil, nil, nil, nil, nil], from: 0)   // -50 at 0, misses to 8 s
        XCTAssertNil(old.add(dBm: -80, at: 9))
        XCTAssertNil(old.add(dBm: -80, at: 10))
        XCTAssertNil(old.level)                    // -50 is out, so only two readings
        XCTAssertEqual(old.state, .starting)
    }

    func testWaitingKeepsTheReference() {
        var trend = settled(at: -70)               // readings at 0, 1 and 2 s; reference -70
        XCTAssertTrue(feed(&trend, [nil, nil, nil], from: 3, step: 3).isEmpty)   // misses at 3, 6 and 9 s
        XCTAssertEqual(trend.state, .waiting)
        XCTAssertEqual(trend.reference, -70)
        XCTAssertNil(trend.add(dBm: nil, at: 11))
        XCTAssertEqual(trend.state, .waiting)
        XCTAssertNil(trend.add(dBm: -64, at: 12))
        XCTAssertNil(trend.add(dBm: -64, at: 13))
        XCTAssertEqual(trend.state, .waiting)
        // The level comes back 6 dB above the kept reference: Closer.
        XCTAssertEqual(trend.add(dBm: -64, at: 14), .closer)
        XCTAssertEqual(trend.state, .closer)
        XCTAssertEqual(trend.reference, -64)

        // Back from waiting within 6 dB of the reference: no event, and the kept trend goes on (a step
        // more than 5 s ago has settled).
        var kept = settled(at: -80)
        feed(&kept, [-74, -74, -74], from: 3)      // Closer at 5 s; readings at 1 to 5 s in the window
        XCTAssertNil(kept.add(dBm: nil, at: 11.5))
        XCTAssertEqual(kept.state, .waiting)       // only the readings at 4 and 5 s are left
        XCTAssertNil(kept.add(dBm: -72, at: 12))
        XCTAssertEqual(kept.level, -74)
        XCTAssertEqual(kept.state, .steady)
        XCTAssertEqual(kept.reference, -74)
    }

    func testFourReadingsUseTheNewestThree() {
        var trend = SignalTrend()
        feed(&trend, [-40, -40, -80], from: 0)
        XCTAssertEqual(trend.level, -40)
        XCTAssertEqual(trend.add(dBm: -80, at: 3), .further)
        // The newest three are -40, -80, -80: -80. All four would give -60 (mean of the middle two), the
        // oldest three -40.
        XCTAssertEqual(trend.level, -80)
    }

    func testAtMostTheNewestFive() {
        var trend = SignalTrend()
        feed(&trend, [-40, -40, -40, -40, -90, -90, -90], from: 0, step: 0.5)
        // Seven readings within 8 s: the newest five are -40, -40, -90, -90, -90, so -90. The median of
        // all seven would be -40.
        XCTAssertEqual(trend.level, -90)
    }

    func testBarSteps() {
        let expected: [(Int, Int)] = [(-1, 5), (-60, 5), (-61, 4), (-70, 4), (-71, 3), (-80, 3), (-81, 2),
                                      (-90, 2), (-91, 1), (-110, 1)]
        for (dBm, bars) in expected {
            XCTAssertEqual(settled(at: dBm).bars, bars, "\(dBm) dBm")
        }
        XCTAssertEqual(SignalTrend().bars, 0)
    }

    func testAnnouncementGateAllowsOnePerThreeSeconds() {
        var gate = AnnouncementGate()
        XCTAssertTrue(gate.allows(at: 10))
        XCTAssertFalse(gate.allows(at: 11))      // dropped, not queued
        XCTAssertFalse(gate.allows(at: 12.9))
        XCTAssertTrue(gate.allows(at: 13))       // 3 s after the last one let through
        XCTAssertFalse(gate.allows(at: 15.9))
        XCTAssertTrue(gate.allows(at: 16))
        XCTAssertTrue(gate.allows(at: 40))
        // Dropped events never come back later: nothing is held for the next call.
        var quiet = AnnouncementGate()
        XCTAssertTrue(quiet.allows(at: 0))
        XCTAssertFalse(quiet.allows(at: 1))
        XCTAssertFalse(quiet.allows(at: 2))
        XCTAssertTrue(quiet.allows(at: 3))
        XCTAssertFalse(quiet.allows(at: 3))
    }
}

final class NearbyReadingTests: XCTestCase {
    func testTwoEqualReadingsInARowAreTwoChanges() {
        let first = NearbyReading(sequence: 1, dBm: -70, at: .seconds(4))
        let second = NearbyReading(sequence: 2, dBm: -70, at: .seconds(4))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, NearbyReading(sequence: 1, dBm: -70, at: .seconds(4)))
        XCTAssertNotEqual(NearbyReading(sequence: 3, dBm: nil, at: .seconds(5)),
                          NearbyReading(sequence: 3, dBm: -70, at: .seconds(5)))
        XCTAssertEqual(NearbyReading(sequence: 3, dBm: nil, at: .milliseconds(5_500)).at, .seconds(5.5))
    }
}

/// Feeds `values` to `meter` as readings numbered from `first`, one every `step` seconds from `start`.
private func take(_ meter: inout NearbyMeter, _ values: [Int?], from start: Double, step: Double = 1, first: Int = 1) {
    for (i, value) in values.enumerated() {
        let at = Duration.milliseconds(Int(((start + Double(i) * step) * 1000).rounded()))
        meter.take(NearbyReading(sequence: first + i, dBm: value, at: at))
    }
}

final class NearbyMeterTests: XCTestCase {
    func testStartsEmpty() {
        let meter = NearbyMeter()
        XCTAssertEqual(meter.readings, 0)
        XCTAssertEqual(meter.state, .starting)
        XCTAssertEqual(meter.bars, 0)
        XCTAssertNil(meter.level)
        XCTAssertNil(meter.event)
        XCTAssertEqual(meter.eventCount, 0)
        XCTAssertEqual(meter.word, "Reading the signal…")
        XCTAssertEqual(meter.voiceOverValue, "Reading the signal…")
    }

    func testItFollowsTheTrendReadingByReading() {
        // The meter shows what SignalTrend says for the same readings, misses included.
        let values: [Int?] = [-80, nil, -79, -81, 127, -74, -73, -72, nil, -70, -71, -90, -91, -92, nil, nil, nil]
        var meter = NearbyMeter()
        var trend = SignalTrend()
        for (i, value) in values.enumerated() {
            meter.take(NearbyReading(sequence: i + 1, dBm: value, at: .seconds(i)))
            _ = trend.add(dBm: value, at: Double(i))
            XCTAssertEqual(meter.state, trend.state, "reading \(i + 1)")
            XCTAssertEqual(meter.bars, trend.bars, "reading \(i + 1)")
            XCTAssertEqual(meter.level, trend.level, "reading \(i + 1)")
            XCTAssertEqual(meter.readings, i + 1)
        }
    }

    func testTheTimeIsTakenWithItsFraction() {
        XCTAssertEqual(NearbyMeter.seconds(.seconds(4)), 4)
        XCTAssertEqual(NearbyMeter.seconds(.milliseconds(5_500)), 5.5)
        XCTAssertEqual(NearbyMeter.seconds(.milliseconds(2_999)), 2.999, accuracy: 1e-12)
        XCTAssertEqual(NearbyMeter.seconds(.microseconds(1)), 0.000_001, accuracy: 1e-15)
        XCTAssertEqual(NearbyMeter.seconds(.zero), 0)
        // A step of 2.999 s is still inside the 3 s, so the gate holds the second event back: the fraction
        // counts. (With whole seconds only, 2.999 s would look like 2 s and 3.5 s like 3 s.)
        var meter = NearbyMeter()
        take(&meter, [-90, -90, -90], from: 0, step: 0.5)
        take(&meter, [-60, -60, -60], from: 1.5, step: 0.5, first: 4)        // Closer at 2.5 s, played
        XCTAssertEqual(meter.eventCount, 1)
        take(&meter, [-90, -90], from: 3.0, step: 0.5, first: 7)
        meter.take(NearbyReading(sequence: 9, dBm: -90, at: .milliseconds(5_499)))   // Further at 5.499 s
        XCTAssertEqual(meter.state, .further)
        XCTAssertEqual(meter.eventCount, 1)                                    // 2.999 s after the last one
    }

    func testEachEventLetThroughCountsOnce() {
        var meter = NearbyMeter()
        take(&meter, [-90, -90, -90], from: 0)
        XCTAssertEqual(meter.state, .steady)
        XCTAssertNil(meter.event)
        XCTAssertEqual(meter.eventCount, 0)                 // the first level is no event
        take(&meter, [-60, -60, -60], from: 3, first: 4)    // Closer at 5 s
        XCTAssertEqual(meter.state, .closer)
        XCTAssertEqual(meter.event, .closer)
        XCTAssertEqual(meter.eventCount, 1)
        take(&meter, [-60, -60, -60, -60, -60, -60], from: 6, first: 7)   // settles: no event
        XCTAssertEqual(meter.state, .steady)
        XCTAssertEqual(meter.event, .closer)
        XCTAssertEqual(meter.eventCount, 1)
        take(&meter, [-90, -90, -90], from: 12, first: 13)  // Further at 14 s
        XCTAssertEqual(meter.state, .further)
        XCTAssertEqual(meter.event, .further)
        XCTAssertEqual(meter.eventCount, 2)
        XCTAssertEqual(meter.readings, 15)
    }

    func testAnEventInsideThreeSecondsIsNotPlayedAndDoesNotRestartTheThreeSeconds() {
        var meter = NearbyMeter()
        take(&meter, [-90, -90, -90], from: 0, step: 0.5)                  // About the same at 1 s
        take(&meter, [-60, -60, -60], from: 1.5, step: 0.5, first: 4)      // Closer at 2.5 s: played
        XCTAssertEqual(meter.event, .closer)
        XCTAssertEqual(meter.eventCount, 1)
        take(&meter, [-90, -90, -90], from: 3.0, step: 0.5, first: 7)      // Further at 4 s: 1.5 s later
        XCTAssertEqual(meter.state, .further)                               // the word still changes
        XCTAssertEqual(meter.event, .closer)                                // but nothing is played
        XCTAssertEqual(meter.eventCount, 1)
        take(&meter, [-60, -60, -60], from: 4.5, step: 0.5, first: 10)     // Closer at 5.5 s
        // 3 s after the last event played (2.5 s), so it is played; had the dropped event at 4 s started
        // the 3 s again, this one (1.5 s after it) would be dropped too.
        XCTAssertEqual(meter.state, .closer)
        XCTAssertEqual(meter.event, .closer)
        XCTAssertEqual(meter.eventCount, 2)
    }

    func testVoiceOverValueWordForWord() {
        var meter = NearbyMeter()
        XCTAssertEqual(meter.voiceOverValue, "Reading the signal…")
        take(&meter, [-75, -75, -75], from: 0)
        XCTAssertEqual(meter.word, "About the same")
        XCTAssertEqual(meter.voiceOverValue, "About the same, Signal 3 of 5")
        take(&meter, [-62, -62, -62], from: 3, first: 4)
        XCTAssertEqual(meter.word, "Closer")
        XCTAssertEqual(meter.voiceOverValue, "Closer, Signal 4 of 5")
        take(&meter, [-95, -95, -95], from: 6, first: 7)
        XCTAssertEqual(meter.word, "Further")
        XCTAssertEqual(meter.voiceOverValue, "Further, Signal 1 of 5")
        // Misses until the window has fewer than 3 readings: the waiting line, with no bar.
        take(&meter, [nil, nil, nil, nil, nil, nil, nil], from: 9, first: 10)
        XCTAssertEqual(meter.state, .waiting)
        XCTAssertEqual(meter.bars, 0)
        XCTAssertEqual(meter.word, "No new reading. Hold still for a moment.")
        XCTAssertEqual(meter.voiceOverValue, "No new reading. Hold still for a moment.")
        XCTAssertEqual(NearbyWording.signalLabel, "Signal")
    }

    func testTwoMetersWithTheSameReadingsAreEqual() {
        var a = NearbyMeter()
        var b = NearbyMeter()
        take(&a, [-70, -70, -70, -60], from: 0)
        take(&b, [-70, -70, -70, -60], from: 0)
        XCTAssertEqual(a, b)
        take(&b, [-60], from: 4, first: 5)
        XCTAssertNotEqual(a, b)
    }
}

final class NearbyRefusalTests: XCTestCase {
    private func refusal(sample: Bool = false, sync: Bool = false, choosing: Bool = false, test: Bool = false,
                         left: Int = 10, range: NearbyRange = .inRange) -> String? {
        NearbyWording.refusal(sampleMode: sample, syncRunning: sync, choosingRing: choosing, testRunning: test,
                              sessionsLeft: left, range: range)
    }

    func testNoLineWhenASessionMayStart() {
        XCTAssertNil(refusal())
        XCTAssertNil(refusal(left: 1))
    }

    func testEachLineWordForWord() {
        XCTAssertEqual(refusal(sample: true), "Ring nearby needs your own ring.")
        XCTAssertEqual(refusal(sync: true), "Your ring is syncing. You can start when the sync is done.")
        XCTAssertEqual(refusal(choosing: true), "Your ring is syncing. You can start when the sync is done.")
        XCTAssertEqual(refusal(test: true), "Your ring is syncing. You can start when the sync is done.")
        XCTAssertEqual(refusal(left: 0),
                       "That's 10 looks today. To save your ring's battery, Ring nearby can look again tomorrow.")
        XCTAssertEqual(refusal(left: -1),
                       "That's 10 looks today. To save your ring's battery, Ring nearby can look again tomorrow.")
        XCTAssertEqual(refusal(range: .notInRange),
                       "This iPhone isn't connected to your ring right now. It may be out of range, out of battery or connected to another phone or computer.")
        XCTAssertEqual(refusal(range: .unknown), "Checking whether this iPhone is connected to your ring…")
        XCTAssertEqual(refusal(range: .off), "Bluetooth is off. Turn it on in Control Center or iPhone Settings > Bluetooth.")
        XCTAssertEqual(refusal(range: .allowedNot),
                       "Raavu isn't allowed to use Bluetooth. Turn on Raavu in iPhone Settings > Privacy & Security > Bluetooth.")
    }

    func testTheOrder() {
        // Sample mode first, whatever else holds.
        XCTAssertEqual(refusal(sample: true, sync: true, choosing: true, test: true, left: 0, range: .off),
                       NearbyWording.sampleMode)
        // Then a sync, the chooser or a test.
        XCTAssertEqual(refusal(sync: true, left: 0, range: .notInRange), NearbyWording.busy)
        XCTAssertEqual(refusal(choosing: true, left: 0, range: .unknown), NearbyWording.busy)
        XCTAssertEqual(refusal(test: true, left: 0, range: .allowedNot), NearbyWording.busy)
        // Then the day's limit, before the range.
        XCTAssertEqual(refusal(left: 0, range: .notInRange), NearbyWording.dailyLimit)
        // Then the range: everything but in range has its line.
        for range in [NearbyRange.allowedNot, .off, .unknown, .notInRange] {
            XCTAssertEqual(refusal(range: range), NearbyWording.line(for: range))
        }
    }

    func testNoLineSaysFindMyOrHasAnEmDash() {
        let ranges: [NearbyRange] = [.allowedNot, .off, .unknown, .inRange, .notInRange]
        var lines: [String] = [NearbyWording.signalLabel]
        for sample in [false, true] {
            for busy in [false, true] {
                for left in [0, 5] {
                    for range in ranges {
                        if let line = refusal(sample: sample, sync: busy, left: left, range: range) { lines.append(line) }
                    }
                }
            }
        }
        for line in lines {
            XCTAssertFalse(line.lowercased().contains("find my"), line)
            XCTAssertFalse(line.contains("\u{2014}"), line)
        }
    }
}
