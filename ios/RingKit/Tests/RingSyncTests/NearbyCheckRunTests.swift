// RingSyncTests: Ring nearby's run against FakeRing (virtual time), and against a small stub link
// (`NearbyStubLink`, below) where a wait must take real time so a cancel can be seen to end it. Synthetic
// readings only. The run connects only through the link iOS holds, reads the signal one read at a time,
// sends nothing to the ring and always lets it go.
import Foundation
import XCTest
@testable import RingSync
import RingKit

/// Milliseconds, for short times in these tests.
private func ms(_ value: Int) -> Duration { .milliseconds(value) }

final class NearbyCheckRunTests: XCTestCase {
    /// A fake whose "system" holds the pinned ring, so the held-link connect succeeds.
    func makeFake() -> FakeRing {
        let fake = FakeRing(today: SyncFixture.today)
        fake.systemLink = .pinnedRing
        return fake
    }

    /// A run with the design's numbers (the defaults), unless a test needs a shorter session. The log stops
    /// a run that never ends by itself, so such a run fails its test instead of hanging.
    func makeRun(_ fake: FakeRing, _ log: ReadingLog, sessionLength: Duration? = nil) -> NearbyCheckRun {
        let run: NearbyCheckRun
        if let sessionLength {
            run = NearbyCheckRun(link: fake, clock: fake.clock, sessionLength: sessionLength, onReading: log.callback)
        } else {
            run = NearbyCheckRun(link: fake, clock: fake.clock, onReading: log.callback)
        }
        log.stopper = run
        return run
    }

    // MARK: The normal case

    func testConnectsReadsAndLetsGo() async {
        let fake = makeFake()
        let log = ReadingLog()
        let result = await makeRun(fake, log, sessionLength: .seconds(5)).run()
        log.close()
        XCTAssertEqual(result.end, .timeUp)
        // The default answer comes 50 ms after each read; the next read is asked 1 s after it.
        XCTAssertEqual(fake.signalReadTimes, [.zero, ms(1_050), ms(2_100), ms(3_150), ms(4_200)])
        XCTAssertEqual(log.times, [ms(50), ms(1_100), ms(2_150), ms(3_200), ms(4_250)])
        XCTAssertEqual(log.values, [-60, -60, -60, -60, -60])
        XCTAssertEqual(result.reads, 5)
        XCTAssertEqual(fake.signalReads, 5)
        XCTAssertEqual(result.duration, .seconds(5))
        // Connected once, through the system's link, and let go once.
        XCTAssertEqual(fake.connectHeldOnlyCount, 1)
        XCTAssertEqual(fake.connectCount, 1)
        XCTAssertEqual(fake.connectsThroughSystemLink, 1)
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(log.lateCalls, 0)
    }

    func testNeverDiscoversOrWrites() async {
        let fake = makeFake()
        fake.signalAnswers = [.dBm(-70, after: ms(100)), .none, .error, .dBm(127, after: ms(10))]
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .timeUp)
        XCTAssertTrue(fake.writes.isEmpty)
        XCTAssertTrue(fake.commands.isEmpty)
        XCTAssertEqual(fake.discoverCount, 0)
        // Its one connect was the held-link connect: `connect` (which may scan) was never called.
        XCTAssertEqual(fake.connectHeldOnlyCount, 1)
        XCTAssertEqual(fake.connectCount, 1)
        XCTAssertEqual(fake.connectsByScan, 0)
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testConnectsOnlyThroughTheHeldLink() async {
        // The design's `systemHolds = false`: the fake's system does not hold the pinned ring. The same
        // `ConnectRoute.plan` as the phone's link decides, and only `.systemLink` connects.
        let notHolding: [(FakeRing.SystemLink, Bool)] = [(.none, true), (.otherRing, true), (.pinnedRing, false)]
        for (link, identifier) in notHolding {
            let fake = FakeRing(today: SyncFixture.today)
            fake.systemLink = link
            fake.pinHasIdentifier = identifier
            fake.ringAdvertising = true
            let log = ReadingLog()
            let result = await makeRun(fake, log).run()
            let label = "\(link) \(identifier)"
            XCTAssertEqual(result.end, .notHeld, label)
            XCTAssertEqual(fake.connectHeldOnlyCount, 1, label)
            XCTAssertEqual(fake.connectCount, 0, label)
            XCTAssertEqual(fake.connectsByScan, 0, label)
            XCTAssertEqual(fake.connectsThroughSystemLink, 0, label)
            XCTAssertEqual(fake.signalReads, 0, label)
            XCTAssertEqual(result.reads, 0, label)
            XCTAssertTrue(log.values.isEmpty, label)
            // Refused at once: the clock did not move.
            XCTAssertEqual(fake.clock.elapsed, .zero, label)
            XCTAssertEqual(result.duration, .zero, label)
            XCTAssertEqual(fake.disconnectCount, 1, label)
        }
        // iOS holding the pinned ring and another ring together: the pinned ring's link is used.
        let both = FakeRing(today: SyncFixture.today)
        both.systemLink = .pinnedAndOtherRing
        let result = await makeRun(both, ReadingLog(), sessionLength: .seconds(2)).run()
        XCTAssertEqual(result.end, .timeUp)
        XCTAssertEqual(both.connectsThroughSystemLink, 1)
    }

