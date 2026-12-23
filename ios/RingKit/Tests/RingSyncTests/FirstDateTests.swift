// Issue 206. A first dated reply may be on the far side of the ring's midnight.
import Foundation
import XCTest
import RingKit
@testable import RingSync

final class FirstDateTests: XCTestCase {
    private let temperature = RingCommand.v2(.temperature)

    /// FakeRing answers from the day at the write. The phone and the saved
    /// offset can both disagree with that clock. No device or real history.
    private func pull(_ start: String, phone: Int, hint: Int?, ring: Int, drift: Int64,
                      gap: Duration = .milliseconds(20), empty: Set<Int> = [], scope: SyncScope = .full,
                      configure: (FakeRing) -> Void = { _ in }) async throws -> (SyncResult, RingHistory, FakeRing) {
        let history = try RingHistory.inMemory()
        let base = try XCTUnwrap(WallSecond(iso: start))
        let first = try XCTUnwrap(WallSecond(secondsSince1970: base.secondsSince1970 + Int64(ring - phone) + drift))
        let next = try XCTUnwrap(first.minute.ringDay.adding(days: 1))
        let fake = FakeRing(today: first.minute.ringDay, gap: gap)
        let clock = fake.clock, advanced = CancelFlag()
        fake.emptyActivityDays = empty
        configure(fake)
        let now: @Sendable () -> WallSecond = {
            WallSecond(secondsSince1970: base.secondsSince1970 + clock.elapsed.components.seconds)!
        }
        let engine = SyncEngine(link: fake, history: history, buildMode: .owner, markerMode: { .owner },
                                wallNow: now, ringClock: RingClockZone(ringOffsetSeconds: hint, phoneNow: {
                                    PhoneTime(wall: now(), offsetSeconds: phone)
                                }), clock: clock, timeouts: SyncFixture.timeouts, onProgress: { _ in
            let actual = now().secondsSince1970 + Int64(ring - phone) + drift
            if !advanced.isSet, actual >= next.timegm {
                advanced.set()
                fake.passMidnight()
            }
        })
        let result = await engine.run(SyncOptions(scope: scope, setClock: true, trigger: .manual))
        let notes = try XCTUnwrap(history.database.connection.scalar("SELECT notes FROM sync_runs")?.string)
        let telemetry = try XCTUnwrap(SyncRunTelemetry.decode(notesJSON: notes))
        XCTAssertEqual(telemetry.packets, result.steps.reduce(0) { $0 + $1.packets })
        fake.onWrite = nil
        return (result, history, fake)
    }

