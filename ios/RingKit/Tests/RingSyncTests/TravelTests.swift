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
                      writes: ClockWriteLog? = nil, lost: CancelFlag? = nil, progress: ChaosProgress? = nil) -> SyncEngine {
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
                          onProgress: { progress?.record($0) }, onClockWrite: { writes?.add($0) }, onZoneLost: { lost?.set() })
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

    /// A ring chosen without an address keeps its zone once its address is seen. No other ring takes it over.
    func testTheZoneStaysWithARingThatGetsItsAddress() throws {
        let name = "travel-tests-" + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        let id = UUID()
        let address = try XCTUnwrap(RingAddress(bytes: [2, 0, 0, 0, 0, 1]))
        let other = try XCTUnwrap(RingAddress(bytes: [2, 0, 0, 0, 0, 2]))
        RingZoneBinding.save(open: false, for: RingPin(address: nil, peripheralID: id), defaults: d)
        XCTAssertFalse(RingZoneBinding.isOpen(for: RingPin(address: address, peripheralID: id), defaults: d))
        XCTAssertTrue(RingZoneBinding.isOpen(for: RingPin(address: address, peripheralID: UUID()), defaults: d))
        RingZoneBinding.save(open: false, for: RingPin(address: address, peripheralID: id), defaults: d)
        XCTAssertTrue(RingZoneBinding.isOpen(for: RingPin(address: address, peripheralID: UUID()), defaults: d),
                      "any device can advertise the address")
        XCTAssertTrue(RingZoneBinding.isOpen(for: RingPin(address: other, peripheralID: id), defaults: d))
        XCTAssertTrue(RingZoneBinding.isOpen(for: RingPin(address: address), defaults: d))
    }

    /// The address is first seen on the sync after a flight, with no steps yet that day. The kept zone asks for the
    /// ring's own week and sets the clock after it; without it, the phone's date comes first and the clock is left alone.
    func testAFlightRightAfterTheRingGetsItsAddress() async throws {
        let name = "travel-tests-" + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        let id = UUID(), address = try XCTUnwrap(RingAddress(bytes: [2, 0, 0, 0, 0, 1]))
        RingZoneBinding.save(open: false, for: RingPin(address: nil, peripheralID: id), defaults: d)
        let hint = RingZoneBinding.isOpen(for: RingPin(address: address, peripheralID: id), defaults: d) ? nil : west
        let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
        fake.emptyActivityDays = [0]
        let result = await pull(fake, history, wall: "2026-11-11T01:06:00", phone: east, hint: hint)
            .run(SyncOptions(setClock: true))
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(result.clockWrite?.outcome, .sent)
        let set = try XCTUnwrap(fake.commands.firstIndex { if case .setTime = $0 { return true } else { return false } })
        let lastHeart = try XCTUnwrap(fake.commands.lastIndex { if case .hrLog = $0 { return true } else { return false } })
        XCTAssertLessThan(lastHeart, set)
        let asked = fake.commands.compactMap { if case .hrLog(let day) = $0 { return day } else { return nil } }
        XCTAssertEqual(asked.first, SyncFixture.today, "the ring's day, not the phone's")
        XCTAssertEqual(Set(asked), Set((0...6).compactMap { SyncFixture.today.adding(days: -$0) }))
        let hrv = try ChaosState.read(history.database).samples.filter { $0.kind == "hrv" }
        XCTAssertEqual(hrv.map { String($0.ts.prefix(10)) }.max(), SyncFixture.today.iso)
    }

    /// The limit in docs/ACCURACY.md: a saved zone that is wrong but gives the phone's date, and no dated activity.
    /// Nothing shows the ring's own day, so its readings go under the phone's.
    func testAWrongZoneWithThePhonesDateAndNoActivityFilesUnderThePhonesDate() async throws {
        let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
        fake.emptyActivityDays = Set(0...6)
        let result = await pull(fake, history, wall: "2026-11-11T08:00:00", phone: east, hint: east - 3600).run()
        XCTAssertEqual(result.outcome, .complete)
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let hrv = try ChaosState.read(history.database).samples.filter { $0.kind == "hrv" }
            XCTAssertEqual(hrv.count, 336)
            XCTAssertEqual(hrv.map { String($0.ts.prefix(10)) }.max(), nov11.iso)
        }
    }

    /// With no saved zone (an update from 0.6.0, a new ring, a clock set that failed), a ring on another date still
    /// gets its clock set once everything is read, at any hour. It used to be refused for as long as the dates differed.
    func testARingOnAnotherDateWithNoSavedZoneGetsItsClock() async throws {
        let yesterday = SyncFixture.day(1).iso, tomorrow = nov11.iso
        for wall in [yesterday + "T08:05:00", yesterday + "T12:05:00", yesterday + "T23:50:00", tomorrow + "T01:05:00", tomorrow + "T01:15:00"] {
            let phone = wall.hasPrefix(yesterday) ? west : east
            let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
            let result = await pull(fake, history, wall: wall, phone: phone, hint: nil).run(SyncOptions(setClock: true))
            XCTAssertEqual(result.outcome, .complete, wall)
            XCTAssertEqual(result.clockWrite?.outcome, .sent, wall)
            XCTAssertEqual(result.clockWrite?.ringOffsetSeconds, phone, wall)
            XCTAssertNil(result.clockWrite?.previousOffsetSeconds, wall)
            XCTAssertEqual(fake.clockSetTo?.minute.ringDay.iso, String(wall.prefix(10)), wall)
            let set = try XCTUnwrap(fake.commands.firstIndex { if case .setTime = $0 { return true } else { return false } })
            let lastHistory = try XCTUnwrap(fake.commands.lastIndex {
                switch $0 {
                case .activity, .hrLog, .hrv, .stress, .v2: return true
                default: return false
                }
            })
            XCTAssertLessThan(lastHistory, set, "history first: \(wall)")
            try await checkWeek(fake, history)
        }
    }

    /// The clock would go back, and the ring's next midnight could be here in some zone: this sync leaves it.
    func testAnUnknownZoneNearAPossibleMidnightDoesNotMoveTheClockBack() async throws {
        for (time, sets) in [("T23:14:30", false), ("T23:07:00", true)] {
            let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
            let result = await pull(fake, history, wall: SyncFixture.day(1).iso + time, phone: -12 * 3600, hint: nil)
                .run(SyncOptions(setClock: true))
            XCTAssertEqual(result.clockWrite != nil, sets, time)
            XCTAssertEqual(fake.clockSetTo != nil, sets, time)
        }
    }

    /// Steps lost or damaged on the way are asked for again, and the clock waits while some the ring has are missing.
    /// An undamaged answer that stays the same is the ring's way, and doesn't hold the clock back for good.
    func testStepsMissingFromTodayOrYesterdayHoldTheClock() async throws {
        for ago in [0, 1] {
            let whole = SyntheticRing.activity(day: SyncFixture.day(ago))
            let at = try XCTUnwrap(whole.firstIndex { $0[1] != 0xF0 && $0[5] == 1 })
            var gap = whole, badSum = whole, badMonth = whole
            gap.remove(at: at)
            badSum[at][15] ^= 0xFF
            badMonth[at] = SyntheticRing.packet(RingCommandID.activity, [whole[at][1], 0x13] + Array(whole[at][3...14]))
            let fewer = whole.filter { $0[1] == 0xF0 } + whole.filter { $0[1] != 0xF0 && $0[5] == 0 }.map {
                SyntheticRing.packet(RingCommandID.activity, Array($0[1...5]) + [1] + Array($0[7...14]))
            }
            let none = [SyntheticRing.packet(RingCommandID.activity, [0xFF])]
            let other = SyntheticRing.activity(day: SyncFixture.day(3))
            // The packets that were left, now said to be the whole day.
            let left = gap.filter { $0[1] != 0xF0 }
            let renumbered = gap.filter { $0[1] == 0xF0 } + left.enumerated().map { i, packet in
                SyntheticRing.packet(RingCommandID.activity, Array(packet[1...4]) + [UInt8(i), UInt8(left.count)] + Array(packet[7...14]))
            }
            // Something else in the place of the lost packet.
            var doubled = whole, stray = whole
            doubled[at] = whole[at - 1]
            stray[at] = try XCTUnwrap(other.first { $0[1] != 0xF0 && $0[5] == 1 })
            for (name, first, second, sets) in [
                ("gap, then whole", gap, whole, true), ("bad checksum, then whole", badSum, whole, true),
                ("bad month, then whole", badMonth, whole, true), ("gap twice", gap, gap, true),
                ("bad checksum twice", badSum, badSum, false), ("bad month twice", badMonth, badMonth, false),
                ("then fewer", gap, fewer, false), ("then nothing", gap, none, false), ("then another day", gap, other, false),
                ("bad checksum, then the rest renumbered", badSum, renumbered, false),
                ("gap, then the rest renumbered", gap, renumbered, false),
                ("gap, then one packet doubled", gap, doubled, false), ("gap, then a packet of another day", gap, stray, false),
            ] {
                let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
                fake.script(.activity(daysAgo: ago), first.map { .uart($0) })
                fake.script(.activity(daysAgo: ago), second.map { .uart($0) })
                let result = await pull(fake, history, wall: SyncFixture.today.iso + "T16:07:00", phone: west, hint: west)
                    .run(SyncOptions(scope: .todayAndYesterday, setClock: true))
                XCTAssertEqual(result.clockWrite != nil, sets, "\(ago) \(name)")
                XCTAssertEqual(fake.clockSetTo != nil, sets, "\(ago) \(name)")
                XCTAssertEqual(result.outcome, sets ? .complete : .partial, "\(ago) \(name)")
                XCTAssertEqual(fake.commands.filter { $0 == .activity(daysAgo: ago) }.count, 2, "\(ago) \(name)")
            }
        }
    }

    /// A saved zone that proves wrong is dropped and the clock left alone. The next sync sets it.
    func testTheSyncAfterAWrongSavedZoneSetsTheClock() async throws {
        let history = try RingHistory.inMemory(), lost = CancelFlag(), wall = SyncFixture.day(1).iso + "T12:05:00"
        let first = await pull(FakeRing(today: SyncFixture.today), history, wall: wall, phone: west, hint: west, lost: lost)
            .run(SyncOptions(setClock: true))
        XCTAssertNil(first.clockWrite)
        XCTAssertTrue(lost.isSet)
        let next = await pull(FakeRing(today: SyncFixture.today), history, wall: wall, phone: west, hint: nil)
            .run(SyncOptions(setClock: true))
        XCTAssertEqual(next.clockWrite?.outcome, .sent)
    }

    /// Today's activity doesn't finish and later replies are late, so they can look a day ahead: what is left of
    /// today's, once, twice or in parts, or whole replies that each answer the request before, for a while or to the end.
    /// The two date checks at the end can also get late, repeated or cut replies.
    /// That must not move the week, live, replayed or after a clean sync.
    func testLateRepliesAsTheFirstDateDoNotMoveTheWeek() async throws {
        let today = SyncFixture.today, slots = SyntheticRing.activity(day: today)
        let late = try XCTUnwrap(slots.last), yesterday = SyntheticRing.activity(day: SyncFixture.day(1))
        func uart(_ packets: [[UInt8]]) -> [FakeRing.Reply] { packets.map { .uart($0) } }
        func lagging(_ days: ClosedRange<Int>) -> [Int: [FakeRing.Reply]] {
            Dictionary(uniqueKeysWithValues: days.map { ($0, uart(SyntheticRing.activity(day: SyncFixture.day($0 - 1)))) })
        }
        let parts = uart(slots.dropLast()) + [.pause(.milliseconds(4100)), .uart(late)] + uart(yesterday)
        let day6 = SyntheticRing.activity(day: SyncFixture.day(6)), good = [1: uart(yesterday)]
        // The replies to the date checks are given where the date can't be settled.
        let ways: [(String, [Int: [FakeRing.Reply]], [[[UInt8]]])] = [
            ("one", [1: uart([late] + yesterday)], []), ("twice", [1: uart([late, late] + yesterday)], []),
            ("parts", [1: parts], []), ("lag 1 to 2", lagging(1...2), []), ("lag 1 to 5", lagging(1...5), []),
            ("1 and 3", lagging(1...1).merging(lagging(3...3)) { a, _ in a }, []),
            ("lag to the end", lagging(1...6), [day6]), ("lag, then two dates", lagging(1...6), [yesterday, slots]),
            ("lag, then a cut repeat", lagging(1...6), [slots, [late]]),
            ("late check, cut repeat", good, [slots, [late]]), ("late check, repeated", good, [slots, slots]),
        ]
        let here = today.iso + "T16:07:00", there = nov11.iso + "T08:05:00"
        for (name, scripts, checks) in ways {
            for (wall, phone, hint) in [(here, west, west), (here, west, nil), (here, west, east),
                                        (there, east, west), (there, east, nil), (there, east, east)] as [(String, Int, Int?)] {
                // Without a trusted date at all, a ring on another date goes by the phone's, as in 0.6.0.
                if !checks.isEmpty, wall == there { continue }
                let at = "\(name) \(wall) \(hint ?? 0)"
                let history = try RingHistory.inMemory(), fake = FakeRing(today: today)
                fake.script(.activity(daysAgo: 0), [])
                for (ago, replies) in scripts { fake.script(.activity(daysAgo: ago), replies) }
                for packets in checks { fake.script(.activity(daysAgo: 1), uart(packets)) }
                let result = await pull(fake, history, wall: wall, phone: phone, hint: hint).run(SyncOptions(setClock: true))
                XCTAssertEqual(result.outcome, .partial, at)
                XCTAssertNil(result.clockWrite, at)
                let raw = !checks.isEmpty && hint == east
                for step in ["live", "replay", "clean", "replay again"] {
                    if step == "clean" {
                        _ = await pull(FakeRing(today: today), history, wall: here, phone: west, hint: west).run()
                    } else if step != "live" { XCTAssertEqual(try history.reparse().errors, []) }
                    let got = try ChaosState.read(history.database)
                    XCTAssertFalse(got.samples.contains { $0.ts.prefix(10) > today.iso }, "\(at) \(step): nothing dated tomorrow")
                    XCTAssertFalse(got.nights.contains { "\($0)".contains(nov11.iso) }, "\(at) \(step)")
                    if raw, step == "live" || step == "replay" { continue }
                    XCTAssertEqual(got.samples.filter { $0.kind == "hr" }.count, 154, "\(at) \(step)")
                    XCTAssertEqual(got.samples.filter { $0.kind == "hrv" }.count, 336, "\(at) \(step)")
                }
            }
        }
    }

    /// The phone is in Paris at 02:35, the ring still on Chicago's evening before: that evening isn't whole, although the
    /// phone's date says it is over.
    func testAfterAFlightTheRingsOwnDateSaysWhichStepsAreWhole() async throws {
        let ringDay = SyncFixture.today, next = ringDay.adding(days: 1)!
        let fake = FakeRing(today: ringDay), history = try RingHistory.inMemory()
        _ = await pull(fake, history, wall: next.iso + "T02:35:00", phone: 3600, hint: -21_600)
            .run(SyncOptions(scope: .full, trigger: .manual))
        let whole = try history.wholeStepDays(from: ringDay.adding(days: -30)!, through: next)
        XCTAssertFalse(whole.contains(ringDay))
        XCTAssertEqual(whole, Set((1...6).map { ringDay.adding(days: -$0)! }))
    }

    /// The logged duration ends before the ring is let go, also in a sync that sets the clock and so lets go first.
    func testTheLoggedDurationLeavesOutLettingGoAfterAClockSet() async throws {
        let fake = FakeRing(today: SyncFixture.today), history = try RingHistory.inMemory()
        let clock = fake.clock, wall = SyncFixture.start
        let engine = SyncEngine(link: fake, history: history, buildMode: .owner, settingsWrites: false,
                                markerMode: { .owner }, wallNow: { wall }, clock: clock, timeouts: SyncFixture.timeouts,
                                onProgress: { if case .disconnecting = $0.stage { clock.advance(by: .seconds(60)) } })
        let result = await engine.run(SyncOptions(setClock: true, trigger: .manual))
        XCTAssertNotNil(result.clockWrite)
        let rows = try history.database.connection.query("SELECT notes FROM sync_runs")
        let notes = try XCTUnwrap(rows.last?[0].string)
        let telemetry = try XCTUnwrap(SyncRunTelemetry.decode(notesJSON: notes))
        XCTAssertEqual(.milliseconds(telemetry.durationMs), clock.elapsed - .seconds(60))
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
        try await checkClosingReplies(anotherRing: false)
        try await checkClosingReplies(anotherRing: true)
    }

    private func checkClosingReplies(anotherRing: Bool) async throws {
        let battery = FakeRing.Reply.uart(SyntheticRing.packet(RingCommandID.battery, [70, 0]))
        let rejection = FakeRing.Reply.uart(SyntheticRing.errorReply(RingCommandID.setTime))
        for closing in [[], [battery, rejection], [rejection, battery]] {
            // A fresh pin has no hint. Match its date so a clock write is eligible.
            let fake = FakeRing(today: anotherRing ? nov11 : SyncFixture.today)
            let before = RingClockMemory(day: "2026-11-09", offsetSeconds: west, anotherRing: anotherRing)
            let seen = ClockWriteLog(memory: before)
            let lost = CancelFlag()
            fake.script(.battery, [battery])
            fake.script(.battery, closing)
            fake.onWrite = { command in
                if command == .battery && fake.commands.contains(where: isSetTime) {
                    fake.letQueueFill(for: .milliseconds(100))
                }
            }
            let run = try RingHistory.inMemory()
            let result = await pull(fake, run, wall: "2026-11-11T01:00:00",
                                    phone: east, hint: before.ringOffsetSeconds, writes: seen, lost: lost)
                .run(SyncOptions(setClock: true, trigger: .manual))
            let notes = try XCTUnwrap(run.database.connection.scalar("SELECT notes FROM sync_runs")?.string)
            let telemetry = try XCTUnwrap(SyncRunTelemetry.decode(notesJSON: notes))
            XCTAssertEqual(telemetry.packets, result.steps.reduce(0) { $0 + $1.packets }, "closing replies: \(closing)")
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
                XCTAssertEqual(seen.memory.anotherRing, anotherRing)
            }
            let home = FakeRing(today: nov11), history = try RingHistory.inMemory()
            _ = await pull(home, history, wall: "2026-11-11T08:00:00", phone: west,
                           hint: lost.isSet ? nil : seen.memory.ringOffsetSeconds).run()
            try await checkWeek(home, history)
        }
    }

    func testLogCountsAQueuedClockRejectionWhenTheClosingReadIsCancelled() async throws {
        let fake = FakeRing(today: SyncFixture.today), history = try RingHistory.inMemory()
        let engine = pull(fake, history, wall: "2026-11-10T08:00:00", phone: west, hint: west)
        fake.script(.battery, [.uart(SyntheticRing.packet(RingCommandID.battery, [70, 0]))])
        fake.script(.battery, [.uart(SyntheticRing.errorReply(RingCommandID.setTime))])
        fake.onWrite = { command in
            if command == .battery && fake.commands.contains(where: isSetTime) {
                fake.letQueueFill(for: .milliseconds(100))
                engine.cancel()
            }
        }
        let result = await engine.run(SyncOptions(trigger: .manual))
        fake.onWrite = nil
        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertEqual(result.clockWrite?.outcome, .rejectedLate)
        XCTAssertEqual(fake.disconnectCount, 1)
        let notes = try XCTUnwrap(history.database.connection.scalar("SELECT notes FROM sync_runs")?.string)
        let telemetry = try XCTUnwrap(SyncRunTelemetry.decode(notesJSON: notes))
        XCTAssertEqual(telemetry.packets, result.steps.reduce(0) { $0 + $1.packets })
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
        // An unresolved conflict has no independent dated answer. A mixed
        // reply with clean neighbors is covered separately below.
        fake.emptyActivityDays = Set(1...6)
        var activity = SyntheticRing.activity(day: SyncFixture.today)
        activity[2] = SyntheticRing.activity(day: nov11)[2]
        // Both times: a mixed reply is asked for again before the clock.
        fake.script(.activity(daysAgo: 0), activity.map { .uart($0) })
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

    /// Just after midnight, yesterday's steps are the first date. Both reads are already on the new day.
    /// A revised night and updates to the open stress and oxygen slots must not create an earlier copy.
    func testRevisionsAfterMidnightDoNotAddAnEarlierDay() async throws {
        func answer(_ fake: FakeRing, revised: Bool) {
            var night = Array(SyntheticRing.sleepFrame(midnights: 1).dropFirst(BigDataFrame.headerLength))
            if revised {
                night[3] -= 3    // start three minutes earlier
                night[8] += 3    // extend the first stage
            }
            let oxygen: [UInt8] = [0, revised ? 93 : 95, 97] + Array(repeating: 0, count: 46)
            for (type, payload) in [(BigDataType.sleep, night), (.spo2, oxygen)] {
                let frame = SyntheticRing.frame(type: type.rawValue, payload: payload)
                fake.script(.v2(type), SyntheticRing.chunks(frame).map { .bigData($0) })
            }
            let stress: [[UInt8]] = [[0, 4], [1, 30, revised ? 35 : 33], [2], [3], [4], [0xFF]]
            fake.script(.stress, stress.map { .uart(SyntheticRing.packet(RingCommandID.stress, $0)) })
        }
        for hint in [west, nil] as [Int?] {
            let history = try RingHistory.inMemory()
            for later in [false, true] {
                let fake = FakeRing(today: nov11)
                fake.emptyActivityDays = [0]
                if !later { answer(fake, revised: false) }
                answer(fake, revised: true)
                let time = nov11.iso + (later ? "T00:31:00" : "T00:01:00")
                _ = await pull(fake, history, wall: time, phone: west, hint: hint).run()
                for command in [RingCommand.stress, .v2(.sleep), .v2(.spo2)] {
                    XCTAssertEqual(fake.commands.filter { $0 == command }.count, later ? 1 : 2)
                }
                for replay in [false, true] {
                    if replay { XCTAssertEqual(try history.reparse().errors, []) }
                    let saved = try ChaosState.read(history.database)
                    XCTAssertEqual(saved.nights.map(\.start), ["2026-11-09T22:57"])
                    XCTAssertEqual(saved.nights.map(\.end), ["2026-11-10T07:00"])
                    let readings = saved.samples.filter { $0.kind == "stress" || $0.kind == "spo2" }
                    XCTAssertEqual(readings.sorted(), [
                        .init(kind: "spo2", ts: nov11.iso + "T00:00", value: 95),
                        .init(kind: "stress", ts: nov11.iso + "T00:00", value: 35)
                    ])
                }
            }
        }
    }

    /// Midnight falls inside one reply, before or after its first packet. What the ring can't give again (today's stress,
    /// its oldest day) is still filed under its own day, once the same request after midnight shows which day that was.
    /// The same answer twice is only kept raw. Without a sure second answer, what came before midnight stays, as before.
    func testMidnightInsideAReplyKeepsWhatTheRingCannotGiveAgain() async throws {
        let truth = try await ChaosWorld.referenceState(), later = WallSecond(iso: nov11.iso + "T00:30:00")!, zone = west
        // One night and one SpO2 day, also six days back. After midnight that one is gone.
        let night = Array(SyntheticRing.sleepFrame()[8...]), hours = [UInt8](repeating: 95, count: 47) + [96]
        func v2(_ type: BigDataType, _ payload: [UInt8]) -> [FakeRing.Reply] {
            SyntheticRing.chunks(SyntheticRing.frame(type: type.rawValue, payload: payload)).map { .bigData($0) }
        }
        let sleep = [v2(.sleep, [2, 6] + night + [0] + night), v2(.sleep, [1, 1] + night)]
        let spo2 = [v2(.spo2, [6] + hours + [0] + hours), v2(.spo2, [1] + hours)]
        let day6 = ChaosWorld.healthy(.hrv(daysAgo: 6))
        let nothing: [FakeRing.Reply] = [.uart(SyntheticRing.packet(RingCommandID.hrv, [0xFF]))]
        let zeros = day6.enumerated().map { i, reply -> FakeRing.Reply in
            i == 0 || i == day6.count - 1 ? reply : .uart(SyntheticRing.packet(RingCommandID.hrv, [UInt8(i)]))
        }
        // Readings only at 00:00 and 00:30.
        let earlyBytes: [[UInt8]] = [[0, 5], [1, 30, 29, 33], [2], [3], [4], [0xFF]]
        let early = earlyBytes.map { FakeRing.Reply.uart(SyntheticRing.packet(RingCommandID.stress, $0)) }
        // Worn two days ago, not since.
        func temperatures(_ oldest: [UInt8]) -> [FakeRing.Reply] {
            let empty = [UInt8](repeating: 0, count: 48)
            return [(UInt8(2), oldest), (1, empty), (0, empty)].map { ago, values in
                .bigData(SyntheticRing.frame(type: BigDataType.temperature.rawValue, payload: [ago, 0x1E] + values))
            }
        }
        let warm: [UInt8] = (0..<48).map { UInt8(130 + $0 % 20) }
        let worn = temperatures(warm), unworn = temperatures([UInt8](repeating: 0, count: 48))
        enum Keeps { case all, none, beforeMidnight }
        struct Case {
            var name: String, command: RingCommand, replies: [[FakeRing.Reply]] = [], keeps = Keeps.all
            var others: [(RingCommand, [FakeRing.Reply])] = [], noStepsOnDay5 = false, lastCheckFails = false
        }
        let hrv6 = RingCommand.hrv(daysAgo: 6), hrv5 = RingCommand.hrv(daysAgo: 5)
        let cases = [
            Case(name: "stress", command: .stress), Case(name: "hrv", command: hrv6), Case(name: "temp", command: .v2(.temperature)),
            Case(name: "sleep", command: .v2(.sleep), replies: sleep), Case(name: "spo2", command: .v2(.spo2), replies: spo2),
            Case(name: "stress", command: .stress, replies: [early]),
            Case(name: "temp", command: .v2(.temperature), replies: [worn, unworn]),
            // The next day has no HRV, or no steps to show the date.
            Case(name: "hrv", command: hrv6, replies: [day6, nothing], others: [(hrv5, nothing)]),
            Case(name: "hrv", command: hrv6, replies: [day6, zeros], others: [(hrv5, zeros)]),
            Case(name: "hrv", command: hrv6, noStepsOnDay5: true),
            // The same readings twice: the first reply was already the new day's.
            Case(name: "hrv", command: hrv6, replies: [day6, day6], keeps: .none),
            Case(name: "spo2", command: .v2(.spo2), replies: [spo2[0], spo2[0]], keeps: .none),
            Case(name: "sleep", command: .v2(.sleep), replies: [sleep[0], sleep[0]], keeps: .none),
            // Nothing the second time, a "no data" that can't be right, an unfinished HRV request, or no last date.
            Case(name: "hrv", command: hrv6, replies: [day6, []], keeps: .beforeMidnight),
            Case(name: "hrv", command: hrv6, replies: [day6, nothing], keeps: .beforeMidnight),
            Case(name: "hrv", command: hrv6, keeps: .beforeMidnight, others: [(.hrv(daysAgo: 2), [])]),
            Case(name: "hrv", command: hrv6, keeps: .beforeMidnight, lastCheckFails: true),
            Case(name: "stress", command: .stress, keeps: .beforeMidnight, lastCheckFails: true),
        ]
        for (number, test) in cases.enumerated() {
            let name = test.name, command = test.command, kept = test.keeps == .all
            for (after, hint) in [(10, west), (name == "sleep" ? 30 : 50, west), (10, nil), (name == "sleep" ? 30 : 50, nil)] as [(Int, Int?)] {
                let at = "\(number) \(name) \(after) \(hint ?? 0)"
                let fake = FakeRing(today: SyncFixture.today), history = try RingHistory.inMemory()
                let clock = fake.clock, sent = ElapsedBox(), rolled = CancelFlag()
                for replies in test.replies { fake.script(command, replies) }
                for (other, replies) in test.others { fake.script(other, replies) }
                if test.noStepsOnDay5 { fake.emptyActivityDays = [5] }
                let wall: @Sendable () -> WallSecond = {
                    let passed = sent.value.map { clock.elapsed >= $0 + .milliseconds(after) } ?? false
                    return WallSecond(secondsSince1970: SyncFixture.day(-1).timegm - (passed ? 0 : 1))!
                }
                let result = await SyncEngine(link: fake, history: history, buildMode: .owner, markerMode: { .owner }, wallNow: wall,
                                              ringClock: RingClockZone(ringOffsetSeconds: hint, phoneNow: {
                                                  PhoneTime(wall: wall(), offsetSeconds: zone)
                                              }), clock: clock, timeouts: SyncFixture.timeouts, onProgress: { progress in
                    if progress.stage == .request(command) {
                        if sent.value != nil, test.lastCheckFails { for ago in 0...6 { fake.script(.activity(daysAgo: ago), []) } }
                        sent.set(clock.elapsed)
                    }
                    if !rolled.isSet, wall().secondsSince1970 >= SyncFixture.day(-1).timegm {
                        rolled.set()
                        fake.passMidnight()
                        if test.noStepsOnDay5 { fake.emptyActivityDays = [6] }
                    }
                }).run(SyncOptions(setClock: true))
                XCTAssertEqual(result.outcome, .partial, at)
                XCTAssertNil(result.clockWrite, at)
                XCTAssertEqual(fake.commands.filter { $0 == command }.count, 2, at)
                for step in ["live", "replay", "next sync", "replay again"] {
                    if step == "next sync" {
                        let next = FakeRing(today: SyncFixture.today)
                        next.passMidnight()
                        if name == "sleep" || name == "spo2" { next.script(command, test.replies[1]) }
                        _ = await pull(next, history, wall: later.iso, phone: west, hint: hint).run()
                    } else if step != "live" { XCTAssertEqual(try history.reparse().errors, []) }
                    let got = try ChaosState.read(history.database), oldest = SyncFixture.day(6).iso
                    switch name {
                    case "sleep": XCTAssertEqual(got.nights.contains { $0.end.hasPrefix(oldest) }, kept, "\(at) \(step)")
                    case "spo2":
                        XCTAssertEqual(got.samples.filter { $0.kind == name && $0.ts.hasPrefix(oldest) }.count, kept ? 24 : 0, "\(at) \(step)")
                    default:
                        let day = command == .stress ? SyncFixture.today.iso : name == "temp" ? SyncFixture.day(2).iso : oldest
                        var expected = truth.samples.filter { $0.kind == name && $0.ts.hasPrefix(day) }
                        XCTAssertEqual(expected.count, 48)
                        if name == "stress", !test.replies.isEmpty {
                            expected = [.init(kind: name, ts: day + "T00:00", value: 29), .init(kind: name, ts: day + "T00:30", value: 33)]
                        } else if name == "temp", !test.replies.isEmpty {
                            expected = Set(warm.enumerated().map { slot, value in
                                let time = String(format: "T%02d:%02d", slot / 2, slot % 2 * 30)
                                return ChaosState.Sample(kind: name, ts: day + time, value: Double(value) / 10 + 20)
                            })
                        }
                        let saved = got.samples.filter { $0.kind == name && $0.ts.hasPrefix(day) }
                        if test.keeps == .beforeMidnight {
                            XCTAssertEqual(saved.count, after == 50 ? 12 : 0, "\(at) \(step)")
                            XCTAssertTrue(saved.isSubset(of: expected), "\(at) \(step)")
                        } else { XCTAssertEqual(saved, kept ? expected : [], "\(at) \(step)") }
                        if kept, test.replies.isEmpty, name != "temp" { XCTAssertTrue(got.samples.filter { $0.kind == name }.isSubset(of: truth.samples), "\(at) \(step)") }
                    }
                }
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
            .stress, .v2(.temperature), .activity(daysAgo: 1), .hrLog(day: SyncFixture.today)])
        XCTAssertEqual(result.rows["hr"], 22)
        XCTAssertEqual(result.clockWrite?.outcome, .sent, "the clock goes forward")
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

extension TravelTests {
    /// These values disagree under a one-day move even when the row counts match.
    private func liveAndReplay(_ history: RingHistory, check: (ChaosState) throws -> Void) throws {
        try check(ChaosState.read(history.database))
        XCTAssertEqual(try history.reparse().errors, [])
        try check(ChaosState.read(history.database))
    }

    func testSlowRingPassesItsOwnMidnightAfterActivity() async throws {
        let original = try await ChaosWorld.referenceState()
        let rolled = try RingHistory.inMemory()
        _ = try rolled.record(.big("temp"), packets: SyntheticRing.temperatureFrames(midnights: 1),
                              at: WallMinute(iso: "2026-11-11T00:01")!)
        let temperatures = try ChaosState.read(rolled.database).samples
        for (scope, ago) in [(SyncScope.todayOnly, 0), (.full, 0), (.full, 6)] {
            let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
            let once = CancelFlag()
            fake.onWrite = { command in
                if command == .activity(daysAgo: ago), !once.isSet {
                    once.set()
                    fake.passMidnight()
                }
            }
            let progress = ChaosProgress(history: history), options = SyncOptions(scope: scope)
            let result = await pull(fake, history, wall: "2026-11-11T00:00:05", phone: west, hint: west,
                                    progress: progress).run(options)
            progress.check(result: result, options: options, context: "slow ring after activity \(ago)")
            XCTAssertEqual(fake.commands.filter { $0 == .hrv(daysAgo: ago) }.count, 2)
            XCTAssertEqual(fake.commands.filter { $0 == .v2(.temperature) }.count, ago == 0 ? 2 : 1)
            fake.onWrite = nil
            XCTAssertTrue(once.isSet)
            XCTAssertEqual(result.outcome, .partial)
            XCTAssertNil(result.clockWrite)
            try liveAndReplay(history) { got in
                let want = ago == 0 ? temperatures : original.samples.filter { $0.kind == "temp" }
                XCTAssertTrue(got.samples.filter { $0.kind == "temp" } == want, "temperature \(scope), after \(ago)")
                XCTAssertTrue(got.samples.filter { $0.kind == "hrv" }.isSubset(of: original.samples))
                XCTAssertEqual(got.past, [])
                if scope == .full {
                    XCTAssertEqual(got.nights, original.nights)
                    XCTAssertTrue(got.samples.filter { $0.kind == "spo2" } == original.samples.filter { $0.kind == "spo2" })
                    let day5 = original.samples.filter { $0.kind == "hrv" && $0.ts.hasPrefix("2026-11-05") }
                    XCTAssertEqual(day5.count, 48)
                    XCTAssertTrue(day5.isSubset(of: got.samples))
                }
            }
        }
    }

    func testNoInventedMidnightAtQuarterHour() async throws {
        for (wall, phone, hint) in [("2026-11-11T08:14:55", east, nil as Int?),
                                    ("2026-11-11T01:14:55", east, east),
                                    ("2026-11-11T00:00:05", west, west)] {
            let fake = FakeRing(today: SyncFixture.today), history = try RingHistory.inMemory()
            fake.onWrite = { command in
                if command == .hrLog(day: SyncFixture.day(6)) { fake.letQueueFill(for: .seconds(5)) }
            }
            let result = await pull(fake, history, wall: wall, phone: phone, hint: hint).run()
            fake.onWrite = nil
            XCTAssertGreaterThan(result.duration, .seconds(5))
            XCTAssertEqual(result.outcome, .complete, wall)
            XCTAssertEqual(result.clockWrite?.outcome, hint == nil ? .sent : nil, "forward, with no saved zone: \(wall)")
            try await checkWeek(fake, history)
        }
    }

    func testLateActivityDoesNotMoveHRVOrTheHeartWeek() async throws {
        let expected = try await ChaosWorld.referenceState()
        for ago in [2, 6] {
            let fake = FakeRing(today: SyncFixture.today), history = try RingHistory.inMemory()
            fake.script(.activity(daysAgo: ago), SyntheticRing.activity(day: SyncFixture.day(ago - 1)).map { .uart($0) })
            let result = await pull(fake, history, wall: "2026-11-10T08:00:00", phone: west, hint: west).run()
            XCTAssertEqual(result.outcome, .complete)
            XCTAssertEqual(fake.commands.compactMap { if case .hrLog(let day) = $0 { return day }; return nil },
                           (0...6).map { SyncFixture.day($0) })
            try liveAndReplay(history) { got in
                let kinds = ["hrv", "hr", "stress", "temp", "spo2"]
                XCTAssertTrue(got.samples.filter { kinds.contains($0.kind) } == expected.samples.filter { kinds.contains($0.kind) })
                XCTAssertEqual(got.nights, expected.nights)
                XCTAssertTrue(got.past.isEmpty)
            }
        }
    }

    func testMixedSlotInOneReplyDoesNotBlockAnotherDaysEvidence() async throws {
        let expected = try await ChaosWorld.referenceState()
        for ago in [0, 6] {
            let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
            var mixed = SyntheticRing.activity(day: SyncFixture.day(ago))
            mixed[2] = SyntheticRing.activity(day: SyncFixture.day(ago - 1))[2]
            fake.script(.activity(daysAgo: ago), mixed.map { .uart($0) })
            let result = await pull(fake, history, wall: "2026-11-10T17:05:00", phone: west, hint: west).run()
            XCTAssertEqual(result.outcome, .complete)
            XCTAssertEqual(result.clockWrite?.outcome, .sent)
            try liveAndReplay(history) { got in
                XCTAssertTrue(got.samples.filter { $0.kind == "hrv" } == expected.samples.filter { $0.kind == "hrv" })
            }
        }
    }

    /// A stale reply cannot establish the ring date. Its 30-day cutoff still uses the saved offset.
    func testStaleActivityUsesRingMinuteEvenWhenItCannotSupplyADate() async throws {
        for (shift, badSlot) in [(-3600, false), (3600, false), (-3600, true), (3600, true)] {
            let fake = FakeRing(today: SyncFixture.today), history = try RingHistory.inMemory()
            var packets = SyntheticRing.activity(day: SyncFixture.day(30), slots: badSlot ? 3 : 2)
            // A second bad date must not change the cutoff for the neighbouring slots.
            if badSlot {
                let future = try XCTUnwrap(RingDay(iso: "2099-01-01"))
                packets[3] = SyntheticRing.activity(day: future, slots: 3)[3]
            }
            fake.script(.activity(daysAgo: 0), packets.map { .uart($0) })
            // Ring 07:30. The 07:00 slot is stale, the 07:15 slot ends exactly on the limit.
            let wall = shift < 0 ? "2026-11-10T08:30:00" : "2026-11-10T06:30:00"
            let result = await pull(fake, history, wall: wall, phone: west, hint: west + shift)
                .run(.stepsOnly(yesterday: false))
            XCTAssertEqual(result.outcome, .complete)
            XCTAssertEqual(fake.commands, [.activity(daysAgo: 0)])
            for replay in [false, true] {
                if replay { XCTAssertEqual(try history.reparse().errors, []) }
                let db = history.database.connection
                XCTAssertEqual(try db.query("SELECT ts FROM samples WHERE kind='steps'"), [[.text("2026-10-11T07:15")]])
                XCTAssertEqual(try db.query("SELECT ts FROM past_samples WHERE kind='steps'"), [[.text("2026-10-11T07:00")]])
            }
        }
    }

    func testDateLineStepsBeyondThePhoneCutoffCanSupplyTheOnlyDate() async throws {
        for hint in [nil, -11 * 3600] as [Int?] {
            let fake = FakeRing(today: nov11), history = try RingHistory.inMemory()
            fake.emptyActivityDays = Set(1...6)
            let date = try XCTUnwrap(nov11.bcdBytes)
            let slot = SyntheticRing.packet(RingCommandID.activity, date + [35, 0, 1, 0x10, 0, 0x20, 0, 0x30, 0])
            fake.script(.activity(daysAgo: 0), [.uart(SyntheticRing.packet(RingCommandID.activity, [0xF0, 1, 1])), .uart(slot)])
            let result = await pull(fake, history, wall: "2026-11-10T08:00:00", phone: -11 * 3600, hint: hint).run()
            XCTAssertEqual(result.outcome, .complete)
            XCTAssertTrue(fake.commands.contains(.hrLog(day: nov11)))
            try liveAndReplay(history) { state in
                XCTAssertTrue(state.samples.contains { $0.kind == "steps" && $0.ts == "2026-11-11T08:45" && $0.value == 32 })
                XCTAssertEqual(state.samples.filter { $0.kind == "hrv" && $0.ts.hasPrefix("2026-11-11") }.count, 48)
            }
        }
    }

    func testEmptyTodayThenFirstEvidenceAcrossProjectedMidnight() async throws {
        let fake = FakeRing(today: nov11), history = try RingHistory.inMemory()
        fake.emptyActivityDays = [0]
        fake.onWrite = { command in
            if command == .v2(.temperature) { fake.letQueueFill(for: .seconds(8)) }
        }
        let result = await pull(fake, history, wall: "2026-11-10T22:59:55", phone: west, hint: west + 3600).run()
        fake.onWrite = nil
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertNil(result.clockWrite)
        let correct = try RingHistory.inMemory()
        _ = await pull(FakeRing(today: nov11), correct, wall: "2026-11-11T08:00:00", phone: west, hint: west).run()
        let truth = try ChaosState.read(correct.database)
        try liveAndReplay(history) { state in
            XCTAssertTrue(state.samples == truth.samples.filter {
                !["steps", "calories", "distance"].contains($0.kind) || !$0.ts.hasPrefix("2026-11-11")
            })
            XCTAssertEqual(state.nights, truth.nights)
            XCTAssertTrue(state.past.isEmpty)
            XCTAssertTrue(state.pastNights.isEmpty)
        }
    }

    func testAckWithFailedOrOmittedClosingReadAndSilenceWithoutABattery() async throws {
        for (ack, read) in [(true, true), (true, false), (false, false)] {
            let fake = FakeRing(today: SyncFixture.today), history = try RingHistory.inMemory()
            let writes = ClockWriteLog()
            if ack { fake.script(where: isSetTime, [.uart(SyntheticRing.packet(RingCommandID.setTime, []))]) }
            if read {
                fake.script(.battery, [.uart(SyntheticRing.packet(RingCommandID.battery, [70, 0]))])
                fake.script(.battery, [])
            }
            let result = await pull(fake, history, wall: "2026-11-10T08:00:00", phone: west, hint: west, writes: writes)
                .run(SyncOptions(readBattery: read))
            let final = try XCTUnwrap(result.clockWrite)
            XCTAssertEqual(writes.all.last, final)
            XCTAssertEqual(writes.memory.log.count, 1)
            XCTAssertTrue(final.kept.took)
            XCTAssertEqual(final.kept.sure, ack && !read)
            XCTAssertEqual(writes.memory.ringOffsetSeconds, ack && !read ? west : nil)
            XCTAssertEqual(final.ringOffsetSeconds, writes.memory.ringOffsetSeconds)
            XCTAssertEqual(fake.commands.filter { $0 == .battery }.count, read ? 2 : 0)
        }
    }

    func testWriteThrowsAfterSendingDoesNotReusePreviousZone() async throws {
        for cancel in [false, true] {
            let link = ThrowingClockLink(cancel: cancel), writes = ClockWriteLog()
            let wall = SyncFixture.start
            let engine = SyncEngine(link: link, history: try RingHistory.inMemory(), buildMode: .owner,
                                    markerMode: { .owner }, wallNow: { wall },
                                    ringClock: RingClockZone(ringOffsetSeconds: west, phoneNow: {
                                        PhoneTime(wall: wall, offsetSeconds: -5 * 3600)
                                    }), clock: link.fake.clock, timeouts: SyncFixture.timeouts,
                                    onClockWrite: { writes.add($0) })
            for run in 0...1 {
                let result = await engine.run()
                XCTAssertEqual(result.clockWrite?.outcome, .unconfirmed)
                XCTAssertEqual(result.clockWrite?.previousOffsetSeconds, run == 0 ? west : nil)
                XCTAssertEqual(writes.all.suffix(2).map(\.outcome), [.sending, .unconfirmed])
                XCTAssertEqual(writes.all.last, result.clockWrite)
                XCTAssertTrue(writes.memory.zoneOpen)
                XCTAssertTrue(writes.memory.log.isEmpty)
            }
        }
    }
}

private final class ThrowingClockLink: RingLink, Sendable {
    let fake = FakeRing(today: SyncFixture.today)
    let cancel: Bool
    init(cancel: Bool) { self.cancel = cancel }
    func connect(timeout: Duration) async throws { try await fake.connect(timeout: timeout) }
    func discover(timeout: Duration) async throws { try await fake.discover(timeout: timeout) }
    func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        let sent = try await fake.write(request, onlyIf: check)
        if sent, isSetTime(request.command) {
            if cancel { throw CancellationError() }
            throw RingLinkError.writeFailed("synthetic failure")
        }
        return sent
    }
    func nextEvent(timeout: Duration) async throws -> RingLinkEvent? { try await fake.nextEvent(timeout: timeout) }
    func disconnect() async { await fake.disconnect() }
    func checkSystemHold() async -> Bool { false }
}

extension TravelTests {
    func testLateActivityEvenWhenMidnightIsPossibleWithoutAHint() async throws {
        for ago in [2, 6] {
            let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
            fake.script(.activity(daysAgo: ago), SyntheticRing.activity(day: SyncFixture.day(ago - 1)).map { .uart($0) })
            let result = await pull(fake, history, wall: "2026-11-11T01:00:05", phone: east, hint: nil).run()
            XCTAssertEqual(result.outcome, .complete)
            XCTAssertEqual(result.clockWrite?.outcome, .sent, "the clock goes forward")
            try await checkWeek(fake, history)
        }
    }

    func testRepeatedImpossibleActivityDateStillCannotShiftHRV() async throws {
        let expected = try await ChaosWorld.referenceState().samples.filter { $0.kind == "hrv" }
        let late = SyntheticRing.activity(day: SyncFixture.day(5)).map { FakeRing.Reply.uart($0) }
        for repeatReply in [late, []] {
            let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
            fake.script(.activity(daysAgo: 6), late)
            fake.script(.activity(daysAgo: 6), repeatReply)
            let result = await pull(fake, history, wall: "2026-11-10T08:00:00", phone: west, hint: west).run()
            XCTAssertEqual(result.outcome, .partial)
            XCTAssertNil(result.clockWrite)
            try liveAndReplay(history) { state in
                XCTAssertTrue(state.samples.filter { $0.kind == "hrv" } == expected)
                XCTAssertTrue(state.past.isEmpty)
            }
        }
    }

    func testCancelAfterAckKeepsLogAndLeavesZoneOpen() async throws {
        let fake = FakeRing(today: SyncFixture.today), writes = ClockWriteLog()
        fake.script(where: isSetTime, [.uart(SyntheticRing.packet(RingCommandID.setTime, []))])
        let engine = pull(fake, try RingHistory.inMemory(), wall: "2026-11-10T08:00:00",
                          phone: west, hint: west, writes: writes)
        fake.onWrite = { command in
            if command == .battery && fake.commands.contains(where: isSetTime) {
                XCTAssertTrue(writes.memory.zoneOpen)
                engine.cancel()
            }
        }
        let result = await engine.run()
        fake.onWrite = nil
        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertEqual(result.clockWrite, writes.all.last)
        XCTAssertEqual(result.clockWrite?.outcome, .acknowledgedOpen)
        XCTAssertNil(result.clockWrite?.ringOffsetSeconds)
        XCTAssertTrue(writes.memory.zoneOpen)
        XCTAssertEqual(writes.memory.log.count, 1)
    }

    func testUnconfirmedTailStaysRawEvenOnReplay() async throws {
        let history = try RingHistory.inMemory(), fake = FakeRing(today: SyncFixture.today)
        fake.script(.activity(daysAgo: 6), SyntheticRing.activity(day: SyncFixture.day(6)).map { .uart($0) })
        fake.script(.activity(daysAgo: 6), [])
        let result = await pull(fake, history, wall: "2026-11-11T08:14:55", phone: east, hint: nil).run()
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertNil(result.clockWrite)
        XCTAssertEqual(fake.commands.filter { $0 == .activity(daysAgo: 6) }.count, 2)
        XCTAssertTrue(try history.database.rawPackets().contains { $0.label.hasPrefix("held:hrv:") })
        let reference = try await ChaosWorld.referenceState()
        try liveAndReplay(history) { state in
            XCTAssertTrue(state.samples == reference.samples.filter {
                $0.kind != "hrv" || !$0.ts.hasPrefix("2026-11-04")
            })
            XCTAssertEqual(state.nights, reference.nights)
        }
    }

    func testKillBeforeFirstDatedActivityLeavesOnlyHeldRelativeData() async throws {
        let world = try ChaosWorld(round: 9690), copy = KillBox()
        defer { copy.remove(); world.removeFiles() }
        let path = world.path, dir = world.dir
        world.fake.emptyActivityDays = [0]
        world.fake.onWrite = { command in
            if command == .activity(daysAgo: 1) { copy.copy(dbPath: path, into: dir) }
        }
        let result = await world.engine().run()
        XCTAssertEqual(result.outcome, .complete)
        let snapshot = try RingHistory(path: XCTUnwrap(copy.path))
        let raw = try snapshot.database.rawPackets()
        for prefix in ["held:hrv:", "held:stress:", "held:big:temp", "held:big:sleep", "held:big:spo2"] {
            XCTAssertTrue(raw.contains { $0.label.hasPrefix(prefix) })
        }
        try liveAndReplay(snapshot) { state in
            XCTAssertFalse(state.samples.isEmpty)
            XCTAssertTrue(state.samples.allSatisfy { $0.kind == "hr" })
            XCTAssertTrue(state.nights.isEmpty)
        }
        try await checkWeek(world.fake, world.history, empty: [0])
    }
}
