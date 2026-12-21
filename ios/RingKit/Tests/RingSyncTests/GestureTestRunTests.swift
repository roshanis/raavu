// RingSyncTests: the gesture test, stage A (reads only), against FakeRing, and against a small stub link
// (`GestureStubLink`, below) where FakeRing cannot express the case. Synthetic replies with made-up values; time
// is virtual except in the two tests that cancel the task while the stub sleeps. The run sends the battery read,
// then, only when the battery is above 10 % and not charging, the gesture setting read, and nothing else.
import Foundation
import XCTest
@testable import RingSync
import RingKit

final class GestureTestRunTests: XCTestCase {
    static let batteryHex = "03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 03"
    static let gestureHex = "3B 01 01 00 00 00 00 00 00 00 00 00 00 00 00 3D"

    func makeRun(_ fake: FakeRing, build: GuardMode = .owner, marker: GuardMode = .owner) -> GestureTestRun {
        let clock = fake.clock
        return GestureTestRun(link: fake, buildMode: build, markerMode: { marker },
                              wallNow: { SyncFixture.wall(after: clock.elapsed) }, clock: clock,
                              connectTimeout: .seconds(10), discoveryTimeout: .seconds(10))
    }

    func sent(_ result: GestureTestResult) -> [String] {
        result.packets.filter { $0.direction == .sent }.map(\.hex)
    }

    func received(_ result: GestureTestResult) -> [String] {
        result.packets.filter { $0.direction == .received }.map(\.hex)
    }

    // MARK: The normal case

    func testBatteryThenTheGestureReadAndNothingElse() async throws {
        let fake = FakeRing(today: SyncFixture.today)
        fake.batteryStatus = BatteryStatus(percent: 63, charging: false)
        let reply = SyntheticRing.gestureSetting(mode: 0x00, strength: 0x07)
        fake.script(.gestureRead, [.uart(reply)])
        let result = await makeRun(fake).run()

        XCTAssertEqual(result.end, .finished)
        XCTAssertEqual(fake.commands, [.battery, .gestureRead])
        XCTAssertEqual(fake.writes.map { RingHex.string($0.bytes) }, [Self.batteryHex, Self.gestureHex])
        XCTAssertEqual(sent(result), [Self.batteryHex, Self.gestureHex])
        // The packet-size notice the ring sends at connection time, the battery reply, the gesture reply.
        XCTAssertEqual(received(result), [RingHex.string(SyntheticRing.packetSize()),
                                          RingHex.string(SyntheticRing.battery(BatteryStatus(percent: 63, charging: false))),
                                          RingHex.string(reply)])
        XCTAssertEqual(result.packets.map(\.direction), [.sent, .received, .received, .sent, .received])
        XCTAssertEqual(result.batteryReply.map { RingHex.string($0) }, "03 3F 00 00 00 00 00 00 00 00 00 00 00 00 00 42")
        XCTAssertEqual(result.battery, BatteryStatus(percent: 63, charging: false))
        XCTAssertEqual(result.gestureReply, reply)
        XCTAssertEqual(RingHex.string(reply), "3B 01 01 00 07 00 00 00 00 00 00 00 00 00 00 44")

        // Let go once, connected once.
        XCTAssertEqual(fake.connectCount, 1)
        XCTAssertEqual(fake.disconnectCount, 1)

        // Times only move forward, and each line of the log is time, direction and hex.
        let times = result.packets.map(\.elapsed)
        XCTAssertEqual(times, times.sorted())
        XCTAssertEqual(result.logLines, [
            "2026-11-10 08:00:00 sent " + Self.batteryHex,
            "2026-11-10 08:00:00 received " + RingHex.string(SyntheticRing.packetSize()),
            "2026-11-10 08:00:00 received 03 3F 00 00 00 00 00 00 00 00 00 00 00 00 00 42",
            "2026-11-10 08:00:00 sent " + Self.gestureHex,
            "2026-11-10 08:00:00 received 3B 01 01 00 07 00 00 00 00 00 00 00 00 00 00 44",
        ])
    }