    private func checkDates(_ history: RingHistory, keepBefore: Bool,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let original = try await ChaosWorld.referenceState()
        let rolled = try RingHistory.inMemory()
        _ = try rolled.record(.big("temp"), packets: SyntheticRing.temperatureFrames(midnights: 1),
                              at: WallMinute(iso: "2026-11-11T00:01")!)
        let newWindow = try ChaosState.read(rolled.database).samples
        let valid = original.samples.union(newWindow)
        let required = original.samples.filter {
            $0.kind == "spo2" || (keepBefore && ["stress", "temp"].contains($0.kind))
        }
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let got = try ChaosState.read(history.database)
            let relative = got.samples.filter { ["hrv", "stress", "temp", "spo2"].contains($0.kind) }
            XCTAssertTrue(relative.isSubset(of: valid), "\(relative.subtracting(valid).count) misplaced, replay \(replay)",
                          file: file, line: line)
            XCTAssertTrue(required.isSubset(of: relative), "\(required.subtracting(relative).count) missing, replay \(replay)",
                          file: file, line: line)
            XCTAssertTrue(newWindow.isSubset(of: relative), "missing recovery window", file: file, line: line)
            XCTAssertEqual(got.nights, original.nights, file: file, line: line)
            XCTAssertTrue(got.past.isEmpty && got.pastNights.isEmpty, "no overwritten dates", file: file, line: line)
        }
    }

    func testFirstDateAfterTimeoutDoesNotMoveEarlierReplies() async throws {
        for zone in [-18000, 19800] {
            let (result, history, fake) = try await pull("2026-11-10T23:59:53", phone: zone, hint: zone,
                                                         ring: zone, drift: 3, empty: [0]) {
                $0.script(.activity(daysAgo: 1), [])
            }
            XCTAssertTrue(result.steps.contains { $0.command == .activity(daysAgo: 1) && $0.status == .timedOut })
            XCTAssertEqual(result.outcome, .partial)
            XCTAssertFalse(fake.commands.contains(where: isSetTime))
            for cmd in [RingCommand.hrv(daysAgo: 0), .stress, .v2(.sleep), .v2(.spo2), temperature] {
                XCTAssertEqual(fake.commands.filter { $0 == cmd }.count, 2, "\(cmd)")
            }
            try await checkDates(history, keepBefore: true)
        }
    }

    func testFirstDateWithOnlyEmptyRepliesBeforeItStillMakesRecoveryPartial() async throws {
        let (result, history, fake) = try await pull("2026-11-10T23:59:56", phone: -18000, hint: -18000,
                                                     ring: -18000, drift: 3, empty: [0, 1]) { fake in
            fake.onWrite = { [unowned fake] cmd in
                if cmd == .hrLog(day: SyncFixture.day(1)) { fake.letQueueFill(for: .seconds(2)) }
            }
        }
        XCTAssertEqual(result.steps.filter { $0.command == .activity(daysAgo: 2) }.first?.status, .complete)
        XCTAssertEqual(fake.commands.filter { $0 == temperature }.count, 2)
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(result.failure, .ringDateChanged)
        XCTAssertFalse(fake.commands.contains(where: isSetTime))
        try await checkDates(history, keepBefore: true)
    }

    func testFailedThirdZoneCheckKeepsLastDayRaw() async throws {
        for failure in [[], SyntheticRing.activity(day: nil).map { FakeRing.Reply.uart($0) }] {
            // Neither the UTC+14 phone nor the UTC-6 hint is near midnight.
            // The ring in UTC-5 is 3 seconds slow and catches up to the phone.
            let last = RingCommand.activity(daysAgo: 6)
            let (result, history, fake) = try await pull("2026-11-11T19:00:01", phone: 50400, hint: -21600,
                                                         ring: -18000, drift: -3) {
                $0.script(last, ChaosWorld.healthy(last))
                $0.script(last, failure)
            }
            XCTAssertEqual(fake.commands.filter { $0 == last }.count, 2)
            XCTAssertEqual(result.outcome, .partial)
            XCTAssertFalse(fake.commands.contains(where: isSetTime))
            let expected = try await ChaosWorld.referenceState().samples.filter {
                $0.kind == "hrv" && !$0.ts.hasPrefix(SyncFixture.day(6).iso)
            }
            for replay in [false, true] {
                if replay { XCTAssertEqual(try history.reparse().errors, []) }
                let actual = try ChaosState.read(history.database)
                XCTAssertTrue(actual.samples.filter { $0.kind == "hrv" } == expected)
                XCTAssertTrue(actual.past.isEmpty)
            }
        }
    }

    func testFirstDateCanBeAheadInAnotherZoneEvenIfItMatchesTheHint() async throws {
        // A first date in UTC+2 fits neither clock's midnight. The stale
        // UTC+14 hint already reads Nov 11. The phone is still on Nov 10.
        let (result, history, fake) = try await pull("2026-11-10T13:59:59", phone: -28800, hint: 50400,
                                                     ring: 7200, drift: -5, empty: [0, 1]) {
            $0.script(.activity(daysAgo: 1), [])
        }
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertFalse(fake.commands.contains(where: isSetTime))
        try await checkDates(history, keepBefore: true)
    }

    func testUndatedHRVDoesNotClaimTheDayOfAnotherWaitingRequest() async throws {
        // HRV(2) and HRV(3) straddle phone midnight. They claim the
        // same phone day but distinct days under the saved offset.
        let (result, history, fake) = try await pull("2026-11-10T23:59:44", phone: 19800, hint: 16200,
                                                     ring: 23400, drift: -10, gap: .milliseconds(200),
                                                     empty: Set(0...6)) {
            $0.script(.activity(daysAgo: 0), [])
        }
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertFalse(fake.commands.contains(where: isSetTime))
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let data = try ChaosState.read(history.database)
            XCTAssertFalse(data.samples.contains { $0.kind == "hrv" && $0.ts.hasPrefix("2026-11-08") })
            XCTAssertTrue(data.past.isEmpty)
        }
    }

    func testTemperatureOverlapRequiresTwoDistinctCompleteVerifiedDays() throws {
        let wall = try XCTUnwrap(WallSecond(iso: "2026-11-10T23:59:58"))
        let time = PhoneTime(wall: wall, offsetSeconds: 0)
        func reply(_ packets: [[UInt8]]) -> TimedReply {
            TimedReply(command: temperature, sent: time, packets: packets,
                       times: Array(repeating: time, count: packets.count), step: 1)
        }
        let old = SyntheticRing.temperatureFrames(midnights: 0)
        let new = SyntheticRing.temperatureFrames(midnights: 1)
        let before = reply(old)
        XCTAssertTrue(before.rolledForward(to: reply(new.flatMap { SyntheticRing.chunks($0) })))
        XCTAssertFalse(before.rolledForward(to: before))
        XCTAssertFalse(before.rolledForward(to: reply(Array(new.dropLast()))))
        XCTAssertFalse(before.rolledForward(to: reply([new[0], new[1], new[1]])))
        XCTAssertFalse(before.rolledForward(to: reply([new[0], SyntheticRing.corrupted(new[1]), new[2]])))
        XCTAssertFalse(before.rolledForward(to: reply([new[0], old[1], new[2]])))
        XCTAssertFalse(before.rolledForward(to: reply(new + [[BigDataFrame.marker, 0x25]])))
        let flat = (0...2).reversed().map { day in
            SyntheticRing.frame(type: BigDataType.temperature.rawValue, payload:
                [UInt8(day), 30] + Array(repeating: UInt8(120 + day), count: 48))
        }
        XCTAssertFalse(reply(flat).rolledForward(to: reply(flat)))
    }

    func testSlowRingDoesNotOverwriteYesterdayAfterProjectedMidnight() async throws {
        // UTC+5:45 reaches midnight a second before the ring. The first
        // HRV(1) still counts from Nov 10 and must not overwrite HRV(0).
        let (result, history, fake) = try await pull("2026-11-10T10:14:52", phone: -28800, hint: 20700,
                                                     ring: 20700, drift: -1, gap: .milliseconds(200))
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertFalse(fake.commands.contains(where: isSetTime))
        let reference = try await ChaosWorld.referenceState()
        let expected = reference.samples.filter { $0.kind == "hrv" && !$0.ts.hasPrefix(SyncFixture.day(6).iso) }
        XCTAssertEqual(expected.count, 288)
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let got = try ChaosState.read(history.database)
            XCTAssertTrue(got.samples.filter { $0.kind == "hrv" } == expected)
            XCTAssertTrue(got.past.isEmpty)
        }
    }

    func testShortPullRetainsExpiredSeriesOnlyAfterConfirmedWindowShift() async throws {
        let truth = try await ChaosWorld.referenceState().samples.filter {
            ["stress", "hrv"].contains($0.kind) && $0.ts.hasPrefix(SyncFixture.today.iso)
        }
        XCTAssertEqual(truth.count, 96)
        for confirm in [true, false] {
            let (result, history, fake) = try await pull("2026-11-10T22:59:54", phone: -28800, hint: -25200,
                                                         ring: -25200, drift: 3, scope: .todayOnly) { fake in
                let paused = CancelFlag()
                fake.onWrite = { [unowned fake] command in
                    if command == .v2(.temperature), !paused.isSet {
                        paused.set()
                        fake.letQueueFill(for: .seconds(4))
                    }
                }
                if !confirm {
                    let yesterday = RingCommand.activity(daysAgo: 1)
                    // A rollover makes today empty. Yesterday proves the
                    // new date twice, then fails after the recovery reads.
                    let dated = SyntheticRing.activity(day: SyncFixture.today).map { FakeRing.Reply.uart($0) }
                    fake.script(yesterday, dated)
                    fake.script(yesterday, dated)
                    fake.script(yesterday, [])
                }
            }
            XCTAssertEqual(result.outcome, .partial)
            XCTAssertFalse(fake.commands.contains(where: isSetTime))
            XCTAssertEqual(fake.commands.filter { $0 == temperature }.count, 2)
            if !confirm {
                XCTAssertTrue(result.steps.contains { $0.command == .activity(daysAgo: 1) && $0.status == .timedOut })
            }
            for replay in [false, true] {
                if replay { XCTAssertEqual(try history.reparse().errors, []) }
                let rows = try ChaosState.read(history.database).samples.filter { ["hrv", "stress"].contains($0.kind) }
                XCTAssertTrue(confirm ? rows == truth : rows.isEmpty, "confirmation \(confirm)")
            }
        }
    }

    func testUndatedIdenticalHRVSurvivesThePhonesMidnight() async throws {
        let (result, history, _) = try await pull("2026-11-10T23:59:58", phone: -28800, hint: -32400,
                                                 ring: -28800, drift: 0, empty: Set(0...6)) {
            $0.script(.activity(daysAgo: 6), [])
        }
        XCTAssertEqual(result.outcome, .partial)
        let truth = try await ChaosWorld.referenceState().samples.filter {
            $0.kind == "hrv" && $0.ts.hasPrefix(SyncFixture.day(5).iso)
        }
        XCTAssertEqual(truth.count, 48)
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            XCTAssertTrue(truth.isSubset(of: try ChaosState.read(history.database).samples))
        }
    }

    func testSlowPacketsCannotHideTheFirstSignOfRollover() async throws {
        let (result, history, fake) = try await pull("2026-11-11T00:59:52", phone: -18000, hint: -21600,
                                                     ring: -21600, drift: 3, gap: .milliseconds(200))
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertFalse(fake.commands.contains(where: isSetTime))
        XCTAssertEqual(fake.commands.filter { $0 == temperature }.count, 2)
        try await checkDates(history, keepBefore: false)
    }
}
