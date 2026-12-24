// Issue 206. Every ring, time and data point is synthetic. The ring changes
// day independently of both the phone and the last clock set.
import Foundation
import XCTest
import RingKit
@testable import RingSync

final class MidnightTests: XCTestCase {
    private let west = -6 * 3600
    private let central = SyncFixture.today

    private func crossing(start: String, phone: Int, hint: Int?, drift: Int64 = 0,
                          empty: Set<Int> = [], scope: SyncScope = .full,
                          sent: SendLog? = nil) async throws -> (SyncResult, RingHistory, FakeRing) {
        let fake = FakeRing(today: central), history = try RingHistory.inMemory()
        let base = try XCTUnwrap(WallSecond(iso: start))
        let clock = fake.clock, rolled = CancelFlag()
        let now: @Sendable () -> WallSecond = { WallSecond(secondsSince1970: base.secondsSince1970 + clock.elapsed.components.seconds)! }
        fake.emptyActivityDays = empty
        fake.onWrite = { sent?.add($0, at: clock.elapsed) }
        let engine = SyncEngine(link: fake, history: history, buildMode: .owner, markerMode: { .owner },
                                wallNow: now, ringClock: RingClockZone(ringOffsetSeconds: hint, phoneNow: {
                                    PhoneTime(wall: now(), offsetSeconds: phone)
                                }), clock: clock, timeouts: SyncFixture.timeouts, onProgress: { _ in
            if !rolled.isSet, now().secondsSince1970 + drift >= SyncFixture.day(-1).timegm {
                rolled.set()
                fake.passMidnight()
            }
        })
        let result = await engine.run(SyncOptions(scope: scope, setClock: true))
        return (result, history, fake)
    }