    func testOneReadInFlight() async {
        let fake = makeFake()
        fake.signalAnswers = [.dBm(-60, after: ms(1_900)), .dBm(-50, after: ms(2_500)), .none, .error,
                              .dBm(-65, after: .zero), .dBm(-66, after: ms(2_000))]
        let log = ReadingLog()
        let result = await makeRun(fake, log, sessionLength: .seconds(30)).run()
        XCTAssertEqual(result.end, .timeUp)
        XCTAssertEqual(fake.overlappingSignalReads, 0)
        XCTAssertEqual(fake.signalReads, result.reads)
        XCTAssertEqual(log.values.count, result.reads)
        // Each read is asked only after the previous one answered, at least 1 s later.
        let asked = fake.signalReadTimes
        for index in 1..<asked.count {
            XCTAssertGreaterThanOrEqual(asked[index], log.times[index - 1] + .seconds(1), "read \(index + 1)")
        }
    }

    func testLateAnswerIsNotTakenByTheNextRead() async {
        let fake = makeFake()
        fake.signalAnswers = [.dBm(-50, after: .seconds(3)), .dBm(-70, after: ms(100))]
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .timeUp)
        // The first read is a miss at its 2 s timeout; the next is asked 3 s after that and gets -70.
        XCTAssertEqual(Array(log.values.prefix(2)), [nil, -70])
        XCTAssertEqual(Array(log.times.prefix(2)), [.seconds(2), ms(5_100)])
        XCTAssertEqual(Array(fake.signalReadTimes.prefix(2)), [.zero, .seconds(5)])
        // The late -50 came at 3 s, while no read waited, and was dropped.
        XCTAssertFalse(log.values.contains(-50))
    }

    func testStopsAtThreeMinutes() async {
        // Instant answers: the most reads a session can make.
        let fake = makeFake()
        fake.signalAnswers = Array(repeating: .dBm(-60, after: .zero), count: 400)
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .timeUp)
        XCTAssertEqual(result.duration, .seconds(180))
        XCTAssertLessThanOrEqual(result.reads, 181)
        XCTAssertEqual(result.reads, 180)
        XCTAssertEqual(fake.signalReadTimes.last, .seconds(179))
        XCTAssertTrue(fake.signalReadTimes.allSatisfy { $0 < .seconds(180) })
        XCTAssertEqual(fake.disconnectCount, 1)

        // With the default answer (50 ms), the session still ends at 180 s: the last wait is cut short.
        let healthy = makeFake()
        let second = await makeRun(healthy, ReadingLog()).run()
        XCTAssertEqual(second.end, .timeUp)
        XCTAssertEqual(second.duration, .seconds(180))
        XCTAssertLessThanOrEqual(second.reads, 181)
        XCTAssertTrue(healthy.signalReadTimes.allSatisfy { $0 < .seconds(180) })
    }

    // MARK: Misses

    func testFiveMissesEndUnreadable() async {
        let fake = makeFake()
        fake.signalAnswers = Array(repeating: .none, count: 5)
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .signalUnreadable)
        XCTAssertEqual(result.reads, 5)
        XCTAssertEqual(log.values, [nil, nil, nil, nil, nil])
        // Each timeout is 2 s and is followed by 3 s of quiet: reads at 0, 5, 10, 15 and 20 s.
        XCTAssertEqual(fake.signalReadTimes, [.zero, .seconds(5), .seconds(10), .seconds(15), .seconds(20)])
        XCTAssertEqual(result.duration, .seconds(22))
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testFourMissesThenAReadingGoesOn() async {
        let fake = makeFake()
        fake.signalAnswers = Array(repeating: .none, count: 4) + [.dBm(-70, after: ms(100))]
            + Array(repeating: .none, count: 4) + [.dBm(-110, after: ms(100))] + Array(repeating: .error, count: 4)
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .timeUp)
        XCTAssertEqual(Array(log.values.prefix(15)),
                       [nil, nil, nil, nil, -70, nil, nil, nil, nil, -110, nil, nil, nil, nil, -60])
    }

    func testAnOutOfRangeValueIsAMissButHandedOnRaw() async {
        let fake = makeFake()
        // -110 and -1 are readings; 127, 0, 5 and -111 are not.
        fake.signalAnswers = [127, 0, 5, -111, -110, 127, 127, 127, 127, -1, 127, 0, -111, 127, 5]
            .map { FakeSignal.dBm($0, after: ms(10)) }
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .signalUnreadable)
        XCTAssertEqual(result.reads, 15)
        XCTAssertEqual(log.values, [127, 0, 5, -111, -110, 127, 127, 127, 127, -1, 127, 0, -111, 127, 5])
        XCTAssertEqual(NearbyCheckRun.validRange, -110 ... -1)
        // An answered read, even an invalid one, is followed by the 1 s interval, not the quiet time.
        XCTAssertEqual(fake.signalReadTimes[1], ms(1_010))
    }

    func testAReadErrorOtherThanNotConnectedIsAMiss() async {
        let fake = makeFake()
        fake.signalAnswers = Array(repeating: .error, count: 5)
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .signalUnreadable)
        XCTAssertEqual(log.values, [nil, nil, nil, nil, nil])
        // An error is not a timeout: the next read comes 1 s after it.
        XCTAssertEqual(fake.signalReadTimes, [.zero, .seconds(1), .seconds(2), .seconds(3), .seconds(4)])
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testTheExactTimesOfTheReads() async {
        let fake = makeFake()
        fake.signalAnswers = [.dBm(-60, after: ms(200)), .none, .dBm(-65, after: ms(500)), .error,
                              .dBm(-62, after: .zero), .dBm(-61, after: ms(2_000))]
        let log = ReadingLog()
        let result = await makeRun(fake, log, sessionLength: .seconds(13)).run()
        XCTAssertEqual(result.end, .timeUp)
        // 1 s after each answer; 3 s after the timeout; an answer at exactly the 2 s timeout counts.
        XCTAssertEqual(fake.signalReadTimes, [.zero, ms(1_200), ms(6_200), ms(7_700), ms(8_700), ms(9_700),
                                              ms(12_700)])
        XCTAssertEqual(log.times, [ms(200), ms(3_200), ms(6_700), ms(7_700), ms(8_700), ms(11_700), ms(12_750)])
        XCTAssertEqual(log.values, [-60, nil, -65, nil, -62, -61, -60])
        XCTAssertEqual(result.duration, .seconds(13))
    }

    // MARK: Stopping

    func testLinkDropEnds() async {
        let fake = makeFake()
        fake.signalAnswers = [.dBm(-60, after: ms(50)), .drop]
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        log.close()
        XCTAssertEqual(result.end, .linkDropped)
        XCTAssertEqual(result.reads, 2)
        // The read that found the link gone is not handed on.
        XCTAssertEqual(log.values, [-60])
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(log.lateCalls, 0)
    }

    func testADropBetweenReadsIsSeenAtOnce() async {
        let fake = makeFake()
        fake.onSignalRead = { number in
            if number == 1 { fake.notify([.pause(ms(1_500)), .disconnect("synthetic")]) }
        }
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .linkDropped)
        // The drop comes at 1.52 s, during the wait after the second read: the run ends then.
        XCTAssertEqual(result.duration, ms(1_520))
        XCTAssertEqual(result.reads, 2)
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    // MARK: A miss that a drop cut short

    /// A fake whose notifications are queued at the moment they are sent (no gap), so a drop sent while a
    /// read is in flight is already queued when a read that fails at once returns.
    func makeFakeWithoutGap() -> FakeRing {
        let fake = FakeRing(today: SyncFixture.today, gap: .zero)
        fake.systemLink = .pinnedRing
        return fake
    }

    func testAReadErrorWithADropQueuedEndsLinkDroppedNotUnreadable() async {
        // A read that fails just as the ring drops, with the drop's `.disconnected` already queued when the
        // run looks (another link may fail such a read with an error other than `notConnected`). Here it
        // would be the 5th miss.
        let fake = makeFakeWithoutGap()
        fake.signalAnswers = [.none, .dBm(5, after: ms(10)), .error, .none, .error]
        fake.onSignalRead = { number in
            if number == 5 { fake.notify([.disconnect("synthetic")]) }
        }
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        log.close()
        XCTAssertEqual(result.end, .linkDropped)
        XCTAssertEqual(result.reads, 5)
        XCTAssertEqual(fake.signalReads, 5)
        // The four misses were handed on; the read the drop cut short was not.
        XCTAssertEqual(log.values, [nil, 5, nil, nil])
        XCTAssertEqual(fake.signalReadTimes, [.zero, .seconds(5), ms(6_010), ms(7_010), ms(12_010)])
        XCTAssertEqual(result.duration, ms(12_010))
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(log.lateCalls, 0)
    }

    func testATimeoutWhileTheRingDropsEndsLinkDroppedNotUnreadable() async {
        // A read times out while the drop's `.disconnected` is already queued (the fake's way of showing a
        // read that ended just before the drop was reported).
        let fake = makeFake()
        fake.signalAnswers = Array(repeating: .none, count: 5)
        fake.onSignalRead = { number in
            // The ring drops 0.5 s into the 5th read (queued at 20.52 s with the fake's 20 ms gap), before
            // that read's 2 s timeout.
            if number == 5 { fake.notify([.pause(ms(500)), .disconnect("synthetic")]) }
        }
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        log.close()
        XCTAssertEqual(result.end, .linkDropped)
        XCTAssertEqual(result.reads, 5)
        XCTAssertEqual(log.values, [nil, nil, nil, nil])
        XCTAssertEqual(fake.signalReadTimes, [.zero, .seconds(5), .seconds(10), .seconds(15), .seconds(20)])
        // The same times as five misses (`testFiveMissesEndUnreadable`): the look did not wait.
        XCTAssertEqual(result.duration, .seconds(22))
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(log.lateCalls, 0)
    }

    func testAFirstReadErrorWithADropQueuedEndsAtOnce() async {
        let fake = makeFakeWithoutGap()
        fake.signalAnswers = [.error]
        fake.onSignalRead = { number in
            if number == 1 { fake.notify([.disconnect("synthetic")]) }
        }
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        log.close()
        XCTAssertEqual(result.end, .linkDropped)
        XCTAssertEqual(result.reads, 1)
        XCTAssertTrue(log.values.isEmpty)
        XCTAssertEqual(result.duration, .zero)
        XCTAssertEqual(fake.disconnectCount, 1)

        // A valid reading is not looked after: it is handed on, and the wait after it sees the drop.
        let valid = makeFakeWithoutGap()
        valid.signalAnswers = [.dBm(-60, after: .zero)]
        valid.onSignalRead = { number in
            if number == 1 { valid.notify([.disconnect("synthetic")]) }
        }
        let validLog = ReadingLog()
        let validResult = await makeRun(valid, validLog).run()
        XCTAssertEqual(validResult.end, .linkDropped)
        XCTAssertEqual(validResult.reads, 1)
        XCTAssertEqual(validLog.values, [-60])
    }

    func testANotificationFoundBeforeAMissIsDroppedAndTheMissCounts() async {
        // The look finds a notification, not a drop: it is dropped and the 5th miss ends the run as usual.
        let fake = makeFakeWithoutGap()
        fake.signalAnswers = Array(repeating: .error, count: 5)
        fake.onSignalRead = { number in
            if number == 5 { fake.notify([.uart(SyntheticRing.packet(0x73, [0x12]))]) }
        }
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .signalUnreadable)
        XCTAssertEqual(result.reads, 5)
        XCTAssertEqual(log.values, [nil, nil, nil, nil, nil])
        XCTAssertEqual(fake.signalReadTimes, [.zero, .seconds(1), .seconds(2), .seconds(3), .seconds(4)])
        XCTAssertEqual(result.duration, .seconds(4))
    }

    func testADropFoundAfterACancelEndsCancelled() async {
        // The 2nd read times out with a drop queued and a cancel landed while it waited: the cancel wins.
        let fake = makeFakeWithoutGap()
        fake.signalAnswers = [.dBm(-60, after: ms(10)), .none]
        let log = ReadingLog()
        let run = makeRun(fake, log)
        fake.onSignalRead = { number in
            if number == 2 {
                fake.notify([.disconnect("synthetic")])
                run.cancel()
            }
        }
        let result = await run.run()
        log.close()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(result.reads, 2)
        XCTAssertEqual(log.values, [-60])
        XCTAssertEqual(fake.signalReadTimes, [.zero, ms(1_010)])
        XCTAssertEqual(result.duration, ms(3_010))
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(log.lateCalls, 0)
    }

    func testAnErrorFromTheLookForADropEndsLinkDropped() async {
        // The look before a miss fails (a link that can throw from a wait): the run ends as a failed wait
        // between reads ends it.
        let link = NearbyStubLink(clock: VirtualClock())
        link.readAnswer = nil
        link.zeroWaitError = SyntheticLookError()
        let log = ReadingLog()
        let run = NearbyCheckRun(link: link, clock: link.clock, onReading: log.callback)
        log.stopper = run
        let result = await run.run()
        log.close()
        XCTAssertEqual(result.end, .linkDropped)
        XCTAssertEqual(result.reads, 1)
        XCTAssertEqual(link.reads, 1)
        XCTAssertTrue(log.values.isEmpty)
        XCTAssertEqual(link.disconnects, 1)
    }

    func testNotReached() async {
        let fake = makeFake()
        fake.connectError = .connectTimedOut
        let log = ReadingLog()
        let result = await makeRun(fake, log).run()
        XCTAssertEqual(result.end, .notReached(.connectTimedOut))
        // The connect waited its 20 s, then gave up; nothing was read.
        XCTAssertEqual(result.duration, .seconds(20))
        XCTAssertEqual(fake.signalReads, 0)
        XCTAssertEqual(result.reads, 0)
        XCTAssertTrue(log.values.isEmpty)
        XCTAssertEqual(fake.disconnectCount, 1)

        let off = makeFake()
        off.connectError = .bluetoothNotAllowed
        let refused = await makeRun(off, ReadingLog()).run()
        XCTAssertEqual(refused.end, .notReached(.bluetoothNotAllowed))
        XCTAssertEqual(off.signalReads, 0)
    }

    func testCancelLetsGo() async {
        // cancel() mid-session.
        let fake = makeFake()
        let log = ReadingLog()
        let run = makeRun(fake, log)
        log.onEach = { count in if count == 3 { run.cancel() } }
        let result = await run.run()
        log.close()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(result.reads, 3)
        XCTAssertEqual(log.values.count, 3)
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(log.lateCalls, 0)
        // The next run starts afresh.
        log.onEach = nil
        let again = await run.run()
        XCTAssertEqual(again.end, .timeUp)
        XCTAssertEqual(fake.disconnectCount, 2)

        // The task running the run is cancelled mid-session: the ring is still let go.
        let other = makeFake()
        let otherLog = ReadingLog()
        let otherRun = makeRun(other, otherLog)
        let gate = GestureTestGate()
        let holder = TaskHolder()
        otherLog.onEach = { count in if count == 3 { holder.cancel() } }
        let task = Task {
            await gate.wait()
            return await otherRun.run()
        }
        holder.set(task)
        gate.open()
        let cancelled = await task.value
        otherLog.close()
        XCTAssertEqual(cancelled.end, .cancelled)
        XCTAssertEqual(cancelled.reads, 3)
        XCTAssertEqual(other.disconnectCount, 1)
        XCTAssertEqual(other.disconnectsWhileCancelled, 1)
        XCTAssertEqual(otherLog.lateCalls, 0)
    }

    func testCancelWhileAReadIsInFlight() async {
        let fake = makeFake()
        let log = ReadingLog()
        let run = makeRun(fake, log)
        fake.onSignalRead = { number in if number == 2 { run.cancel() } }
        let result = await run.run()
        log.close()
        XCTAssertEqual(result.end, .cancelled)
        // The second read was asked for and cut short: it is counted, not handed on.
        XCTAssertEqual(result.reads, 2)
        XCTAssertEqual(log.values, [-60])
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(log.lateCalls, 0)
    }

    func testCancelBeforeTheRunConnectsToNothing() async {
        let fake = makeFake()
        let run = makeRun(fake, ReadingLog())
        run.cancel()
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(fake.connectHeldOnlyCount, 0)
        XCTAssertEqual(fake.signalReads, 0)
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testUARTEventsAreDropped() async {
        // Without notices.
        let plain = makeFake()
        let plainLog = ReadingLog()
        let baseline = await makeRun(plain, plainLog, sessionLength: .seconds(5)).run()

        // The same session with a `73 12` notice, another UART packet and a V2 chunk during the waits.
        let fake = makeFake()
        let notice = SyntheticRing.packet(0x73, [0x12])
        fake.onSignalRead = { number in
            if number == 1 {
                fake.notify([.pause(ms(400)), .uart(notice), .uart(SyntheticRing.packetSize()),
                             .bigData([0xBC, 0x27, 0x02, 0x00, 0x00, 0x00, 0x01, 0x02])])
            }
            if number == 3 { fake.notify([.uart(notice)]) }
        }
        let log = ReadingLog()
        let result = await makeRun(fake, log, sessionLength: .seconds(5)).run()
        XCTAssertEqual(result, baseline)
        XCTAssertEqual(result.end, .timeUp)
        XCTAssertEqual(log.values, plainLog.values)
        XCTAssertEqual(log.times, plainLog.times)
        XCTAssertEqual(fake.signalReadTimes, plain.signalReadTimes)
        XCTAssertFalse(log.values.contains(0x73))
        XCTAssertFalse(log.values.contains(0x12))
    }

    func testOnReadingIsNeverCalledAfterTheEnd() async {
        let scripts: [[FakeSignal]] = [[], [.none, .none, .none, .none, .none], [.dBm(-60, after: ms(10)), .drop],
                                       [.dBm(-50, after: .seconds(4))]]
        for script in scripts {
            let fake = makeFake()
            fake.signalAnswers = script
            let log = ReadingLog()
            let result = await makeRun(fake, log, sessionLength: .seconds(30)).run()
            log.close()
            // A late answer still due, and more virtual time, reach no one.
            _ = try? await fake.readSignal(timeout: .seconds(5))
            _ = try? await fake.nextEvent(timeout: .seconds(5))
            await Task.yield()
            XCTAssertEqual(log.lateCalls, 0, "\(script)")
            XCTAssertTrue(log.times.allSatisfy { $0 <= result.duration }, "\(script)")
        }
        // Real time: a cancel while a read sleeps; nothing is handed on afterwards.
        let link = NearbyStubLink(clock: SystemSyncClock())
        link.readSleeps = true
        let log = ReadingLog()
        let run = NearbyCheckRun(link: link, clock: link.clock, onReading: log.callback)
        let task = Task { await run.run() }
        await link.reading.arrival()
        run.cancel()
        let result = await task.value
        log.close()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(log.lateCalls, 0)
        XCTAssertTrue(log.values.isEmpty)
    }

    func testASecondRunIsAlreadyRunning() async {
        let link = NearbyStubLink(clock: VirtualClock())
        let gate = GestureTestGate()
        link.firstConnectWaitsFor = gate
        let log = ReadingLog()
        let run = NearbyCheckRun(link: link, clock: link.clock, sessionLength: .seconds(3), onReading: log.callback)
        log.stopper = run
        let first = Task { await run.run() }
        await gate.arrival()
        let second = await run.run()
        XCTAssertEqual(second, NearbyCheckResult(end: .alreadyRunning, reads: 0, duration: .zero))
        XCTAssertEqual(link.heldConnects, 1)
        XCTAssertEqual(link.reads, 0)
        XCTAssertEqual(link.disconnects, 0)
        // A refused call leaves the first run running: a third call is refused too.
        let third = await run.run()
        XCTAssertEqual(third.end, .alreadyRunning)
        gate.open()
        let result = await first.value
        XCTAssertEqual(result.end, .timeUp)
        XCTAssertEqual(link.heldConnects, 1)
        XCTAssertEqual(link.disconnects, 1)
    }

    // MARK: Cancels that end real waits at once (NearbyStubLink)

    /// Starts a run over a stub that sleeps in real time at `point`, then stops it with `stop` once the
    /// stub is there, and checks it ended at once and let the ring go.
    func assertPromptCancel(at point: KeyPath<NearbyStubLink, GestureTestGate>, setUp: (NearbyStubLink) -> Void,
                            byTask: Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let link = NearbyStubLink(clock: SystemSyncClock())
        setUp(link)
        let run = NearbyCheckRun(link: link, clock: link.clock, onReading: { _, _ in })
        let started = ContinuousClock.now
        let task = Task { await run.run() }
        await link[keyPath: point].arrival()
        if byTask { task.cancel() } else { run.cancel() }
        let result = await task.value
        XCTAssertEqual(result.end, .cancelled, file: file, line: line)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5), file: file, line: line)
        XCTAssertEqual(link.disconnects, 1, file: file, line: line)
        XCTAssertEqual(link.plainConnects + link.discovers + link.writes, 0, file: file, line: line)
    }

    func testCancelWhileConnectingIsPrompt() async {
        for byTask in [false, true] {
            await assertPromptCancel(at: \.connecting, setUp: { $0.connectSleeps = true }, byTask: byTask)
        }
    }

    func testCancelWhileAReadIsInFlightIsPrompt() async {
        for byTask in [false, true] {
            await assertPromptCancel(at: \.reading, setUp: { $0.readSleeps = true }, byTask: byTask)
        }
    }

    func testCancelWhileWaitingBetweenReadsIsPrompt() async {
        for byTask in [false, true] {
            await assertPromptCancel(at: \.waiting, setUp: { _ in }, byTask: byTask)
        }
    }

    // MARK: The numbers and the fake

    func testTheNumbers() {
        let run = NearbyCheckRun(link: makeFake(), onReading: { _, _ in })
        XCTAssertEqual(run.connectTimeout, .seconds(20))
        XCTAssertEqual(run.sessionLength, .seconds(180))
        XCTAssertEqual(run.readInterval, .seconds(1))
        XCTAssertEqual(run.quietAfterTimeout, .seconds(3))
        XCTAssertEqual(run.readTimeout, .seconds(2))
        XCTAssertEqual(run.maxMisses, 5)
        XCTAssertEqual(NearbyCheckRun.validRange, -110 ... -1)
    }

    func testTheFakeHandsALateAnswerToTheReadThatIsWaiting() async throws {
        // The hazard the quiet time avoids, shown on the fake itself.
        let fake = makeFake()
        try await fake.connectHeldOnly(timeout: .seconds(20))
        fake.signalAnswers = [.dBm(-50, after: .seconds(3)), .dBm(-70, after: ms(500)), .dBm(-80, after: .seconds(4)),
                              .dBm(-75, after: ms(100))]
        let first = try await fake.readSignal(timeout: .seconds(2))
        XCTAssertNil(first)
        XCTAssertEqual(fake.clock.elapsed, .seconds(2))
        // Asked at 2.5 s: the late -50 comes at 3 s, before this read's own answer.
        _ = try await fake.nextEvent(timeout: ms(500))
        let second = try await fake.readSignal(timeout: .seconds(2))
        XCTAssertEqual(second, -50)
        XCTAssertEqual(fake.clock.elapsed, .seconds(3))
        // Its own -70, due at 3 s too, found no read waiting and was dropped. The third read's own -80 comes
        // after its timeout (nil) and is dropped before the fourth read, which gets its own -75.
        _ = try await fake.nextEvent(timeout: .seconds(2))
        let third = try await fake.readSignal(timeout: .seconds(2))
        XCTAssertNil(third)
        XCTAssertEqual(fake.clock.elapsed, .seconds(7))
        _ = try await fake.nextEvent(timeout: .seconds(3))
        let fourth = try await fake.readSignal(timeout: .seconds(2))
        XCTAssertEqual(fourth, -75)
        XCTAssertEqual(fake.signalReads, 4)
        XCTAssertEqual(fake.overlappingSignalReads, 0)
    }

    func testTheFakeReadsOnlyWhenConnected() async throws {
        let fake = makeFake()
        do {
            _ = try await fake.readSignal(timeout: .seconds(2))
            XCTFail("a read without a connection")
        } catch {
            XCTAssertEqual(error as? RingLinkError, .notConnected)
        }
        try await fake.connectHeldOnly(timeout: .seconds(20))
        // Nothing was discovered or subscribed, so the connect queues no packet-size notice.
        let event = try await fake.nextEvent(timeout: .seconds(1))
        XCTAssertNil(event)
        let reading = try await fake.readSignal(timeout: .seconds(2))
        XCTAssertEqual(reading, -60)
        fake.signalAnswers = [.drop]
        do {
            _ = try await fake.readSignal(timeout: .seconds(2))
            XCTFail("a read on a dropped link")
        } catch {
            XCTAssertEqual(error as? RingLinkError, .notConnected)
        }
        let dropped = try await fake.nextEvent(timeout: .seconds(1))
        XCTAssertEqual(dropped, .disconnected("synthetic drop"))
        await fake.disconnect()
        do {
            _ = try await fake.readSignal(timeout: .seconds(2))
            XCTFail("a read after the disconnect")
        } catch {
            XCTAssertEqual(error as? RingLinkError, .notConnected)
        }
    }

    func testANotHeldErrorReadsAsNothingTried() {
        XCTAssertEqual(RingLinkError.notHeldBySystem.description, "iOS does not hold the ring now; nothing was tried")
    }
}

