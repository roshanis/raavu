// Issue 206. The phone, clock, pin and all values on the ring are made up.
import Foundation
import XCTest
import RingHealth
import RingKit
@testable import RingSync

final class TravelTests: XCTestCase {
    private let west = -6 * 3600, east = 11 * 3600
    private let nov11 = SyncFixture.day(-1)

    private func pull(_ fake: FakeRing, _ history: RingHistory, wall: String, phone: Int, hint: Int?,
                      writes: ClockWriteLog? = nil, lost: CancelFlag? = nil) -> SyncEngine {
        let start = WallSecond(iso: wall)!
        let clock = fake.clock
        let now: @Sendable () -> WallSecond = {
            WallSecond(secondsSince1970: start.secondsSince1970 + clock.elapsed.components.seconds)!
        }
        return SyncEngine(link: fake, history: history, buildMode: .owner, settingsWrites: false,
                          markerMode: { .owner }, wallNow: now,
                          ringClock: RingClockZone(ringOffsetSeconds: hint, phoneNow: {
                              PhoneTime(wall: now(), offsetSeconds: phone)
                          }), clock: clock, timeouts: SyncFixture.timeouts,
                          onClockWrite: { writes?.add($0) }, onZoneLost: { lost?.set() })
    }

    /// Compare actual values as well as the date sets. Battery is on the phone clock.
    private func checkWeek(_ fake: FakeRing, _ history: RingHistory, empty: Set<Int> = []) async throws {
        let reference = try RingHistory.inMemory()
        let local = FakeRing(today: fake.today)
        local.emptyActivityDays = empty
        let expected = await pull(local, reference, wall: fake.today.iso + "T08:00:00", phone: west, hint: west).run()
        XCTAssertEqual(expected.outcome, .complete)
        let truth = try ChaosState.read(reference.database)
        let requests = fake.commands.compactMap { command -> RingDay? in
            if case .hrLog(let day) = command { return day }
            return nil
        }
        XCTAssertEqual(requests.count, 7)
        XCTAssertEqual(Set(requests), Set((0...6).compactMap { fake.today.adding(days: -$0) }))
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let got = try ChaosState.read(history.database)
            ChaosLoopTests.checkSame(got, truth, replay ? "replay" : "live")
            XCTAssertEqual(got.samples.filter { $0.kind == "hrv" }.count, 336)
            XCTAssertEqual(got.samples.filter { $0.kind == "hr" }.count, 154)
            XCTAssertEqual(got.samples.filter { $0.kind == "stress" && $0.ts.hasPrefix(fake.today.iso) }.count, 48)
        }
    }

    func testMacSetItFirstAndDisconnected_evenWhenOnlyTheLastDayHasSteps() async throws {
        for empty in [Set<Int>(), [0], Set(0...5)] {
            let history = try RingHistory.inMemory()
            let fake = FakeRing(today: nov11)
            fake.emptyActivityDays = empty
            let lost = CancelFlag()
            let result = await pull(fake, history, wall: "2026-11-11T01:00:00", phone: east, hint: west, lost: lost)
                .run(SyncOptions(setClock: true))
            XCTAssertTrue(lost.isSet)
            XCTAssertNil(result.clockWrite)
            XCTAssertEqual(result.outcome, .complete)
            try await checkWeek(fake, history, empty: empty)
        }
    }

    func testStoppedInsideTheWriteAndLegacyRingSwitch() async throws {
        let name = "travel-tests-" + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        let old = RingPin(address: nil, peripheralID: UUID())
        let new = RingPin(address: nil, peripheralID: UUID())
        XCTAssertTrue(RingZoneBinding.isOpen(for: new, defaults: d), "no binding on upgrade")
        RingZoneBinding.save(open: false, for: old, defaults: d)
        XCTAssertFalse(RingZoneBinding.isOpen(for: old, defaults: d))
        XCTAssertTrue(RingZoneBinding.isOpen(for: new, defaults: d))
        XCTAssertTrue(RingZoneBinding.isOpen(for: nil, defaults: d))
        let writes = ClockWriteLog(memory: RingClockMemory(day: "2026-11-09", offsetSeconds: west))
        let fake = FakeRing(today: SyncFixture.today)
        let engine = pull(fake, try RingHistory.inMemory(), wall: "2026-11-11T01:00:00", phone: east, hint: west, writes: writes)
        fake.onWrite = { command in
            guard isSetTime(command) else { return }
            XCTAssertEqual(writes.all.map(\.outcome), [.sending])
            XCTAssertNil(writes.memory.ringOffsetSeconds)
            RingZoneBinding.save(open: writes.memory.zoneOpen, for: old, defaults: UserDefaults(suiteName: name)!)
            engine.cancel()
        }
        let result = await engine.run(SyncOptions(setClock: true))
        fake.onWrite = nil
        XCTAssertEqual(result.outcome, .cancelled)
        for pin in [old, new] {
            let open = RingZoneBinding.isOpen(for: pin, defaults: d)
            XCTAssertTrue(open)
            let local = FakeRing(today: nov11), history = try RingHistory.inMemory()
            _ = await pull(local, history, wall: "2026-11-11T01:00:00", phone: east, hint: open ? nil : west).run()
            try await checkWeek(local, history)
        }
    }

    func testClosingTimeoutOrEitherQueueOrderThenBackHome() async throws {
        let battery = FakeRing.Reply.uart(SyntheticRing.packet(RingCommandID.battery, [70, 0]))
        let rejection = FakeRing.Reply.uart(SyntheticRing.errorReply(RingCommandID.setTime))
        for closing in [[], [battery, rejection], [rejection, battery]] {
            let fake = FakeRing(today: SyncFixture.today)
            let before = RingClockMemory(day: "2026-11-09", offsetSeconds: west)
            let seen = ClockWriteLog(memory: before)
            let lost = CancelFlag()
            fake.script(.battery, [battery])
            fake.script(.battery, closing)
            fake.onWrite = { command in
                if command == .battery && fake.commands.contains(where: isSetTime) {
                    fake.letQueueFill(for: .milliseconds(100))
                }
            }
            let result = await pull(fake, try RingHistory.inMemory(), wall: "2026-11-11T01:00:00",
                                    phone: east, hint: west, writes: seen, lost: lost).run(SyncOptions(setClock: true))
            fake.onWrite = nil
            XCTAssertEqual(result.outcome, .partial)
            if closing.isEmpty {
                XCTAssertEqual(result.clockWrite?.outcome, .silent)
                XCTAssertNil(seen.memory.ringOffsetSeconds)
            } else {
                XCTAssertEqual(result.clockWrite?.outcome, .rejectedLate)
                XCTAssertNil(seen.memory.ringOffsetSeconds)
                XCTAssertNil(result.clockSetTo)
                XCTAssertTrue(lost.isSet)
                XCTAssertEqual(seen.memory.log, before.log)
            }
            let home = FakeRing(today: nov11), history = try RingHistory.inMemory()
            _ = await pull(home, history, wall: "2026-11-11T08:00:00", phone: west,
                           hint: lost.isSet ? nil : seen.memory.ringOffsetSeconds).run()
            try await checkWeek(home, history)
        }
    }

    func testReturnHomeDuringConnectionWithNoTrustedZone() async throws {
        let world = try ChaosWorld(round: 9620)
        defer { world.removeFiles() }
        let shift = world.phoneShift
        shift.seconds = 17 * 3600
        let result = await world.engine(ringOffset: nil, phoneBase: west, onProgress: { progress in
            if progress.stage == .discovering { shift.seconds = 0 }
        }).run()
        XCTAssertEqual(result.outcome, .complete)
        try await checkWeek(world.fake, world.history)
    }

    func testSummerTimeInBothDirectionsAndSixtySecondsOfDrift() async throws {
        for (phone, hint, wall, day) in [
            (west, west + 3600, "2026-11-10T23:00:30", SyncFixture.today), // slow
            (west, west + 3600, "2026-11-10T22:59:30", nov11),             // fast
            (west + 3600, west, "2026-11-11T00:59:30", nov11),             // fast
            (west + 3600, west, "2026-11-11T01:00:30", SyncFixture.today), // slow
            (west, west + 3600, "2026-11-10T23:30:00", nov11),
            (west + 3600, west, "2026-11-11T00:30:00", SyncFixture.today)
        ] {
            let fake = FakeRing(today: day), history = try RingHistory.inMemory()
            let result = await pull(fake, history, wall: wall, phone: phone, hint: hint).run(SyncOptions(setClock: true))
            XCTAssertLessThan(result.duration, .seconds(20))
            XCTAssertEqual(result.outcome, .complete, wall)
            try await checkWeek(fake, history)
        }
    }

    func testTwoCredibleDatesLeaveRelativeDataRawAndBlockClock() async throws {
        let fake = FakeRing(today: SyncFixture.today), history = try RingHistory.inMemory()
        var activity = SyntheticRing.activity(day: SyncFixture.today)
        activity[2] = SyntheticRing.activity(day: nov11)[2]
        fake.script(.activity(daysAgo: 0), activity.map { .uart($0) })
        let result = await pull(fake, history, wall: "2026-11-10T17:05:00", phone: west, hint: west)
            .run(SyncOptions(setClock: true))
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertNil(result.clockWrite)
        let raw = try history.database.rawPackets()
        XCTAssertTrue(raw.contains { $0.label.hasPrefix("held:hrv:") })
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let got = try ChaosState.read(history.database)
            XCTAssertFalse(got.samples.contains { ["hrv", "stress", "spo2", "temp"].contains($0.kind) })
            XCTAssertTrue(got.nights.isEmpty)
        }
    }

    func testSilentSetCutOffDuringClosingReadStillPlacesNoon() async throws {
        let fake = FakeRing(today: SyncFixture.today)
        let past = ClockSet(wall: WallSecond(iso: "2026-11-09T09:00:00")!, secondsFromGMT: west + 3600)!
        let before = RingClockMemory(log: [past.text], day: "2026-11-09", offsetSeconds: west + 3600)
        let writes = ClockWriteLog(memory: before)
        let engine = pull(fake, try RingHistory.inMemory(), wall: "2026-11-10T09:00:00", phone: west,
                          hint: west + 3600, writes: writes)
        fake.onWrite = { command in
            if command == .battery && fake.commands.contains(where: isSetTime) { engine.cancel() }
        }
        let result = await engine.run(SyncOptions(setClock: true))
        fake.onWrite = nil
        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertTrue(writes.memory.zoneOpen)
        XCTAssertEqual(writes.memory.log.count, 2)
        let again = writes.memory.applying(wall: WallSecond(iso: "2026-11-10T15:00:00")!, offset: west, kept: (true, true))
        for memory in [writes.memory, again] {
            let map = RingClockMap(sets: ClockSetLog.parse(memory.log),
                                   zone: FixedRulesZone(identifier: "home", steps: [(fromUnix: 0, offset: west)]))
            XCTAssertEqual(map.placeSlot(start: WallMinute(iso: "2026-11-10T12:00")!, minutes: 15), .placed(offset: west))
        }
    }

    func testFFAtPointTwoAfterMidnightDoesNotMoveTheFortyEightSlots() async throws {
        for (command, kind, day) in [(RingCommand.stress, "stress", SyncFixture.today),
                                     (.hrv(daysAgo: 6), "hrv", SyncFixture.day(6))] {
            let history = try RingHistory.inMemory()
            let fake = FakeRing(today: SyncFixture.today)
            let clock = fake.clock
            let sent = ElapsedBox()
            let start = WallSecond(iso: "2026-11-10T23:59:59")!
            let wall: @Sendable () -> WallSecond = {
                let elapsed = clock.elapsed - (sent.value ?? clock.elapsed)
                return WallSecond(secondsSince1970: start.secondsSince1970 + (elapsed + .milliseconds(700)).components.seconds)!
            }
            let packets = ChaosWorld.healthy(command)
            // Packet 4 arrives at +100 ms (23:59:59.8), FF at +500 ms.
            fake.script(command, Array(packets.dropLast()) + [.pause(.milliseconds(380)), packets.last!])
            fake.onWrite = { current in
                if current == command {
                    sent.set(clock.elapsed)
                    fake.letQueueFill(for: .milliseconds(500))
                    fake.passMidnight()
                }
            }
            let zone = west
            let engine = SyncEngine(link: fake, history: history, buildMode: .owner, markerMode: { .owner },
                                    wallNow: wall, ringClock: RingClockZone(ringOffsetSeconds: zone, phoneNow: {
                                        PhoneTime(wall: wall(), offsetSeconds: zone)
                                    }), clock: clock, timeouts: SyncFixture.timeouts)
            let result = await engine.run()
            fake.onWrite = nil
            XCTAssertNotNil(sent.value)
            XCTAssertNil(result.clockWrite)
            XCTAssertEqual(result.steps.first { $0.command == command }?.rows[kind], 48)
            let reference = try await ChaosWorld.referenceState().samples.filter { $0.kind == kind && $0.ts.hasPrefix(day.iso) }
            XCTAssertEqual(reference.count, 48)
            for replay in [false, true] {
                if replay { XCTAssertEqual(try history.reparse().errors, []) }
                let saved = try ChaosState.read(history.database).samples.filter { $0.kind == kind && $0.ts.hasPrefix(day.iso) }
                XCTAssertEqual(saved, reference)
            }
        }
    }

    func testDueClockDoesNotPromoteANightRetryToAFullPull() async throws {
        let fake = FakeRing(today: SyncFixture.today)
        fake.script(where: isSetTime, [.uart(SyntheticRing.errorReply(RingCommandID.setTime))])
        let engine = pull(fake, try RingHistory.inMemory(), wall: "2026-11-10T09:00:00", phone: west, hint: west + 3600)
        let result = await engine.run(SyncOptions(scope: .todayOnly, setClock: true, rereadNight: true))
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(result.nightsRead, 1)
        XCTAssertEqual(fake.commands.filter(isHistory),
                       SyncPlan.historyCommands(scope: .todayOnly, today: SyncFixture.today, rereadNight: true))
        XCTAssertEqual(result.clockWrite?.outcome, .rejected)
    }

    func testNoActivityOnEitherDateKeepsMainHeartWeekAndHoldsOnlyUndatedData() async throws {
        let history = try RingHistory.inMemory()
        let fake = FakeRing(today: nov11)
        fake.emptyActivityDays = Set(0...6)
        let result = await pull(fake, history, wall: "2026-11-11T01:00:00", phone: east, hint: west).run()
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertNil(result.clockWrite)
        XCTAssertTrue(try history.database.rawPackets().contains { $0.label.hasPrefix("held:big:temp") })
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let stored = try ChaosState.read(history.database)
            XCTAssertEqual(stored.samples.count, 154)
            XCTAssertTrue(stored.samples.allSatisfy { $0.kind == "hr" })
            XCTAssertTrue(stored.nights.isEmpty)
        }
    }

    func testYesterdayCanCorrectTheOnlyHeartRequestWithoutChangingTheScope() async throws {
        let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
        fake.emptyActivityDays = [0]
        let result = await pull(fake, history, wall: "2026-11-11T01:00:00", phone: east, hint: nil)
            .run(SyncOptions(scope: .todayAndYesterday, setClock: true))
        XCTAssertEqual(fake.commands.filter(isHistory), [
            .activity(daysAgo: 0), .hrLog(day: nov11), .hrv(daysAgo: 0), .activity(daysAgo: 1),
            .stress, .v2(.temperature), .hrLog(day: SyncFixture.today)])
        XCTAssertEqual(result.rows["hr"], 22)
        XCTAssertNil(result.clockWrite)
        let reference = try await ChaosWorld.referenceState()
        let want = reference.samples.filter {
            ($0.kind == "hr" || $0.kind == "hrv" || $0.kind == "stress") && $0.ts.hasPrefix(SyncFixture.today.iso)
        }
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let got = try ChaosState.read(history.database).samples.filter { ["hr", "hrv", "stress"].contains($0.kind) }
            XCTAssertEqual(got, want)
        }
    }

    func testAnActivityDateCannotInvalidateTheZoneBeforeItsRawInsert() async throws {
        let history = try RingHistory.inMemory(), fake = FakeRing(today: nov11)
        try history.database.connection.execute("""
            CREATE TEMP TRIGGER reject_raw BEFORE INSERT ON raw_packets
            BEGIN SELECT RAISE(ABORT, 'synthetic storage failure'); END
            """)
        let lost = CancelFlag()
        let result = await pull(fake, history, wall: "2026-11-11T01:00:00", phone: east, hint: west, lost: lost).run()
        guard case .storage = result.failure else { return XCTFail("Expected a storage error") }
        XCTAssertFalse(lost.isSet)
        XCTAssertNil(result.clockWrite)
        XCTAssertTrue(try history.database.rawPackets().isEmpty)
    }
}