    private func checkHRV(_ history: RingHistory, days: ClosedRange<Int>,
                          file: StaticString = #filePath, line: UInt = #line) async throws {
        let valid = Set(days.map { SyncFixture.day($0).iso })
        let expected = try await ChaosWorld.referenceState().samples.filter {
            $0.kind == "hrv" && valid.contains(String($0.ts.prefix(10)))
        }
        XCTAssertEqual(expected.count, days.count * 48)
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            let state = try ChaosState.read(history.database)
            let rows = state.samples.filter { $0.kind == "hrv" }
            XCTAssertTrue(rows == expected, "\(replay ? "replay" : "live") HRV missing \(expected.subtracting(rows).count), extra \(rows.subtracting(expected).count)", file: file, line: line)
            XCTAssertTrue(state.past.isEmpty, file: file, line: line)
        }
    }

    func testPhoneMidnightCanOverruleStaleZone() async throws {
        let (result, history, fake) = try await crossing(start: "2026-11-10T23:59:59", phone: west, hint: west - 7200)
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertFalse(fake.commands.contains(where: isSetTime))
        try await checkHRV(history, days: 0...5)
    }

    func testLastHRVAfterPhoneMidnightAndAfterFastRingMidnight() async throws {
        for (time, phone, hint, drift) in [("23:59:58", -18000, -21600, Int64(0)),
                                           ("23:58:58", west, west, 60)] {
            let (result, history, fake) = try await crossing(start: "2026-11-10T" + time, phone: phone, hint: hint,
                                                            drift: drift, empty: [0, 1])
            XCTAssertEqual(result.outcome, .partial)
            XCTAssertTrue(fake.commands.filter { $0 == .activity(daysAgo: 6) }.count > 1)
            XCTAssertNil(result.clockWrite)
            try await checkHRV(history, days: 0...5)
        }
    }

    func testRingCatchesUpToPhonesDayInAThirdZone() async throws {
        // A different device moved the ring. Neither phone nor hint crosses
        // midnight. The repeated date is the phone's day, one ahead of the hint.
        for (start, phone, ring, hint, drift, empty) in [
            ("05:59:58", 1, -5, -10, 0, Set<Int>()),
            ("00:59:58", 14, 13, -10, 0, [0]),
            ("19:00:01", 14, -5, -6, -3, [])
        ] {
            let (result, history, _) = try await crossing(start: "2026-11-11T" + start, phone: phone * 3600,
                                                           hint: hint * 3600, drift: Int64((ring - phone) * 3600 + drift),
                                                           empty: empty)
            XCTAssertEqual(result.outcome, .partial)
            XCTAssertNil(result.clockWrite)
            try await checkHRV(history, days: 0...5)
        }
    }

    func testSlowRingKeepsOldestHeartDayWhenPhoneAndActivityStillAgree() async throws {
        let (_, history, fake) = try await crossing(start: "2026-11-10T22:59:58", phone: 0,
                                                     hint: 3600, drift: 3540, empty: [0, 1])
        let oldest = SyncFixture.day(6)
        XCTAssertTrue(fake.commands.contains(.hrLog(day: oldest)))
        let expected = try await ChaosWorld.referenceState().samples.filter { $0.kind == "hr" }
        XCTAssertTrue(expected.contains { $0.ts.hasPrefix(oldest.iso) })
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            XCTAssertTrue(try ChaosState.read(history.database).samples.filter { $0.kind == "hr" } == expected)
        }
    }

    func testPhoneCrossingDoesNotShortenTheWeekBeforeEvidence() async throws {
        for empty in [Set(0...6), [0], [0, 1]] {
            let (_, history, fake) = try await crossing(start: "2026-11-10T23:59:59", phone: west,
                                                         hint: nil, drift: -60, empty: empty)
            XCTAssertTrue(fake.commands.contains(.hrLog(day: SyncFixture.day(6))))
            let expected = try await ChaosWorld.referenceState().samples.filter { $0.kind == "hr" }
            XCTAssertTrue(try ChaosState.read(history.database).samples.filter { $0.kind == "hr" } == expected)
        }
    }

    func testShortPullAlsoKeepsPhoneHeartDayWhenTheRingIsAhead() async throws {
        for scope in [SyncScope.todayOnly, .todayAndYesterday] {
            // The phone is still on Nov 9. Main would get that day's heart rate.
            let (_, history, fake) = try await crossing(start: "2026-11-09T20:00:00", phone: west, hint: 0,
                                                         drift: 21600, scope: scope)
            let days = fake.commands.compactMap { if case .hrLog(let day) = $0 { return day }; return nil }
            XCTAssertEqual(days, [central, SyncFixture.day(1)])
            let expected = try await ChaosWorld.referenceState().samples.filter { sample in
                sample.kind == "hr" && days.contains(where: { day in sample.ts.hasPrefix(day.iso) })
            }
            XCTAssertEqual(expected.count, 44)
            for replay in [false, true] {
                if replay { XCTAssertEqual(try history.reparse().errors, []) }
                XCTAssertTrue(try ChaosState.read(history.database).samples.filter { $0.kind == "hr" } == expected)
            }
        }
    }

    func testFastRingAtEasternLimitPreservesYesterday() async throws {
        // UTC+14 is still 23:59:57 when the ring reaches midnight.
        let (result, history, _) = try await crossing(start: "2026-11-10T10:59:56", phone: 3600,
                                                      hint: 14 * 3600, drift: 13 * 3600 + 3)
        XCTAssertNil(result.clockWrite)
        try await checkHRV(history, days: 0...5)
    }

    func testDriftCanExplainAnExtremeDateOnlyWithinTheReplayLimit() throws {
        let before = try XCTUnwrap(WallSecond(iso: "2026-11-10T09:59:00"))
        let after = try XCTUnwrap(WallSecond(iso: "2026-11-10T12:01:00"))
        let tomorrow = SyncFixture.day(-1), yesterday = SyncFixture.day(1)
        XCTAssertEqual(PhoneTime(wall: before, offsetSeconds: 0).labelTime(for: tomorrow, hint: nil)?.minute.ringDay,
                       tomorrow)
        XCTAssertEqual(PhoneTime(wall: after, offsetSeconds: 0).labelTime(for: yesterday, hint: nil)?.minute.ringDay,
                       yesterday)
        XCTAssertNil(PhoneTime(wall: before, offsetSeconds: 3600).labelTime(for: tomorrow, hint: nil))
        let farWest = try XCTUnwrap(WallSecond(iso: "2026-11-09T21:59:00"))
        XCTAssertNil(PhoneTime(wall: farWest, offsetSeconds: -12 * 3600).labelTime(for: tomorrow, hint: nil))
    }

    func testSlowRingStillOnOriginalDayWhenHintCrossesMidnight() async throws {
        // UTC−6 to UTC+5:30 is 11 h 30 min. A three-second lag keeps the ring on November 10.
        let (result, history, fake) = try await crossing(start: "2026-11-10T12:29:58", phone: west,
                                                        hint: 19800, drift: 41400 - 3, empty: [0, 1])
        XCTAssertNil(result.clockWrite)
        XCTAssertGreaterThan(fake.commands.filter { $0 == .activity(daysAgo: 6) }.count, 1)
        try await checkHRV(history, days: 0...6)
    }

    func testActivitySentBeforeMidnightAndReceivedAfterCannotDateLastHRV() async throws {
        let (result, history, fake) = try await crossing(start: "2026-11-10T23:59:58", phone: 19800,
                                                        hint: 16200, empty: [0])
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertNil(result.clockWrite)
        XCTAssertGreaterThan(fake.commands.filter { $0 == .activity(daysAgo: 6) }.count, 1)
        try await checkHRV(history, days: 0...5)
    }

    /// The final HRV is the only series sent after the boundary. A date
    /// check is not evidence if it is silent, empty or cut off mid-reply.
    /// After an empty one, one more day is asked for, and its date counts.
    func testFailedTailDoesNotSetClockAndOnlyHoldsPossibleMidnights() async throws {
        let last = RingCommand.activity(daysAgo: 6)
        let packets = ChaosWorld.healthy(last)
        let empty = SyntheticRing.activity(day: nil).map { FakeRing.Reply.uart($0) }
        for (failure, otherDay) in [([], false), (empty, false), (Array(packets.prefix(2)), false), (empty, true)] {
            for (time, zone, hold) in [("12:14:59", west, false), ("23:59:59", west - 7200, true),
                                        ("21:59:59", west + 7200, true), ("23:58:59", west, true),
                                        ("23:58:59", west - 7200, true)] {
                let h = try RingHistory.inMemory(), fake = FakeRing(today: central)
                let base = try XCTUnwrap(WallSecond(iso: "2026-11-10T" + time))
                let clock = fake.clock, start = ElapsedBox()
                let now: @Sendable () -> WallSecond = {
                    let elapsed = clock.elapsed - (start.value ?? clock.elapsed)
                    return WallSecond(secondsSince1970: base.secondsSince1970 + elapsed.components.seconds)!
                }
                let phone = west
                fake.script(last, packets)
                fake.script(last, failure)
                let other = RingCommand.activity(daysAgo: 5)
                if !failure.isEmpty, !otherDay {
                    fake.script(other, ChaosWorld.healthy(other))
                    fake.script(other, empty)
                }
                fake.onWrite = { command in
                    if command == .hrLog(day: SyncFixture.day(6)) {
                        start.set(clock.elapsed)
                        fake.letQueueFill(for: .seconds(2))
                    }
                }
                let engine = SyncEngine(link: fake, history: h, buildMode: .owner, markerMode: { .owner },
                                        wallNow: now, ringClock: RingClockZone(ringOffsetSeconds: zone, phoneNow: {
                                            PhoneTime(wall: now(), offsetSeconds: phone)
                                        }), clock: clock, timeouts: SyncFixture.timeouts)
                let result = await engine.run()
                fake.onWrite = nil
                XCTAssertEqual(fake.commands.filter { $0 == last }.count, 2, time)
                if otherDay {
                    XCTAssertEqual(fake.commands.filter { $0 == other }.count, 2, time)
                    // With a saved zone two hours ahead the date contradicts it, so that sync stays partial.
                    XCTAssertEqual(result.outcome, zone > west ? .partial : .complete, time)
                    try await checkHRV(h, days: 0...6)
                    continue
                }
                XCTAssertEqual(result.outcome, .partial, time)
                XCTAssertFalse(fake.commands.contains(where: isSetTime), time)
                try await checkHRV(h, days: hold ? 0...5 : 0...6)
                let raw = try h.database.rawPackets()
                XCTAssertTrue(raw.contains { $0.label.hasPrefix("held:hrv:") }, time)
            }
        }
    }

    func testOneFailedCheckKeepsTheSafePartOfItsGroup() async throws {
        let h = try RingHistory.inMemory(), fake = FakeRing(today: central)
        let base = try XCTUnwrap(WallSecond(iso: "2026-11-10T23:44:59"))
        let phone = west, time = ShiftBox()
        let now: @Sendable () -> WallSecond = {
            WallSecond(secondsSince1970: base.secondsSince1970 + time.seconds)!
        }
        // HRV and stress cross a quarter hour. Only temperature comes
        // within two minutes of midnight. Both date checks return empty.
        let today = RingCommand.activity(daysAgo: 0)
        fake.script(today, ChaosWorld.healthy(today))
        for command in [today, .activity(daysAgo: 1)] {
            fake.script(command, SyntheticRing.activity(day: nil).map { .uart($0) })
        }
        fake.onWrite = { command in
            if command == .hrLog(day: SyncFixture.today) { time.seconds = 2 }
            if command == .v2(.temperature) { time.seconds = 800 }
        }
        let engine = SyncEngine(link: fake, history: h, buildMode: .owner, markerMode: { .owner },
                                wallNow: now, ringClock: RingClockZone(ringOffsetSeconds: phone, phoneNow: {
                                    PhoneTime(wall: now(), offsetSeconds: phone)
                                }), clock: fake.clock, timeouts: SyncFixture.timeouts)
        let result = await engine.run(SyncOptions(scope: .todayOnly, setClock: true))
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertFalse(fake.commands.contains(where: isSetTime))
        XCTAssertTrue(fake.commands.contains(.activity(daysAgo: 1)))
        let truth = try await ChaosWorld.referenceState().samples.filter {
            ["hrv", "stress"].contains($0.kind) && $0.ts.hasPrefix(central.iso)
        }
        XCTAssertEqual(truth.count, 96)
        for replay in [false, true] {
            if replay { XCTAssertEqual(try h.reparse().errors, []) }
            let saved = try ChaosState.read(h.database).samples
            XCTAssertTrue(saved.filter { ["hrv", "stress", "temp"].contains($0.kind) } == truth)
        }
    }

    /// Compare with the phone-day rule on the same original HRV requests.
    /// FakeRing's daily values make a calendar shift visible even if the row
    /// counts agree. A retry must not cover up a missing or overwritten day.
    func testSeededMidnightsKeepCorrectPhoneDaysAndDailyValues() async throws {
        var random = SeededGenerator(206)
        let zones = [-28800, -21600, -18000, 0, 19800, 32400, 39600]
        let midnight = SyncFixture.day(-1).timegm
        let truth = try await ChaosWorld.referenceState().samples.filter { $0.kind == "hrv" }
        var checked = 0
        for round in 0..<48 {
            let phone = zones.randomElement(using: &random)!
            let ring = round.isMultiple(of: 3) ? zones.randomElement(using: &random)! : phone
            let hints: [Int?] = [nil, phone, ring, phone - 3600, zones.randomElement(using: &random)!]
            let hint = hints.randomElement(using: &random)!
            let drift = [Int64(0), 3, -3, 60, -60].randomElement(using: &random)!
            let delta = Int64(ring - phone) + drift
            let before = Int64.random(in: 1...5, using: &random)
            let base = try XCTUnwrap(WallSecond(secondsSince1970: midnight - before - delta))
            let empty: Set<Int> = [[], [0], [0, 1]].randomElement(using: &random)!
            let sent = SendLog()
            let (_, history, _) = try await crossing(start: base.iso, phone: phone, hint: hint, drift: delta,
                                                       empty: empty, sent: sent)
            var requests = Set<Int>(), phoneRows = [String: ChaosState.Sample]()
            for write in sent.all {
                guard case .hrv(let ago) = write.command, requests.insert(ago).inserted else { continue }
                let phoneTime = base.secondsSince1970 + write.at.components.seconds
                let ringDay = SyncFixture.day(phoneTime + delta >= midnight ? -1 : 0)
                let label = try XCTUnwrap(WallSecond(secondsSince1970: phoneTime)?.minute.ringDay.adding(days: -ago))
                let source = try XCTUnwrap(ringDay.adding(days: -ago))
                for var row in truth where row.ts.hasPrefix(source.iso) {
                    row.ts = label.iso + row.ts.dropFirst(10)
                    phoneRows[row.ts] = row
                }
            }
            XCTAssertEqual(requests.count, 7)
            let correct = truth.intersection(phoneRows.values)
            checked += correct.count
            let context = "round \(round), start \(base), phone \(phone), ring \(ring), hint \(String(describing: hint)), drift \(drift)"
            for replay in [false, true] {
                if replay { XCTAssertEqual(try history.reparse().errors, []) }
                let state = try ChaosState.read(history.database)
                let actual = state.samples.filter { $0.kind == "hrv" }
                XCTAssertTrue(correct.isSubset(of: actual), "missing phone-day readings, \(context)")
                let wrong = actual.subtracting(truth)
                XCTAssertTrue(wrong.isSubset(of: phoneRows.values), "new wrong daily values, \(context)")
                if ring == phone || ring == hint { XCTAssertTrue(wrong.isEmpty, context) }
                XCTAssertTrue(state.past.isEmpty, context)
            }
        }
        XCTAssertGreaterThan(checked, 5000)
    }

    func testOrdinaryActivityStoredOnceEvenInBackground() async throws {
        for options in [SyncOptions(), .stepsOnly(yesterday: true), .stepsOnly(yesterday: false)] {
            let world = try ChaosWorld(round: 9711)
            defer { world.removeFiles() }
            let result = await world.engine().run(options)
            XCTAssertEqual(result.outcome, .complete)
            let raw = try world.history.database.rawPackets().filter { $0.label.contains("steps:") }
            let requests = world.fake.commands.filter { if case .activity = $0 { return true }; return false }
            XCTAssertEqual(raw.count, requests.count * 4)
            XCTAssertFalse(raw.contains { $0.label.hasPrefix("held:") })
            XCTAssertEqual(result.rows["steps"], requests.count * 3)
            let live = try ChaosState.read(world.history.database)
            XCTAssertEqual(try world.history.reparse().errors, [])
            XCTAssertEqual(try ChaosState.read(world.history.database), live)
        }
    }

    func testCorruptTemperatureInRereadGetsOneRetry() async throws {
        let fake = FakeRing(today: central), history = try RingHistory.inMemory()
        let base = try XCTUnwrap(WallSecond(iso: "2026-11-11T00:00:05"))
        let zone = west, once = CancelFlag()
        let temperature = RingCommand.v2(.temperature)
        let rolled = SyntheticRing.temperatureFrames(midnights: 1)
        fake.script(temperature, rolled.map { .bigData($0) })
        fake.script(temperature, rolled.map { .bigData(SyntheticRing.corrupted($0)) })
        fake.onWrite = { command in
            if command == .activity(daysAgo: 0), !once.isSet { once.set(); fake.passMidnight() }
        }
        let result = await SyncEngine(link: fake, history: history, buildMode: .owner, markerMode: { .owner },
                                      wallNow: { base }, ringClock: RingClockZone(ringOffsetSeconds: zone, phoneNow: {
                                          PhoneTime(wall: base, offsetSeconds: zone)
                                      }), clock: fake.clock, timeouts: SyncFixture.timeouts).run()
        fake.onWrite = nil
        XCTAssertEqual(result.steps.filter { $0.command == temperature }.map(\.status),
                       [.complete, .corruptFrameRetried, .complete])
        XCTAssertNil(result.clockWrite)
        let truth = try RingHistory.inMemory()
        _ = try truth.record(.big("temp"), packets: rolled, at: base.minute)
        let expected = try ChaosState.read(truth.database).samples
        XCTAssertEqual(expected.count, 144)
        for replay in [false, true] {
            if replay { XCTAssertEqual(try history.reparse().errors, []) }
            XCTAssertTrue(try ChaosState.read(history.database).samples.filter { $0.kind == "temp" } == expected)
        }
    }
}