/// What a run handed to `onReading`, in order, and any call after `close()`.
final class ReadingLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(dBm: Int?, at: Duration)] = []
    private var closed = false
    private var late = 0
    private var _onEach: (@Sendable (Int) -> Void)?
    private weak var _stopper: NearbyCheckRun?

    /// `stopper` is cancelled once more than this many readings came: no session in these tests comes near it.
    static let limit = 1_000

    var callback: @Sendable (Int?, Duration) -> Void {
        { [self] dBm, at in self.add(dBm, at) }
    }

    /// Called after each reading, outside the lock, with the number of readings so far.
    var onEach: (@Sendable (Int) -> Void)? {
        get { locked { _onEach } }
        set { locked { _onEach = newValue } }
    }

    /// The run to stop after `limit` readings (held weakly: the run holds this log's callback).
    var stopper: NearbyCheckRun? {
        get { locked { _stopper } }
        set { locked { _stopper = newValue } }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func add(_ dBm: Int?, _ at: Duration) {
        let (count, hook, stopper) = locked { () -> (Int, (@Sendable (Int) -> Void)?, NearbyCheckRun?) in
            if closed { late += 1 }
            entries.append((dBm, at))
            return (entries.count, _onEach, _stopper)
        }
        if count > Self.limit { stopper?.cancel() }
        hook?(count)
    }

    /// Marks the end of the run: any reading after this is counted in `lateCalls`.
    func close() { locked { closed = true } }

    var values: [Int?] { locked { entries.map(\.dBm) } }
    var times: [Duration] { locked { entries.map(\.at) } }
    var lateCalls: Int { locked { late } }
}