    func testTheGestureReadPassesOnlyWithGestureAccess() async throws {
        let fake = FakeRing(today: SyncFixture.today)
        _ = await makeRun(fake).run()
        let gesture = try XCTUnwrap(fake.writes.last)
        XCTAssertEqual(gesture.command, .gestureRead)
        let now = SyncFixture.start
        let without = GuardContext(buildMode: .live, markerMode: .live, hostNow: now, historyPulled: true)
        XCTAssertFalse(PacketGuard.verdict(gesture.bytes, characteristic: gesture.target.uuidString,
                                           context: without).isAllowed)
        let with = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: now, gesture: .read)
        XCTAssertEqual(PacketGuard.verdict(gesture.bytes, characteristic: gesture.target.uuidString, context: with), .allow)
        for write in fake.writes { XCTAssertFalse(RingCommandID.neverSent.contains(write.bytes[0])) }
    }

    func testTheHealthyFakeAnswersTheReadInTheExpectedShape() async {
        let fake = FakeRing(today: SyncFixture.today)
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .finished)
        XCTAssertEqual(result.gestureReply.map { Array($0.prefix(3)) }, [0x3B, 0x01, 0x01])
    }

    // MARK: The battery rule (above 10 % and not on the charger; before 2026-11-19 it was 40-90 %)

    func testTheBatteryRangeIsAbove10Percent() {
        XCTAssertEqual(GestureTestRun.batteryRange, 11...100)
    }

    /// Runs with this battery reply and checks the run stopped after the battery read: nothing more was
    /// written, the ring was let go once, and the battery packets are in the record.
    func assertBatteryStops(_ reply: [UInt8], reading: BatteryStatus?, file: StaticString = #filePath,
                            line: UInt = #line) async {
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(.battery, [.uart(reply)])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .batteryNotReady(reading), file: file, line: line)
        XCTAssertEqual(fake.commands, [.battery], file: file, line: line)
        XCTAssertEqual(fake.disconnectCount, 1, file: file, line: line)
        XCTAssertEqual(sent(result), [Self.batteryHex], file: file, line: line)
        XCTAssertEqual(received(result).last, RingHex.string(reply), file: file, line: line)
        XCTAssertEqual(result.batteryReply, reply, file: file, line: line)
        XCTAssertNil(result.gestureReply, file: file, line: line)
    }

    func assertBatteryGoesOn(_ status: BatteryStatus, file: StaticString = #filePath, line: UInt = #line) async {
        let fake = FakeRing(today: SyncFixture.today)
        fake.batteryStatus = status
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .finished, file: file, line: line)
        XCTAssertEqual(result.battery, status, file: file, line: line)
        XCTAssertEqual(fake.commands, [.battery, .gestureRead], file: file, line: line)
        XCTAssertEqual(fake.disconnectCount, 1, file: file, line: line)
    }

    func test10PercentStopsBeforeTheGestureRead() async {
        let low = BatteryStatus(percent: 10, charging: false)
        await assertBatteryStops(SyntheticRing.battery(low), reading: low)
    }

    func test11PercentGoesOn() async {
        await assertBatteryGoesOn(BatteryStatus(percent: 11, charging: false))
    }

    func test100PercentGoesOn() async {
        await assertBatteryGoesOn(BatteryStatus(percent: 100, charging: false))
    }

    func testAbove90PercentNowGoesOn() async {
        // 96 % off the charger stopped the old 40-90 % rule; it goes on now.
        await assertBatteryGoesOn(BatteryStatus(percent: 96, charging: false))
    }

    func testOnTheChargerStopsBeforeTheGestureRead() async {
        let charging = BatteryStatus(percent: 60, charging: true)
        await assertBatteryStops(SyntheticRing.battery(charging), reading: charging)
        // At both ends of the range too.
        let at11 = BatteryStatus(percent: 11, charging: true)
        await assertBatteryStops(SyntheticRing.battery(at11), reading: at11)
        let at100 = BatteryStatus(percent: 100, charging: true)
        await assertBatteryStops(SyntheticRing.battery(at100), reading: at100)
    }

    func testABatteryReplyThatCannotBeReadStopsBeforeTheGestureRead() async {
        // A percent byte above 100, and a charging byte other than 0 or 1 (docs/PROTOCOL.md §5).
        await assertBatteryStops(SyntheticRing.packet(0x03, [101, 0x00]), reading: nil)
        await assertBatteryStops(SyntheticRing.packet(0x03, [60, 0x02]), reading: nil)
    }

    // MARK: Stopping

    func testAnErrorReplyToTheGestureReadStopsTheRun() async {
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(.gestureRead, [.uart(SyntheticRing.errorReply(0x3B)), .pause(.milliseconds(100)),
                                   .uart(SyntheticRing.gestureSetting(mode: 0x00, strength: 0x02))])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .errorReply(.gestureSetting, id: 0xBB))
        XCTAssertEqual(result.gestureReply.map { $0[0] }, 0xBB)
        // It stopped at once: the later packet is not read.
        XCTAssertEqual(result.packets.last?.bytes, SyntheticRing.errorReply(0x3B))
        XCTAssertLessThan(result.duration, .seconds(1))
        XCTAssertEqual(fake.commands, [.battery, .gestureRead])
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testAnErrorReplyToTheBatteryStopsBeforeTheGestureRead() async {
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(.battery, [.uart(SyntheticRing.errorReply(0x03))])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .errorReply(.battery, id: 0x83))
        XCTAssertEqual(fake.commands, [.battery])
        XCTAssertNil(result.gestureReply)
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testNoReplyEndsTheWaitAfterThreeSeconds() async throws {
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(.gestureRead, [])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .noReply(.gestureSetting))
        XCTAssertNil(result.gestureReply)
        XCTAssertEqual(fake.commands, [.battery, .gestureRead])
        let sentAt = try XCTUnwrap(result.packets.last { $0.direction == .sent }).elapsed
        let waited = result.duration - sentAt
        XCTAssertGreaterThanOrEqual(waited, .seconds(3))
        XCTAssertLessThan(waited, .milliseconds(3_100))
        XCTAssertEqual(GestureTestRun.defaultReplyTimeout, .seconds(3))
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testNoBatteryReplyMeansTheGestureReadIsNeverSent() async {
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(.battery, [])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .noReply(.battery))
        XCTAssertNil(result.batteryReply)
        XCTAssertEqual(fake.commands, [.battery])
        XCTAssertLessThan(result.duration, .milliseconds(3_100))
        XCTAssertGreaterThanOrEqual(result.duration, .seconds(3))
    }

    func testAReplyThatDoesNotStartWith3BIsNotTheReply() async {
        let fake = FakeRing(today: SyncFixture.today)
        let other = SyntheticRing.packet(0x3C, [0x01, 0x01, 0x00, 0x04])
        fake.script(.gestureRead, [.uart(other), .uart(SyntheticRing.battery(BatteryStatus(percent: 50, charging: false)))])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .noReply(.gestureSetting))
        XCTAssertNil(result.gestureReply)
        // Both are kept as received packets, raw.
        XCTAssertEqual(Array(received(result).suffix(2)),
                       [RingHex.string(other), RingHex.string(SyntheticRing.battery(BatteryStatus(percent: 50, charging: false)))])
        XCTAssertEqual(fake.commands, [.battery, .gestureRead])
    }

    func testTheLinkDroppingBetweenTheTwoReads() async {
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(.battery, [.uart(SyntheticRing.battery(BatteryStatus(percent: 70, charging: false))),
                               .disconnect("gone")])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .linkDropped(.gestureSetting))
        XCTAssertNil(result.gestureReply)
        XCTAssertEqual(result.battery, BatteryStatus(percent: 70, charging: false))
        XCTAssertEqual(fake.commands, [.battery, .gestureRead])
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testTheLinkDroppingDuringTheBatteryRead() async {
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(.battery, [.disconnect(nil)])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .linkDropped(.battery))
        XCTAssertEqual(fake.commands, [.battery])
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testCancelAfterTheBatteryWriteStopsBeforeTheGestureRead() async {
        let fake = FakeRing(today: SyncFixture.today)
        let run = makeRun(fake)
        fake.onWrite = { command in
            if command == .battery { run.cancel() }
        }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(fake.commands, [.battery])
        XCTAssertEqual(fake.disconnectCount, 1)
        // The next run starts afresh.
        fake.onWrite = nil
        let again = await run.run()
        XCTAssertEqual(again.end, .finished)
    }

    func testCancelBeforeTheRunWritesNothing() async {
        let fake = FakeRing(today: SyncFixture.today)
        let run = makeRun(fake)
        run.cancel()
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertTrue(fake.writes.isEmpty)
        // It did not even connect.
        XCTAssertEqual(fake.connectCount, 0)
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testCancellingTheTaskBeforeTheRunOverFakeRingWritesNothing() async {
        // FakeRing's waits do not end on a task cancel, so only the run's own check of the task stops it.
        let fake = FakeRing(today: SyncFixture.today)
        let run = makeRun(fake)
        let start = GestureTestGate()
        let task = Task {
            await start.wait()
            return await run.run()
        }
        task.cancel()
        start.open()
        let result = await task.value
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertTrue(fake.writes.isEmpty)
        XCTAssertEqual(fake.connectCount, 0)
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(fake.disconnectsWhileCancelled, 1)
    }

    func testCancellingTheTaskWhileItRunsOverFakeRingStopsTheRun() async {
        let fake = FakeRing(today: SyncFixture.today)
        let run = makeRun(fake)
        // The hook runs inside the run's own task, during the battery write.
        fake.onWrite = { command in
            if command == .battery { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let result = await Task { await run.run() }.value
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(fake.commands, [.battery])
        XCTAssertNil(result.gestureReply)
        XCTAssertEqual(fake.disconnectCount, 1)
        XCTAssertEqual(fake.disconnectsWhileCancelled, 1)
    }

    func testTheRingNotFoundWritesNothing() async {
        let fake = FakeRing(today: SyncFixture.today)
        fake.connectError = .ringNotFound
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .notReached(.ringNotFound))
        XCTAssertTrue(fake.writes.isEmpty)
        XCTAssertTrue(result.packets.isEmpty)
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testAProbeMarkerRefusesTheGestureReadAndWritesOnlyTheBattery() async {
        let fake = FakeRing(today: SyncFixture.today)
        let result = await makeRun(fake, build: .owner, marker: .probe).run()
        guard case .refused(.gestureSetting, let refusal) = result.end else {
            return XCTFail("\(result.end)")
        }
        XCTAssertEqual(refusal.kind, .mode)
        XCTAssertEqual(fake.commands, [.battery])
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    func testAReadOnlyMarkerStillAllowsTheRead() async {
        let fake = FakeRing(today: SyncFixture.today)
        let result = await makeRun(fake, build: .owner, marker: .readOnly).run()
        XCTAssertEqual(result.end, .finished)
        XCTAssertEqual(fake.commands, [.battery, .gestureRead])
    }

    func testCancelDuringTheGestureSettingWait() async {
        let fake = FakeRing(today: SyncFixture.today)
        let run = makeRun(fake)
        fake.onWrite = { command in
            if command == .gestureRead { run.cancel() }
        }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(fake.commands, [.battery, .gestureRead])
        XCTAssertNil(result.gestureReply)
        XCTAssertEqual(fake.disconnectCount, 1)
    }

    // MARK: What the run records

    func testAnyGestureReplyIsRecordedAsItIs() async {
        // The design: "Recorded as it is, whatever it says". Any 3B reply ends the read.
        for reply in [SyntheticRing.packet(0x3B, [0x01, 0x00, 0x05]), SyntheticRing.packet(0x3B, [0x02, 0x01, 0x00, 0x04])] {
            let fake = FakeRing(today: SyncFixture.today)
            fake.script(.gestureRead, [.uart(reply)])
            let result = await makeRun(fake).run()
            XCTAssertEqual(result.end, .finished, RingHex.string(reply))
            XCTAssertEqual(result.gestureReply, reply)
            XCTAssertEqual(received(result).last, RingHex.string(reply))
        }
    }

    func testAPacketWithABadChecksumIsRecordedAndTheRunGoesOn() async {
        let fake = FakeRing(today: SyncFixture.today)
        var bad = SyntheticRing.gestureSetting(mode: 0x00, strength: 0x03)
        bad[15] &+= 1
        let reply = SyntheticRing.gestureSetting(mode: 0x00, strength: 0x05)
        fake.script(.gestureRead, [.uart(bad), .uart(reply)])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .finished)
        XCTAssertEqual(Array(received(result).suffix(2)), [RingHex.string(bad), RingHex.string(reply)])
        XCTAssertEqual(result.gestureReply, reply)
    }

    func testABigDataChunkIsNotRecorded() async {
        let fake = FakeRing(today: SyncFixture.today)
        let chunk: [UInt8] = [0xBC, 0x27, 0x02, 0x00, 0x00, 0x00, 0x01, 0x02]
        let reply = SyntheticRing.gestureSetting(mode: 0x00, strength: 0x05)
        fake.script(.gestureRead, [.bigData(chunk), .uart(reply)])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .finished)
        XCTAssertEqual(result.gestureReply, reply)
        XCTAssertFalse(result.packets.contains { $0.bytes == chunk })
        XCTAssertEqual(result.packets.count, 5)
    }

    func testElapsedCountsFromTheStartOfTheRun() async throws {
        let clock = VirtualClock()
        clock.advance(by: .seconds(5))
        let fake = FakeRing(today: SyncFixture.today, clock: clock)
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .finished)
        let first = try XCTUnwrap(result.packets.first)
        XCTAssertLessThan(first.elapsed, .seconds(1))
        XCTAssertEqual(first.elapsed, .zero)
        XCTAssertLessThan(result.duration, .seconds(1))
        XCTAssertEqual(result.logLines.first, "2026-11-10 08:00:05 sent " + Self.batteryHex)
    }

    func testEveryLogLineHasTheTimeTheRunHandledThePacket() async {
        let fake = FakeRing(today: SyncFixture.today)
        let battery = SyntheticRing.battery(BatteryStatus(percent: 63, charging: false))
        let reply = SyntheticRing.gestureSetting(mode: 0x00, strength: 0x07)
        fake.script(.battery, [.pause(.seconds(1)), .uart(battery)])
        fake.script(.gestureRead, [.pause(.seconds(1)), .uart(reply)])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .finished)
        // The packet-size notice comes 20 ms after the connect; each reply 1 s and 20 ms after its request.
        XCTAssertEqual(result.packets.map(\.elapsed), [.zero, .milliseconds(20), .milliseconds(1_040),
                                                       .milliseconds(1_040), .milliseconds(2_060)])
        XCTAssertEqual(result.logLines, [
            "2026-11-10 08:00:00 sent " + Self.batteryHex,
            "2026-11-10 08:00:00 received " + RingHex.string(SyntheticRing.packetSize()),
            "2026-11-10 08:00:01 received " + RingHex.string(battery),
            "2026-11-10 08:00:01 sent " + Self.gestureHex,
            "2026-11-10 08:00:02 received " + RingHex.string(reply),
        ])
    }

    // MARK: Failure endings (GestureStubLink)

    func makeRun(_ link: GestureStubLink, clock: any SyncClock, replyTimeout: Duration = GestureTestRun.defaultReplyTimeout)
        -> GestureTestRun {
        GestureTestRun(link: link, buildMode: .owner, markerMode: { .owner }, wallNow: { SyncFixture.start },
                       clock: clock, replyTimeout: replyTimeout, connectTimeout: .seconds(10),
                       discoveryTimeout: .seconds(10))
    }

    func testASecondRunWhileTheFirstIsConnectingDoesNothing() async {
        let link = GestureStubLink(clock: VirtualClock())
        let gate = GestureTestGate()
        link.firstConnectWaitsFor = gate
        let run = makeRun(link, clock: link.clock)
        let first = Task { await run.run() }
        await gate.arrival()
        let second = await run.run()
        XCTAssertEqual(second.end, .alreadyRunning)
        XCTAssertTrue(second.packets.isEmpty)
        XCTAssertEqual(link.commands, [])
        XCTAssertEqual(link.disconnectCount, 0)
        XCTAssertEqual(link.connectCount, 1)
        // A refused call leaves the first run marked as running: a third call is refused too.
        let third = await run.run()
        XCTAssertEqual(third.end, .alreadyRunning)
        XCTAssertEqual(link.connectCount, 1)
        gate.open()
        let result = await first.value
        XCTAssertEqual(result.end, .finished)
        XCTAssertEqual(link.commands, [.battery, .gestureRead])
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testAWriteOnALinkThatIsNotConnectedIsALinkDrop() async {
        let link = GestureStubLink(clock: VirtualClock())
        link.writeErrors[.gestureRead] = RingLinkError.notConnected
        let result = await makeRun(link, clock: link.clock).run()
        XCTAssertEqual(result.end, .linkDropped(.gestureSetting))
        XCTAssertEqual(link.commands, [.battery, .gestureRead])
        XCTAssertNil(result.gestureReply)
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testAnyOtherWriteErrorIsAFailedWrite() async {
        struct Other: Error {}
        for error: any Error in [RingLinkError.writeFailed("synthetic"), Other()] {
            let link = GestureStubLink(clock: VirtualClock())
            link.writeErrors[.battery] = error
            let result = await makeRun(link, clock: link.clock).run()
            XCTAssertEqual(result.end, .writeFailed(.battery), "\(error)")
            XCTAssertEqual(link.commands, [.battery])
            XCTAssertTrue(result.packets.isEmpty)
            XCTAssertEqual(link.disconnectCount, 1)
        }
    }

    func testAWaitThatThrowsIsALinkDrop() async {
        let link = GestureStubLink(clock: VirtualClock())
        link.nextEventError = RingLinkError.notConnected
        let result = await makeRun(link, clock: link.clock).run()
        XCTAssertEqual(result.end, .linkDropped(.battery))
        XCTAssertEqual(link.commands, [.battery])
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testACancelDuringTheConnectWritesNothing() async {
        let link = GestureStubLink(clock: VirtualClock())
        let run = makeRun(link, clock: link.clock)
        link.onConnect = { run.cancel() }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(link.commands, [])
        XCTAssertTrue(result.packets.isEmpty)
        // It stopped right after the connect, before looking for the ring's services.
        XCTAssertEqual(link.discoverCount, 0)
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testACancelDuringAConnectThatFailsIsACancel() async {
        let link = GestureStubLink(clock: VirtualClock())
        let run = makeRun(link, clock: link.clock)
        link.onConnect = { run.cancel() }
        link.connectError = .connectTimedOut
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(link.commands, [])
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testACancelInTheWaitThatBringsTheBatteryReplyStopsTheRun() async {
        // The battery is out of range too: the cancel decides, not the battery rule.
        let link = GestureStubLink(clock: VirtualClock())
        link.replies[.battery] = [.uart(SyntheticRing.battery(BatteryStatus(percent: 10, charging: false)))]
        let run = makeRun(link, clock: link.clock)
        link.onEvent = { _ in run.cancel() }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(link.commands, [.battery])
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testACancelInTheWaitThatBringsTheLastReplyLeavesTheRunFinished() async {
        let link = GestureStubLink(clock: VirtualClock())
        let run = makeRun(link, clock: link.clock)
        link.onEvent = { event in
            if case .uart(let bytes) = event, bytes.first == 0x3B { run.cancel() }
        }
        let result = await run.run()
        XCTAssertEqual(result.end, .finished)
        XCTAssertEqual(result.gestureReply, SyntheticRing.gestureSetting(mode: 0x00, strength: 0x04))
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testCancellingTheTaskDuringTheConnectIsACancel() async {
        // Real time here: the stub's connect sleeps unless the task is cancelled, and then throws
        // CancellationError, as the phone's link does when Stop is pressed during the connect.
        let link = GestureStubLink(clock: SystemSyncClock())
        let connecting = GestureTestGate()
        link.onConnect = {
            connecting.arrive()
            try await Task.sleep(for: .seconds(20))
        }
        let run = makeRun(link, clock: link.clock)
        let started = ContinuousClock.now
        let task = Task { await run.run() }
        await connecting.arrival()
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
        XCTAssertEqual(link.commands, [])
        XCTAssertTrue(result.packets.isEmpty)
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testACancelWhenANoticeComesDuringTheGestureSettingWaitStopsTheRun() async {
        // The cancel lands while the wait hands over a notice; the reply that follows is not read.
        let link = GestureStubLink(clock: VirtualClock())
        let notice = SyntheticRing.packetSize()
        link.replies[.gestureRead] = [.uart(notice), .uart(SyntheticRing.gestureSetting(mode: 0x00, strength: 0x04))]
        let run = makeRun(link, clock: link.clock)
        link.onEvent = { event in
            if case .uart(let bytes) = event, bytes == notice { run.cancel() }
        }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertNil(result.gestureReply)
        XCTAssertEqual(result.packets.last?.bytes, notice)
        XCTAssertEqual(link.commands, [.battery, .gestureRead])
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testACancelThenAFailedWriteIsACancel() async {
        let link = GestureStubLink(clock: VirtualClock())
        link.writeErrors[.battery] = RingLinkError.writeFailed("synthetic")
        let run = makeRun(link, clock: link.clock)
        link.onWrite = { _ in run.cancel() }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(link.commands, [.battery])
        XCTAssertTrue(result.packets.isEmpty)
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testACancelThenAWaitThatThrowsIsACancel() async {
        let link = GestureStubLink(clock: VirtualClock())
        link.nextEventError = RingLinkError.notConnected
        let run = makeRun(link, clock: link.clock)
        link.onWait = { run.cancel() }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(link.commands, [.battery])
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testElapsedIncludesTheTimeTheConnectTook() async throws {
        let clock = VirtualClock()
        let link = GestureStubLink(clock: clock)
        link.onConnect = { clock.advance(by: .seconds(2)) }
        let result = await makeRun(link, clock: clock).run()
        XCTAssertEqual(result.end, .finished)
        XCTAssertEqual(try XCTUnwrap(result.packets.first).elapsed, .seconds(2))
        XCTAssertEqual(result.duration, .seconds(2))
    }

    func testTheRunWaitsForEachReplyForItsReplyTimeout() async {
        let link = GestureStubLink(clock: VirtualClock())
        link.replies[.battery] = []
        let result = await makeRun(link, clock: link.clock, replyTimeout: .seconds(1)).run()
        XCTAssertEqual(result.end, .noReply(.battery))
        XCTAssertEqual(result.duration, .seconds(1))
        XCTAssertEqual(link.commands, [.battery])
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testACancelDuringDiscoverWritesNothing() async {
        let link = GestureStubLink(clock: VirtualClock())
        let run = makeRun(link, clock: link.clock)
        link.onDiscover = { run.cancel() }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(link.discoverCount, 1)
        XCTAssertEqual(link.commands, [])
        XCTAssertTrue(result.packets.isEmpty)
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testANoticeDoesNotStretchTheReplyWait() async {
        // A packet-size notice 2 s into the battery wait: the wait still ends 3 s after the write.
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(.battery, [.pause(.seconds(2)), .uart(SyntheticRing.packetSize())])
        let result = await makeRun(fake).run()
        XCTAssertEqual(result.end, .noReply(.battery))
        XCTAssertEqual(result.duration, .seconds(3))
    }

    func testATaskCancelDuringTheBatteryWriteReadsNoReply() async {
        let fake = FakeRing(today: SyncFixture.today)
        let run = makeRun(fake)
        fake.onWrite = { command in
            if command == .battery { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let result = await Task { await run.run() }.value
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertNil(result.batteryReply)
        XCTAssertEqual(result.packets.map(\.direction), [.sent])
    }

    func testACancelThenAWriteOnALostLinkIsACancel() async {
        let link = GestureStubLink(clock: VirtualClock())
        link.writeErrors[.battery] = RingLinkError.notConnected
        let run = makeRun(link, clock: link.clock)
        link.onWrite = { _ in run.cancel() }
        let result = await run.run()
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertEqual(link.commands, [.battery])
        XCTAssertTrue(result.packets.isEmpty)
        XCTAssertEqual(link.disconnectCount, 1)
    }

    func testCancellingTheTaskEndsTheReplyWaitAtOnce() async {
        // Real time here: the stub's wait for the gesture reply sleeps for the whole timeout unless the task
        // is cancelled.
        let link = GestureStubLink(clock: SystemSyncClock())
        link.replies[.gestureRead] = []
        let waiting = GestureTestGate()
        link.waitingForReply = waiting
        let run = makeRun(link, clock: link.clock, replyTimeout: .seconds(20))
        let started = ContinuousClock.now
        let task = Task { await run.run() }
        await waiting.arrival()
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.end, .cancelled)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
        XCTAssertEqual(link.commands, [.battery, .gestureRead])
        XCTAssertNil(result.gestureReply)
        XCTAssertEqual(link.disconnectCount, 1)
    }
}

/// A one-way gate for the stub link: `wait()` suspends until `open()`; `arrival()` returns once someone
/// waits (or once the stub reaches the point that it marks).
final class GestureTestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var arrived = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    /// Marks the arrival without waiting.
    func arrive() {
        lock.lock()
        arrived = true
        let woken = watchers
        watchers = []
        lock.unlock()
        woken.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            arrived = true
            let woken = watchers
            watchers = []
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
            woken.forEach { $0.resume() }
        }
    }

    func arrival() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if arrived {
                lock.unlock()
                continuation.resume()
            } else {
                watchers.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let woken = waiters
        waiters = []
        lock.unlock()
        woken.forEach { $0.resume() }
    }
}

/// A test-only `RingLink` for the endings FakeRing cannot reach: a connect that waits or runs a hook, a
/// write or a wait that throws, hooks in the write and the wait, and a wait that sleeps in real time.
/// Without a reply set for a request, it answers the battery read with 76 % off the charger and the
/// gesture setting read with mode 00.
final class GestureStubLink: RingLink, @unchecked Sendable {
    let clock: any SyncClock
    private let lock = NSLock()
    private var queued: [RingLinkEvent] = []
    private var _commands: [RingCommand] = []
    private var _connects = 0
    private var _discovers = 0
    private var _disconnects = 0

    /// Set before the run starts.
    var replies: [RingCommand: [RingLinkEvent]] = [
        .battery: [.uart(SyntheticRing.battery(BatteryStatus(percent: 76, charging: false)))],
        .gestureRead: [.uart(SyntheticRing.gestureSetting(mode: 0x00, strength: 0x04))],
    ]
    var writeErrors: [RingCommand: any Error] = [:]
    var nextEventError: (any Error)?
    var connectError: RingLinkError?
    /// Called in each connect, after the gate below and before `connectError` is thrown.
    var onConnect: (@Sendable () async throws -> Void)?
    /// Called with each request's command once it is recorded, before its write error is thrown.
    var onWrite: (@Sendable (RingCommand) -> Void)?
    /// Called in each discover, after it is counted.
    var onDiscover: (@Sendable () -> Void)?
    /// Called at the start of each wait, before `nextEventError` is thrown.
    var onWait: (@Sendable () -> Void)?
    /// Called with each queued event just before a wait returns it.
    var onEvent: (@Sendable (RingLinkEvent) -> Void)?
    /// The first connect waits until this gate opens; later connects do not.
    var firstConnectWaitsFor: GestureTestGate?
    /// Marked when a wait for a reply finds nothing queued and starts sleeping.
    var waitingForReply: GestureTestGate?

    init(clock: any SyncClock) {
        self.clock = clock
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var commands: [RingCommand] { locked { _commands } }
    var connectCount: Int { locked { _connects } }
    var discoverCount: Int { locked { _discovers } }
    var disconnectCount: Int { locked { _disconnects } }

    func connect(timeout: Duration) async throws {
        let first = locked { () -> Bool in
            _connects += 1
            return _connects == 1
        }
        if first, let gate = firstConnectWaitsFor { await gate.wait() }
        try await onConnect?()
        if let connectError { throw connectError }
    }

    func discover(timeout: Duration) async throws {
        locked { _discovers += 1 }
        onDiscover?()
    }

    func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard check() else { return false }
        locked { _commands.append(request.command) }
        onWrite?(request.command)
        if let error = writeErrors[request.command] { throw error }
        let events = replies[request.command] ?? []
        locked { queued += events }
        return true
    }

    func nextEvent(timeout: Duration) async throws -> RingLinkEvent? {
        onWait?()
        if let nextEventError { throw nextEventError }
        if let event = locked({ queued.isEmpty ? nil : queued.removeFirst() }) {
            onEvent?(event)
            return event
        }
        if let virtual = clock as? VirtualClock {
            virtual.advance(by: timeout)
            return nil
        }
        waitingForReply?.arrive()
        try await Task.sleep(for: timeout)
        return nil
    }

    func disconnect() async {
        locked { _disconnects += 1 }
    }

    func checkSystemHold() async -> Bool { false }
}