/// Holds a task so a callback can cancel it.
final class TaskHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<NearbyCheckResult, Never>?

    func set(_ task: Task<NearbyCheckResult, Never>) {
        lock.lock()
        defer { lock.unlock() }
        self.task = task
    }

    func cancel() {
        lock.lock()
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

/// The error `NearbyStubLink` throws from a wait that does not wait, when a test asks for one.
struct SyntheticLookError: Error {}

/// A test-only `RingSignalReading` for what FakeRing cannot show: a connect, a read or a wait that sleeps
/// in real time until the task is cancelled, a first connect that waits for a gate, and a wait that does
/// not wait (`timeout` zero) failing. With a `VirtualClock` its waits move that clock instead. Every read
/// answers `readAnswer` (-60 unless a test sets it).
final class NearbyStubLink: RingSignalReading, @unchecked Sendable {
    let clock: any SyncClock
    private let lock = NSLock()
    private var _heldConnects = 0
    private var _plainConnects = 0
    private var _discovers = 0
    private var _writes = 0
    private var _reads = 0
    private var _disconnects = 0

    /// Set before the run starts.
    var connectSleeps = false
    var readSleeps = false
    var firstConnectWaitsFor: GestureTestGate?
    var readAnswer: Int? = -60
    /// Thrown by `nextEvent(timeout: .zero)` when set.
    var zeroWaitError: (any Error)?
    /// Marked when a connect, a read or a wait between reads starts.
    let connecting = GestureTestGate()
    let reading = GestureTestGate()
    let waiting = GestureTestGate()

    init(clock: any SyncClock) {
        self.clock = clock
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var heldConnects: Int { locked { _heldConnects } }
    var plainConnects: Int { locked { _plainConnects } }
    var discovers: Int { locked { _discovers } }
    var writes: Int { locked { _writes } }
    var reads: Int { locked { _reads } }
    var disconnects: Int { locked { _disconnects } }

    func connectHeldOnly(timeout: Duration) async throws {
        let first = locked { () -> Bool in
            _heldConnects += 1
            return _heldConnects == 1
        }
        if first, let gate = firstConnectWaitsFor { await gate.wait() }
        connecting.arrive()
        if connectSleeps { try await Task.sleep(for: timeout) }
    }

    func readSignal(timeout: Duration) async throws -> Int? {
        locked { _reads += 1 }
        reading.arrive()
        if readSleeps { try await Task.sleep(for: .seconds(20)) }
        return readAnswer
    }

    func connect(timeout: Duration) async throws {
        locked { _plainConnects += 1 }
    }

    func discover(timeout: Duration) async throws {
        locked { _discovers += 1 }
    }

    func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard check() else { return false }
        locked { _writes += 1 }
        return true
    }

    func nextEvent(timeout: Duration) async throws -> RingLinkEvent? {
        if timeout == .zero, let error = zeroWaitError { throw error }
        if let virtual = clock as? VirtualClock {
            virtual.advance(by: timeout)
            return nil
        }
        waiting.arrive()
        try await Task.sleep(for: timeout)
        return nil
    }

    func disconnect() async {
        locked { _disconnects += 1 }
    }

    func checkSystemHold() async -> Bool { false }
}
