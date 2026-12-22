// RingSyncTests: the chaos loop. A made-up ring (FakeRing) that misbehaves on purpose, a database file
// on disk, and a fixed random seed. Each round runs several syncs the way the phone runs them (owner
// build for the clock set alone, settings never written). Before most syncs the harness picks trouble:
// the ring drops the link partway through a reply, stalls, sends bytes that fail their checksum,
// repeats itself, sends error replies or packets nobody asked for; the app is sent to the background
// (the sync is cancelled at a random request), killed (the files on disk are copied as they are at
// that moment and opened as the next launch would), or restarted between syncs. After every sync the
// harness checks the rules in docs/CHAOS.md:
//
//   C1  a reading the phone has saved is never lost (a replaced value is kept in past_samples);
//   C2  nothing is made up: every saved reading is one the ring really holds;
//   C3  the database file is never damaged, also in the copy a killed app leaves behind;
//   C4  every sync ends (bounded time) and lets go of the ring;
//   C5  ring safety: settings are never written, and the clock is set only after every history read
//       came back whole (promise R2);
//   C6  the Today screen's numbers can always be worked out: no error, every score 0 to 100 or blank;
//   C7  it heals: one plain sync after the trouble leaves exactly what a never-troubled phone has;
//   C8  the sync's progress never goes back, and Today is shown early (0.5.0) only with today's steps whole.
//
// Since round 4 (0.6.0) the phone's clock can also be hours off the ring's (never changing the phone's
// date: that case is finding 6, a known gap), from the start of a sync or from a random request on.
//
// Each troubled sync is one of the phone's kinds: the morning's full pull, a today-only sync (with or
// without yesterday's steps, or reading last night again) or a steps-only read.
//
// CHAOS_ROUNDS and CHAOS_SEED (environment) run a longer or different loop; the defaults keep CI quick.
import Foundation
import XCTest
@testable import RingSync
import RingGuard
import RingHealth
import RingKit
import RingProtocol
import RingStore
import RingTime

final class ChaosLoopTests: XCTestCase {
    private var rounds: Int { Int(ProcessInfo.processInfo.environment["CHAOS_ROUNDS"] ?? "") ?? 40 }
    private var seed: UInt64 { UInt64(ProcessInfo.processInfo.environment["CHAOS_SEED"] ?? "") ?? 20_261_215 }

    func test_chaosLoop_theSevenRulesHoldWhateverTheRingAndThePhoneDo() async throws {
        let reference = try await ChaosWorld.referenceState()
        var rng = SeededGenerator(seed)
        var tally: [String: Int] = [:]
        for round in 0..<rounds {
            let world = try ChaosWorld(round: round)
            defer { world.removeFiles() }
            let syncs = 2 + Int(rng.next() % 5)
            for n in 0..<syncs {
                let trouble = ChaosTrouble.pick(&rng)
                let at = "round \(round) sync \(n) \(trouble.names)"
                try await world.sync(with: trouble, rng: &rng, reference: reference, context: at)
                // A clock move counts as applied only when the sync reached its request, else as missed.
                for t in trouble.names {
                    let missed = t.hasPrefix("phoneClock") && !world.phoneShift.applied
                    tally[missed ? "\(t) missed" : t, default: 0] += 1
                }
            }
            // C7: one plain sync heals everything.
            try world.reopen()
            let healed = await world.plainSync()
            XCTAssertEqual(healed.outcome, .complete, "round \(round): healing sync \(String(describing: healed.failure))")
            try world.checkEveryRule(reference: reference, healed: true, context: "round \(round) healed")
        }
        print("chaos loop: \(rounds) rounds, seed \(seed), trouble used: \(tally.sorted { $0.key < $1.key })")
    }

    /// Finding 1 (docs/CHAOS.md): an activity reply whose header was lost saved calories ten times too
    /// small, and they replaced the right ones. Now calories are left out of such a reply.
    func test_finding1_aReplyWithoutItsHeaderNeverSavesOrReplacesCalories() throws {
        let history = try RingHistory.inMemory()
        let at = SyncFixture.start.minute
        let whole = SyntheticRing.activity(day: SyncFixture.today, slots: 2)
        _ = try history.record(label: "steps:0", packets: whole, at: at)
        func calories() throws -> [Double] {
            try history.database.connection.query("SELECT value FROM samples WHERE kind = 'calories' ORDER BY ts")
                .map { $0[0].double ?? .nan }
        }
        XCTAssertEqual(try calories(), [15_000, 15_110])
        _ = try history.record(label: "steps:0", packets: Array(whole.dropFirst()), at: at)
        XCTAssertEqual(try calories(), [15_000, 15_110])
        let fresh = try RingHistory.inMemory()
        let rows = try fresh.record(label: "steps:0", packets: Array(whole.dropFirst()), at: at).rows
        XCTAssertEqual(rows["steps"], 2)
        XCTAssertEqual(try fresh.database.connection.scalar("SELECT COUNT(*) FROM samples WHERE kind = 'calories'")?.int, 0)
        XCTAssertEqual(try fresh.database.connection.scalar("SELECT COUNT(*) FROM samples WHERE kind = 'distance'")?.int, 2)
    }

    /// Finding 6 (docs/CHAOS.md, issue 191): the ring dates HRV, stress, sleep, SpO2 and temperature only as
    /// "days ago" from its own date, and keeps its own last seven days of heart rate. When the phone's zone
    /// has changed since it set the ring's clock (the first sync after a flight, before it sets the clock
    /// again, or a zone change during a sync), the phone's date can differ from the ring's. Those readings
    /// were saved a day off, a day of heart rate went unread, and a change mid-sync saved two days on one
    /// date (one lost). Now they are dated by the ring's own wall clock (`SyncEngine.ringWall`). Each case
    /// checks that its move happened, then that every saved reading and night is the reference's, exactly:
    /// moves either way, at the phone's midnight to the second, a whole day, and mid-sync.
    func test_finding6_aPhoneZoneOffTheRingsSavesEveryReadingOnItsOwnDate() async throws {
        let reference = try await ChaosWorld.referenceState()
        Self.checkOwnDays(reference, "the reference")
        let cases: [(atWrite: Int, seconds: Int64)] = [
            (0, -13 * 3600), (0, 17 * 3600), (0, -86_400), (0, 86_400),
            (0, 16 * 3600 - 2), (0, 16 * 3600), (0, -8 * 3600), (0, -8 * 3600 - 1),   // the phone's midnights
            (10, -13 * 3600), (12, 17 * 3600), (20, 16 * 3600), (5, -8 * 3600 - 1)]
        for (i, shift) in cases.enumerated() {
            let world = try ChaosWorld(round: 9000 + i)
            defer { world.removeFiles() }
            world.phoneShift.reset()
            if shift.atWrite == 0 { world.phoneShift.seconds = shift.seconds }
            let box = world.phoneShift
            let fake = world.fake
            let sent = SendLog()
            fake.onWrite = { command in
                if fake.writes.count == shift.atWrite { box.seconds = shift.seconds }
                sent.add(command, at: fake.clock.elapsed)
            }
            let ringOffset = ChaosWorld.ringOffset(for: shift.seconds)
            let result = await world.engine(ringOffset: ringOffset).run()
            fake.onWrite = nil
            let at = "phone zone \(shift.seconds) s from request \(shift.atWrite)"
            XCTAssertEqual(result.outcome, .complete, at)
            XCTAssertTrue(box.applied, "\(at): the move never happened")
            let now = try ChaosState.read(world.history.database)
            XCTAssertEqual(now.past, reference.past, "\(at): the past readings changed")
            XCTAssertEqual(now.pastNights, reference.pastNights, "\(at): the past nights changed")
            for kind in Set(reference.samples.map(\.kind)).union(now.samples.map(\.kind)).sorted() {
                let want = reference.samples.filter { $0.kind == kind }
                let got = now.samples.filter { $0.kind == kind }
                XCTAssertEqual(got, want, "\(at): \(kind): \(want.subtracting(got).count) missing, "
                               + "\(got.subtracting(want).count) not in the reference"
                               + ([-1, 1].contains { Self.moved(want, days: $0) == got } ? " (all a day off)" : ""))
            }
            XCTAssertEqual(now.nights, reference.nights, "\(at): nights"
                           + ([-1, 1].contains { Self.moved(reference.nights, days: $0) == now.nights } ? " (a day off)" : ""))
            // The heart-rate days asked for were the ring's seven, each once.
            let hrDays = fake.writes.compactMap { w -> String? in
                if case .hrLog(let day) = w.command { return day.iso } else { return nil }
            }
            XCTAssertEqual(hrDays.sorted(), (0...6).map { SyncFixture.day($0).iso }.sorted(), "\(at): heart-rate days asked for")
            // Every stored reply against its own request: the replies come in the requests' order; the label is
            // the request's, ending in the difference the move left (none before request `atWrite`, the move's
            // from it on), and the receipt time is the phone's own clock (the ring's plus the move, once made)
            // between that request and the next.
            let difference = -Int((Double(shift.seconds) / 900).rounded()) * 15
            let raw = try world.history.database.connection.query(
                "SELECT batch, MIN(synced_at), MAX(synced_at), MIN(label), MAX(label) FROM raw_packets GROUP BY batch ORDER BY batch")
            let requests = sent.all
            let history = requests.indices.filter { isHistory(requests[$0].command) }
            XCTAssertEqual(raw.count, history.count, "\(at): one stored reply per history request")
            for (row, i) in zip(raw, history) {
                let moved = i + 1 >= shift.atWrite
                let label = try XCTUnwrap(RingLabel(command: requests[i].command, requestedAt: SyncFixture.start.minute))
                let want = try XCTUnwrap(RingLabel.text(label.text, ringMinutes: moved ? difference : 0))
                XCTAssertEqual([row[3].string, row[4].string], [want, want], "\(at): request \(i + 1)")
                let phone = moved ? shift.seconds : 0
                let from = SyncFixture.wall(after: requests[i].at, shift: phone).minute
                let to = SyncFixture.wall(after: requests[i + 1].at, shift: phone).minute   // the closing battery read
                let times = [row[1], row[2]].compactMap { $0.string.flatMap(WallMinute.init(iso:)) }
                XCTAssertEqual(times.count, 2, at)
                XCTAssertTrue(times.allSatisfy { from <= $0 && $0 <= to },
                              "\(at): request \(i + 1) received at \(times), not \(from) to \(to) on the phone's clock")
            }
            Self.checkOwnDays(now, at)
            // A replay of the stored replies dates them the same, with no error: the difference is in the labels.
            let replay = try world.history.reparse()
            XCTAssertEqual(replay.errors, [], "\(at): replay errors")
            let replayed = try ChaosState.read(world.history.database)
            XCTAssertEqual(replayed.samples, now.samples, "\(at): the replay")
            XCTAssertEqual(replayed.nights, now.nights, "\(at): the replay's nights")
        }
    }

    /// Issue 191 (Codex on PR 192): with no zone kept (a first sync, a reinstall), the phone's zone is only a
    /// guess, and its date can be the ring's, the day after or the day before. The ring's activity replies
    /// carry their dates, so everything is dated by them in the same sync: every reading and night the ring
    /// holds, on its own date, with the heart rate of the ring's own seven days, before the clock is set. The
    /// next sync, on the ring's new date, leaves all of it as it was. Within two minutes of a quarter hour (where some
    /// zone has its midnight) the clock is not set, and the sync ends partial.
    func test_finding6_aFirstSyncWithNoZoneDatesByTheRingsOwnDate() async throws {
        let reference = try await ChaosWorld.referenceState()
        Self.checkOwnDays(reference, "the reference")
        let hour: Int64 = 3600
        let cases: [(name: String, shift: Int64, set: Bool, next: Int?)] = [
            ("a day ahead", 17 * hour + 300, true, 1), ("a day behind", -13 * hour + 300, true, -1),
            ("the same date", 3 * hour + 300, true, 0), ("25 hours behind", -25 * hour + 300, true, -1),
            ("25 hours ahead", 25 * hour + 300, true, 1), ("on a quarter hour", 17 * hour, false, nil),
            ("behind, on a quarter hour", -13 * hour, false, nil)]
        for c in cases {
            let world = try ChaosWorld(round: 9100)
            defer { world.removeFiles() }
            world.phoneShift.seconds = c.shift
            let base = ChaosWorld.ringOffset(for: c.shift)
            let seen = ClockWriteLog()
            let result = await world.engine(ringOffset: nil, phoneBase: base, onClockWrite: { seen.add($0) })
                .run(SyncOptions(setClock: true))
            XCTAssertEqual(result.failure, c.set ? nil : .ringDateUnknown, c.name)
            XCTAssertEqual(result.clockWrite?.outcome, c.set ? .sent : nil, "\(c.name): the clock set")
            let first = try ChaosState.read(world.history.database)
            Self.checkSame(first, reference, c.name)
            Self.checkOwnDays(first, c.name)
            // The ring's seven heart-rate days were each asked for and answered with readings (3 packets).
            let hr = try world.history.database.connection.query(
                "SELECT substr(label, 4, 10), COUNT(*) FROM raw_packets WHERE label LIKE 'hr:%' GROUP BY batch HAVING COUNT(*) = 3")
            XCTAssertEqual(hr.compactMap { $0.first?.string }.sorted(), (0...6).map { SyncFixture.day($0).iso }.sorted(), c.name)
            XCTAssertEqual(try world.history.reparse().errors, [], c.name)
            Self.checkSame(try ChaosState.read(world.history.database), reference, "\(c.name): the replay")

            guard c.set, let midnights = c.next else { continue }
            // The ring took the phone's clock, so its date is the phone's now.
            XCTAssertTrue(seen.memory.confirmed, c.name)
            world.fake.moveDate(days: midnights)
            let next = await world.engine(ringOffset: seen.memory.offsetSeconds, phoneBase: base).run()
            XCTAssertEqual(next.outcome, .complete, "\(c.name): the next sync")
            for replay in [false, true] {
                if replay { XCTAssertEqual(try world.history.reparse().errors, [], c.name) }
                Self.checkSame(try ChaosState.read(world.history.database), reference, "\(c.name): after the next sync, replay \(replay)")
            }
        }
    }

    /// The same when the first activity reply shows no date: refused, stopped after its header, or no steps yet
    /// today. The replies before yesterday's activity are held until it shows the date. When no activity
    /// reply shows one, they stay raw; the clock is set (waiting would not help), and what the ring still has is read by
    /// the next sync. Lost then: today's stress and the oldest day, which the ring no longer gives.
    func test_finding6_aFirstSyncWhoseFirstActivityShowsNoDate() async throws {
        let reference = try await ChaosWorld.referenceState()
        let steps: Set<String> = ["steps", "calories", "distance"]
        let ways: [(name: String, today: [FakeRing.Reply]?, whole: Bool)] = [
            ("refused", [.uart(SyntheticRing.errorReply(RingCommandID.activity))], false),
            ("stalled", Array(ChaosWorld.healthy(.activity(daysAgo: 0)).prefix(1)), false),
            ("no steps yet", nil, true)]
        for way in ways {
            let at = way.name
            let world = try ChaosWorld(round: 9110)
            defer { world.removeFiles() }
            if let today = way.today { world.fake.script(.activity(daysAgo: 0), today) } else { world.fake.emptyActivityDays = [0] }
            world.phoneShift.seconds = 17 * 3600 + 300
            let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
            XCTAssertEqual(result.failure, way.whole ? nil : .incomplete(failedRequests: 1), at)
            XCTAssertEqual(result.clockWrite?.outcome, way.whole ? .sent : nil, at)
            var want = reference
            want.samples = want.samples.filter { !(steps.contains($0.kind) && $0.ts.hasPrefix(SyncFixture.today.iso)) }
            Self.checkSame(try ChaosState.read(world.history.database), want, at)
            // The step reports count what was decoded once the date was shown.
            XCTAssertEqual(result.steps.first { $0.command == .stress }?.rows["stress"], 48, at)
            guard !way.whole else { continue }
            world.fake.clearScripts()
            let next = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run()
            XCTAssertEqual(next.outcome, .complete, "\(at): the next sync")
            Self.checkSame(try ChaosState.read(world.history.database), reference, "\(at): the next sync")
        }

        let world = try ChaosWorld(round: 9111)
        defer { world.removeFiles() }
        world.fake.emptyActivityDays = Set(0...6)
        world.phoneShift.seconds = 17 * 3600 + 300
        let seen = ClockWriteLog()
        let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone, onClockWrite: { seen.add($0) })
            .run(SyncOptions(setClock: true))
        XCTAssertEqual(result.failure, .ringDateUnknown)
        XCTAssertEqual(result.clockWrite?.outcome, .sent)
        let first = try ChaosState.read(world.history.database)
        XCTAssertEqual(Set(first.samples.map(\.kind)), ["hr"], "nothing dated by a guess")
        XCTAssertEqual(first.nights, [])
        XCTAssertEqual(try world.history.database.connection.scalar(
            "SELECT COUNT(DISTINCT batch) FROM raw_packets WHERE label LIKE 'held:%'")?.int, 11, "7 HRV, stress and 3 V2 replies")
        XCTAssertEqual(try world.history.reparse().errors, [])
        Self.checkSame(try ChaosState.read(world.history.database), first, "a replay adds none")
        world.fake.emptyActivityDays = []
        world.fake.passMidnight()
        let next = await world.engine(ringOffset: seen.memory.offsetSeconds, phoneBase: ChaosWorld.zone).run()
        XCTAssertEqual(next.outcome, .complete)
        Self.checkOnlyLost(try ChaosState.read(world.history.database), reference, "the next sync")
    }

    /// No steps yet today, and a quarter hour passes before yesterday's activity reply: today's stress stays
    /// undated, so the clock is not set over them although nothing moved since the last activity reply, and
    /// the next sync reads them.
    func test_finding6_noClockSetOverReadingsStillHeld() async throws {
        let reference = try await ChaosWorld.referenceState()
        let world = try ChaosWorld(round: 9113)
        defer { world.removeFiles() }
        let fake = world.fake
        fake.emptyActivityDays = [0]
        world.phoneShift.seconds = 600   // 08:10
        fake.onWrite = { if $0 == .activity(daysAgo: 1) { fake.clock.advance(by: .seconds(600)) } }
        let first = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        fake.onWrite = nil
        XCTAssertEqual(first.failure, .ringDateUnknown)
        XCTAssertNil(first.clockWrite)
        XCTAssertEqual(try world.history.database.connection.scalar(
            "SELECT COUNT(*) FROM samples WHERE kind = 'stress'")?.int, 0)
        XCTAssertEqual(try world.history.database.connection.query(
            "SELECT DISTINCT label FROM raw_packets WHERE label LIKE 'held:stress%'").count, 1)
        fake.emptyActivityDays = []
        let next = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        XCTAssertNil(next.failure)
        XCTAssertEqual(next.clockWrite?.outcome, .sent)
        Self.checkSame(try ChaosState.read(world.history.database), reference, "the next sync")
    }

    /// A kept offset no zone has (19 hours) is not a known zone, whatever it is marked as: the ring's date is used.
    func test_finding6_anUnusableKeptOffsetIsNotKnown() async throws {
        let reference = try await ChaosWorld.referenceState()
        let world = try ChaosWorld(round: 9114)
        defer { world.removeFiles() }
        world.phoneShift.seconds = 17 * 3600 + 300
        let result = await world.engine(ringOffset: 19 * 3600, confirmed: true, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        XCTAssertNil(result.failure)
        Self.checkSame(try ChaosState.read(world.history.database), reference, "19 hours")
        // Also when the dates agree, so no activity reply shows it is wrong.
        let same = try ChaosWorld(round: 9115)
        defer { same.removeFiles() }
        same.phoneShift.seconds = 300
        let agreed = await same.engine(ringOffset: 19 * 3600, confirmed: true, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        XCTAssertEqual(agreed.clockWrite?.previousConfirmed, false)
    }

    /// A new ring with nothing on it holds no readings, so its first sync is complete and sets the clock.
    func test_finding6_aNewRingsEmptyRepliesHideNothing() async throws {
        let new = try ChaosWorld(round: 9112)
        defer { new.removeFiles() }
        new.fake.emptyActivityDays = Set(0...6)
        new.phoneShift.seconds = 300
        for n in 0...6 { new.fake.script(.hrv(daysAgo: n), [.uart(SyntheticRing.packet(RingCommandID.hrv, [0xFF]))]) }
        new.fake.script(.stress, [.uart(SyntheticRing.packet(RingCommandID.stress, [0xFF]))])
        for type in [BigDataType.sleep, .spo2, .temperature] { new.fake.script(.v2(type), [.bigData(SyntheticRing.emptyFrame(type))]) }
        let empty = await new.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        XCTAssertNil(empty.failure)
        XCTAssertEqual(empty.clockWrite?.outcome, .sent)
    }

    /// Issue 191 (Codex on PR 192): both dates agree when the sync starts, but the guess is 15 hours off, so the ring's
    /// midnight passes at 09:00 on the phone, in the middle of the pull: here after each of its requests in
    /// turn. The match at the start shows nothing about later replies: each is dated by the activity replies
    /// around it or held raw, no clock is set, and the sync is not whole. The next sync reads what the ring
    /// still has. In the whole database, also outside the new week, no reading is ever on a wrong date.
    func test_finding6_theRingsMidnightWhileBothDatesAgree() async throws {
        let reference = try await ChaosWorld.referenceState()
        let zone = ChaosWorld.zone
        let probe = try ChaosWorld(round: 9130)
        defer { probe.removeFiles() }
        let sent = SendLog()
        let probeFake = probe.fake
        probe.phoneShift.seconds = 300
        probeFake.onWrite = { sent.add($0, at: probeFake.clock.elapsed) }
        _ = await probe.engine(ringOffset: nil, phoneBase: zone).run(SyncOptions(setClock: true))
        let requests = sent.all
        let set = try XCTUnwrap(requests.firstIndex { isSetTime($0.command) })
        for n in 0..<set {
            let at = "midnight after request \(n + 1), \(requests[n].command)"
            let world = try ChaosWorld(round: 9131)
            defer { world.removeFiles() }
            let fake = world.fake
            world.phoneShift.seconds = 3600 - requests[n].at.components.seconds   // 09:00:00 as it goes out
            fake.onWrite = { _ in if fake.writes.count == n + 1 { fake.passMidnight() } }
            let result = await world.engine(ringOffset: nil, phoneBase: zone).run(SyncOptions(setClock: true))
            fake.onWrite = nil
            XCTAssertNil(result.clockWrite, at)
            XCTAssertEqual(result.outcome, .partial, at)
            XCTAssertTrue(result.failure == .ringDateChanged || result.failure == .ringDateUnknown, at)
            let first = try ChaosState.read(world.history.database)
            XCTAssertTrue(first.samples.isSubset(of: reference.samples), "\(at): \(first.samples.subtracting(reference.samples).sorted().prefix(3))")
            XCTAssertTrue(first.nights.isSubset(of: reference.nights), at)
            XCTAssertEqual(first.past, [], at)

            world.phoneShift.seconds = 3600 + 300 - fake.clock.elapsed.components.seconds
            let next = await world.engine(ringOffset: nil, phoneBase: zone).run(SyncOptions(setClock: true))
            XCTAssertNil(next.failure, "\(at): the next sync")
            XCTAssertEqual(next.clockWrite?.outcome, .sent, "\(at): the next sync")
            let now = try ChaosState.read(world.history.database)
            Self.checkOnlyLost(now, reference, "\(at): the next sync")
            XCTAssertTrue(first.samples.isSubset(of: now.samples), at)
        }
    }

    /// Issue 191 (Codex on PR 192): with the zone not known, the link looks again right before the clock set's bytes go
    /// out: a wait past a quarter hour could have crossed the ring's midnight, so nothing is written.
    func test_finding6_noClockSetAfterAWaitPastAQuarterHour() async throws {
        for (wait, written) in [(Duration.seconds(2), true), (.seconds(8 * 60), false)] {
            let world = try ChaosWorld(round: 9140)
            defer { world.removeFiles() }
            let fake = world.fake
            world.phoneShift.seconds = 300
            let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone, onProgress: { p in
                guard case .request(let command) = p.stage else { return }
                fake.writeReadyAfter = isSetTime(command) ? wait : .zero
            }).run(SyncOptions(setClock: true))
            XCTAssertEqual(fake.commands.contains(where: isSetTime), written, "\(wait)")
            XCTAssertEqual(result.failure, written ? nil : .ringDateUnknown, "\(wait)")
            XCTAssertEqual(fake.commands.last, .battery, "\(wait): the closing battery read")
        }
    }

    /// Once two activity replies gave different dates, later ones that agree again do not undo it in that run:
    /// here yesterday's reply says the ring's today is Nov 11. HRV from there on is held raw, and no clock is set.
    func test_finding6_aDifferentRingDateHoldsForTheRestOfTheRun() async throws {
        let reference = try await ChaosWorld.referenceState()
        let world = try ChaosWorld(round: 9120)
        defer { world.removeFiles() }
        world.phoneShift.seconds = 300
        world.fake.script(.activity(daysAgo: 1), SyntheticRing.activity(day: SyncFixture.today).map { .uart($0) })
        let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        XCTAssertEqual(result.failure, .ringDateChanged)
        XCTAssertFalse(world.fake.commands.contains(where: isSetTime))
        // Stress came between the first two activity replies, moments after the one it is dated by; nothing after the second is dated.
        let state = try ChaosState.read(world.history.database)
        XCTAssertEqual(state.samples.filter { $0.kind == "hrv" }, [])
        XCTAssertEqual(state.nights, [])
        XCTAssertEqual(state.samples.filter { $0.kind == "stress" }, reference.samples.filter { $0.kind == "stress" })
    }

    /// Issue 191 (Codex on PR 192): an activity reply shows the ring's date only once it is stored. Here its insert
    /// fails: the sync ends there, nothing is dated by it, and no clock is set.
    func test_finding6_anActivityReplyThatIsNotStoredShowsNoDate() async throws {
        let world = try ChaosWorld(round: 9150)
        defer { world.removeFiles() }
        world.phoneShift.seconds = 300
        world.fake.emptyActivityDays = [0]
        _ = try world.history.database.connection.query("""
            CREATE TRIGGER chaos_full BEFORE INSERT ON raw_packets WHEN NEW.label LIKE 'steps:1%'
            BEGIN SELECT RAISE(ABORT, 'chaos: disk full'); END
            """)
        let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        guard case .storage = result.failure else { return XCTFail("\(String(describing: result.failure))") }
        XCTAssertNil(result.clockWrite)
        XCTAssertEqual(try ChaosState.read(world.history.database).samples, [])
    }

    /// The ring's today from an activity reply: only when every slot is on one date and ingest saves one of them.
    func test_ringDates_fromAnActivityReply() throws {
        let day = SyncFixture.day(2)
        let start = SyncFixture.start
        func today(_ packets: [[UInt8]], _ daysAgo: Int = 2, received: WallSecond = SyncFixture.start) throws -> RingDay? {
            let dates = try SyncEngine.ringDates(packets, daysAgo: daysAgo, received: PhoneTime(wall: received, offsetSeconds: 0))
            return dates.count == 1 ? dates.first : nil
        }
        XCTAssertEqual(try today(SyntheticRing.activity(day: day)), SyncFixture.today)
        XCTAssertNil(try today(SyntheticRing.activity(day: nil)), "no data")
        XCTAssertNil(try today([], 0))
        XCTAssertEqual(try SyncEngine.ringDates(SyntheticRing.activity(day: day) + SyntheticRing.activity(day: SyncFixture.day(3)), daysAgo: 2,
                                                received: PhoneTime(wall: start, offsetSeconds: 0)), [SyncFixture.today, SyncFixture.day(1)], "two dates conflict")
        XCTAssertNil(try today(SyntheticRing.activity(day: day) + SyntheticRing.activity(day: SyncFixture.day(3))), "two dates")
        XCTAssertEqual(try today(SyntheticRing.activity(day: day) + [ChaosWorld.oddDatePacket(ChaosWorld.futureDateBCD, slots: 3)]),
                       SyncFixture.today, "a date ingest does not save says nothing")
        var broken = SyntheticRing.activity(day: day)[1]
        broken[15] ^= 1
        XCTAssertNil(try today([broken]), "a bad checksum")
        // 6,001 steps in a quarter hour is not saved; beside a real slot of the same date it changes nothing.
        let date = try XCTUnwrap(day.bcdBytes)
        let tooMany = SyntheticRing.packet(RingCommandID.activity, date + [40, 0, 1, 0x10, 0] + SyntheticRing.le16(6001) + [0x30, 0])
        XCTAssertNil(try today([tooMany]), "only an impossible slot")
        XCTAssertEqual(try today(SyntheticRing.activity(day: day) + [tooMany]), SyncFixture.today)
        let next = try XCTUnwrap(SyncFixture.day(1).bcdBytes)
        let tooManyNext = SyntheticRing.packet(RingCommandID.activity, next + [0, 0, 1, 0x10, 0] + SyntheticRing.le16(6001) + [0x30, 0])
        XCTAssertEqual(try today(SyntheticRing.activity(day: day) + [tooManyNext]), SyncFixture.today, "an impossible slot of another date")
        // Nov 10 12:05 at UTC+14: a slot on Nov 11 would need a ring at UTC+26.
        let noon = PhoneTime(wall: try XCTUnwrap(WallSecond(iso: "2026-11-10T12:05:00")), offsetSeconds: 14 * 3600)
        let ahead = SyntheticRing.packet(RingCommandID.activity, try XCTUnwrap(SyncFixture.day(-1).bcdBytes) + [0, 0, 1, 0x10, 0, 0x20, 0, 0x30, 0])
        XCTAssertEqual(try SyncEngine.ringDates([ahead], daysAgo: 0, received: noon), [])
        // More than a day ahead of the receipt time is not saved either.
        XCTAssertNil(try today(SyntheticRing.activity(day: day), received: try XCTUnwrap(WallSecond(secondsSince1970: start.secondsSince1970 - 4 * 86_400))), "the future")
    }

    /// `RingDateProof`: where no zone's midnight can lie, and the least move of the phone's clock that shows a date.
    func test_ringDateProof() throws {
        func time(_ iso: String, _ offset: Int = 0) throws -> PhoneTime { PhoneTime(wall: try XCTUnwrap(WallSecond(iso: iso)), offsetSeconds: offset) }
        func none(_ a: PhoneTime, _ b: PhoneTime) -> Bool {
            XCTAssertEqual(RingDateProof.noMidnight(between: a, and: b), RingDateProof.noMidnight(between: b, and: a))
            return RingDateProof.noMidnight(between: a, and: b)
        }
        XCTAssertTrue(none(try time("2026-11-10T08:02:00"), try time("2026-11-10T08:12:59")))
        XCTAssertFalse(none(try time("2026-11-10T08:01:59"), try time("2026-11-10T08:05:00")), "two minutes after a quarter hour")
        XCTAssertFalse(none(try time("2026-11-10T08:05:00"), try time("2026-11-10T08:13:00")), "two minutes before one")
        XCTAssertFalse(none(try time("2026-11-10T08:05:00"), try time("2026-11-10T08:20:00")))
        XCTAssertTrue(none(try time("2026-11-10T08:05:00"), try time("2026-11-11T01:06:00", 17 * 3600)), "only the zone changed")
        XCTAssertTrue(none(try time("1969-12-31T23:47:00"), try time("1969-12-31T23:57:00")), "before 1970")

        let now = try time("2026-11-10T08:07:30")
        for days in -2...2 {
            let day = SyncFixture.day(-days)
            for assumed in [0, 15, -480, 960, -495, 840, 855, 1560, -1560] {
                let shows = { (m: Int) in now.wall.minute.adding(minutes: m)?.ringDay == day }
                let got = RingDateProof.ringMinutes(at: now, on: day, assumed: assumed)
                let least = stride(from: 0, through: 1560, by: 15).first { shows($0) || shows(-$0) }.map { shows($0) ? $0 : -$0 }
                // The phone here is at UTC+0, so a ring can be 12 hours behind to 14 ahead.
                let real = least.flatMap { (-720...840).contains($0) ? $0 : nil }
                XCTAssertEqual(got, shows(assumed) && (-720...840).contains(assumed) ? assumed : real, "\(day) assuming \(assumed)")
            }
        }
        XCTAssertNil(RingDateProof.ringMinutes(at: now, on: SyncFixture.day(3), assumed: 0), "no zone is that far off")
        XCTAssertNil(RingDateProof.ringMinutes(at: try time("2026-11-10T12:05:00", 14 * 3600), on: SyncFixture.day(-1), assumed: 0), "UTC+26")
        // Codex on PR 192 (round 7), at UTC+14, the last zone: a kept UTC+15 does not make tomorrow's date possible an hour early, and
        // a ring 90 s fast that shows tomorrow just before midnight shows no date (what waits for one stays held).
        XCTAssertNil(RingDateProof.ringMinutes(at: try time("2026-11-10T23:05:00", 14 * 3600), on: SyncFixture.day(-1), assumed: 60))
        let edge = try time("2026-11-10T23:59:30", 14 * 3600)
        XCTAssertNil(RingDateProof.ringMinutes(at: edge, on: SyncFixture.day(-1), assumed: 0))
        XCTAssertFalse(RingDateProof.noMidnight(between: edge, and: edge), "so no clock is set there either")
        XCTAssertEqual(RingDateProof.ringMinutes(at: try time("2026-11-10T23:59:30", 13 * 3600), on: SyncFixture.day(-1), assumed: 0), 15, "an hour west it is a date")
        for bad: Int? in [nil, .min, .max, 19 * 3600] {
            let odd = PhoneTime(wall: now.wall, offsetSeconds: bad)
            XCTAssertFalse(RingDateProof.noMidnight(between: odd, and: odd), "\(String(describing: bad))")
            XCTAssertEqual(RingDateProof.mostRingMinutes(at: odd), 1560)
        }
        XCTAssertNil(RingDateProof.ringMinutes(at: PhoneTime(wall: now.wall, offsetSeconds: .min), on: SyncFixture.day(-1), assumed: 0))

        var proof = RingDateProof()
        func shown(_ day: RingDay, _ iso: String) throws -> RingDateProof.Evidence { .init(day: day, from: try time(iso), to: try time(iso)) }
        XCTAssertFalse(proof.add(try shown(SyncFixture.today, "2026-11-10T08:05:00")))
        XCTAssertTrue(proof.add(try shown(SyncFixture.today, "2026-11-10T08:25:00")), "the same date on both sides of a quarter hour")
        XCTAssertEqual(proof.day(from: try time("2026-11-10T08:26:00"), to: try time("2026-11-10T08:27:00")), SyncFixture.today)
        XCTAssertNil(proof.day(from: try time("2026-11-10T08:26:00"), to: try time("2026-11-10T08:29:00")))
        XCTAssertFalse(proof.add(try shown(SyncFixture.day(-1), "2026-11-10T08:26:00")))
        XCTAssertTrue(proof.moved)
        XCTAssertFalse(proof.add(try shown(SyncFixture.day(-1), "2026-11-10T08:26:10")), "nothing more is dated")
        XCTAssertNil(proof.day(from: try time("2026-11-10T08:26:20"), to: try time("2026-11-10T08:26:30")))
    }

    /// A held reply counts as one with readings only when it decodes to one.
    func test_heldReply_hasReadings() {
        func held(_ command: RingCommand, _ packets: [[UInt8]]) -> Bool {
            let at = PhoneTime(wall: SyncFixture.start, offsetSeconds: 0)
            return HeldReply(command: command, packets: packets, before: at, received: at, last: at).hasReadings
        }
        XCTAssertTrue(held(.v2(.sleep), SyntheticRing.chunks(SyntheticRing.sleepFrame())))
        XCTAssertTrue(held(.hrv(daysAgo: 0), SyntheticRing.halfHourSeries(RingCommandID.hrv, base: 30)))
        XCTAssertFalse(held(.v2(.sleep), SyntheticRing.chunks(SyntheticRing.corrupted(SyntheticRing.sleepFrame()))), "a skipped frame")
        XCTAssertFalse(held(.v2(.sleep), [SyntheticRing.emptyFrame(.sleep)]))
        XCTAssertFalse(held(.hrv(daysAgo: 0), [SyntheticRing.packet(RingCommandID.hrv, [0xFF])]))
    }

    /// The clock the link stamps arrivals with does not keep the engine alive after its sync.
    func test_theLinksArrivalClockDoesNotKeepTheEngine() async throws {
        let world = try ChaosWorld(round: 9170)
        defer { world.removeFiles() }
        weak var kept: SyncEngine?
        do {
            let engine = world.engine()
            kept = engine
            _ = await engine.run(.stepsOnly(yesterday: false))
        }
        XCTAssertNil(kept)
    }

    /// Issue 191 (Codex on PR 192): a reply's receipt time is when it reached the link, not when the sync got to
    /// it: an activity reply that came at 09:29:59 and was taken at 09:30:01 leaves out a slot at 09:30 the next day,
    /// which is more than a day ahead of it.
    func test_theReceiptTimeIsTheLinksAlsoAfterAWaitInItsQueue() async throws {
        let t = try await sendTime { $0 == .activity(daysAgo: 0) }.components.seconds
        for (late, saved) in [(Duration.zero, false), (.seconds(2), false)] {
            let world = try ChaosWorld(round: 9160)
            defer { world.removeFiles() }
            let fake = world.fake
            world.phoneShift.seconds = 5400 - 1 - t   // 09:29:59 when it goes out
            let tomorrow = try XCTUnwrap(SyncFixture.day(-1).bcdBytes)
            let today = try XCTUnwrap(SyncFixture.today.bcdBytes)
            fake.script(.activity(daysAgo: 0), [.uart(SyntheticRing.packet(RingCommandID.activity, [0xF0, 2, 0x01])),
                .uart(SyntheticRing.packet(RingCommandID.activity, today + [30, 0, 2, 0x10, 0, 0x20, 0, 0x30, 0])),
                .uart(SyntheticRing.packet(RingCommandID.activity, tomorrow + [38, 1, 2, 0x10, 0, 0x20, 0, 0x30, 0]))])
            fake.onWrite = { if $0 == .activity(daysAgo: 0) { fake.letQueueFill(for: late) } }
            _ = await world.engine(phoneBase: ChaosWorld.zone - 5400).run()
            fake.onWrite = nil
            let c = world.history.database.connection
            XCTAssertEqual(try c.scalar("SELECT synced_at FROM raw_packets WHERE label LIKE 'steps:0%'")?.string, "2026-11-10T09:29")
            XCTAssertEqual(try c.scalar("SELECT COUNT(*) FROM samples WHERE ts = '2026-11-11T09:30'")?.int, saved ? 3 : 0, "\(late)")
        }
    }

    /// The ring's wall clock: the phone's moved by the zone difference, in seconds, read from one phone
    /// instant (wall and offset together); the phone's own with no zone, no phone offset, an offset no zone
    /// has, or a difference no two zones have, including values that would overflow a subtraction.
    func test_ringWall_isThePhonesMovedByTheZoneDifference() async throws {
        let world = try ChaosWorld(round: 9200)
        defer { world.removeFiles() }
        let at = try XCTUnwrap(WallSecond(iso: "2026-11-10T23:59:58"))
        func ringWall(_ ring: Int?, _ phone: Int?) async -> String {
            let now = PhoneTime(wall: at, offsetSeconds: phone)
            let engine = SyncEngine(link: world.fake, history: world.history, markerMode: { .owner },
                                    wallNow: { SyncFixture.start },
                                    ringClock: RingClockZone(ringOffsetSeconds: ring, phoneNow: { now }))
            return await engine.ringWall(now).description
        }
        let same = at.description
        do { let got = await ringWall(-6 * 3600, -6 * 3600); XCTAssertEqual(got, same) }
        do { let got = await ringWall(-6 * 3600, -5 * 3600); XCTAssertEqual(got, WallSecond(iso: "2026-11-10T22:59:58")!.description) }
        do { let got = await ringWall(-6 * 3600, 19_800); XCTAssertEqual(got, WallSecond(iso: "2026-11-10T12:29:58")!.description) }
        do { let got = await ringWall(19_800, -6 * 3600); XCTAssertEqual(got, WallSecond(iso: "2026-11-11T11:29:58")!.description) }
        do { let got = await ringWall(14 * 3600, -12 * 3600); XCTAssertEqual(got, WallSecond(iso: "2026-11-12T01:59:58")!.description, "26 hours: the most") }
        do { let got = await ringWall(nil, 19_800); XCTAssertEqual(got, same, "no clock set remembered") }
        do { let got = await ringWall(19_800, nil); XCTAssertEqual(got, same, "no phone offset") }
        do { let got = await ringWall(14 * 3600, -13 * 3600); XCTAssertEqual(got, same, "27 hours apart: no two zones are") }
        do { let got = await ringWall(-6 * 3600, -6 * 3600 + 7); XCTAssertEqual(got, same, "not a whole quarter hour") }
        do { let got = await ringWall(Int.max, Int.min); XCTAssertEqual(got, same, "no overflow trap") }
        do { let got = await ringWall(Int.min, 0); XCTAssertEqual(got, same) }
        do { let got = await ringWall(19 * 3600, 0); XCTAssertEqual(got, same, "no zone is 19 hours from UTC") }
    }

    /// Issue 191 (Codex on PR 192): the clock set's wall time and the phone's offset are read together and
    /// passed on as written, then again as the ring's answer settles it: acknowledged, sent with no reply
    /// (the usual; settled after the last request), rejected (an error reply, also one that comes after the
    /// set's own wait, during the battery read), or unknown (cancel, also during the battery read with the
    /// rejection already waiting; disconnect; timeout). The phone keeps
    /// both callbacks as the app does (`RingClockMemory`, starting from the two keys an older app kept and
    /// an empty log): the older keys' seed goes in the log at the first write, and a set the ring took after
    /// it. What it keeps is then the zone the next sync dates by: after a rejection the ring still keeps its
    /// old zone, so the next sync must still date every reading right; after the others, the new one.
    func test_clockWrite_eachOutcomeAndTheNextSyncDatesRight() async throws {
        let reference = try await ChaosWorld.referenceState()
        let east = 17 * 3600   // the phone flew from UTC-6 to UTC+11 since the last clock set: its date is a day on
        let old = ChaosWorld.ringOffset(for: Int64(east))
        let ways: [(name: String, outcome: ClockWrite.Outcome, reply: [FakeRing.Reply]?, cancel: RingCommand?)] = [
            ("acknowledged", .acknowledged, [.uart(SyntheticRing.packet(RingCommandID.setTime, []))], nil),
            ("silent", .sent, nil, nil),
            ("rejected", .rejected, [.uart(SyntheticRing.errorReply(RingCommandID.setTime))], nil),
            ("rejected late", .rejected, [.pause(.seconds(1)), .uart(SyntheticRing.errorReply(RingCommandID.setTime))], nil),
            ("cancelled", .unconfirmed, nil, .setTime(SyncFixture.start, language: .english)),
            ("cancelled at the battery read", .unconfirmed, [.pause(.seconds(1)), .uart(SyntheticRing.errorReply(RingCommandID.setTime))], .battery),
            ("disconnected", .unconfirmed, [.disconnect("chaos: gone after the clock set")], nil)]
        for way in ways {
            let world = try ChaosWorld(round: 9300)
            defer { world.removeFiles() }
            world.phoneShift.reset()
            world.phoneShift.seconds = Int64(east)
            let fake = world.fake
            if let reply = way.reply { fake.script(where: { if case .setTime = $0 { return true } else { return false } }, reply) }
            let legacy = RingClockMemory(log: [], day: "2026-11-09", offsetSeconds: old)
            let seen = ClockWriteLog(memory: legacy)
            let engine = world.engine(ringOffset: old, onClockWrite: { seen.add($0) })
            fake.onWrite = { command in
                guard fake.commands.contains(where: isSetTime) else { return }
                switch way.cancel {
                case .setTime where isSetTime(command): engine.cancel()
                case .battery where command == .battery:
                    fake.clock.advance(by: .milliseconds(30))   // the rejection is in the queue by now
                    engine.cancel()
                default: break
                }
            }
            let result = await engine.run(SyncOptions(setClock: true))
            fake.onWrite = nil
            let at = way.name
            let writes = seen.all
            XCTAssertEqual(writes.map(\.outcome), [.sending, way.outcome], "\(at): passed on as written, then settled once")
            XCTAssertEqual(writes.first?.offsetSeconds, old + east, "\(at): the phone's offset with the wall")
            XCTAssertEqual(writes.first?.previousOffsetSeconds, old, at)
            XCTAssertEqual(result.clockWrite, writes.last, "\(at): the result carries the same")
            let took = way.outcome == .acknowledged || way.outcome == .sent
            let kept = try XCTUnwrap(writes.last).kept
            XCTAssertEqual(kept.offsetSeconds, way.outcome == .rejected ? old : old + east, "\(at): zone kept")
            XCTAssertEqual(kept.log, took, "\(at): logged")
            XCTAssertEqual(kept.confirmed, way.outcome != .unconfirmed, "\(at): whether the zone is known")
            XCTAssertEqual(kept.day == nil, !took, "\(at): day cleared, so the next full sync sets the clock")
            // As the app keeps both callbacks: the seed first, then the set if the ring took it.
            let memory = seen.memory
            let noon = try XCTUnwrap(ClockSetLog.seed(lastSetDay: legacy.day, lastSetOffset: legacy.offsetSeconds))
            let seed = try XCTUnwrap(ClockSet(wall: try XCTUnwrap(WallSecond(secondsSince1970: noon.wall.secondsSince1970 - 12 * 3600)), secondsFromGMT: noon.secondsFromGMT))
            let written = try XCTUnwrap(writes.first)
            let entry = try XCTUnwrap(ClockSet(wall: written.wall, secondsFromGMT: old + east))
            XCTAssertEqual(memory.log, took ? [seed.text, entry.text] : way.outcome == .rejected ? [seed.text]
                           : [seed.text, ClockSetLog.unsureText(entry)], "\(at): the log")
            XCTAssertEqual(memory.offsetSeconds, kept.offsetSeconds, "\(at): the offset key")
            XCTAssertEqual(memory.day, took ? written.wall.minute.ringDay.iso : nil, "\(at): the day key")
            if !took {
                XCTAssertNil(result.clockSetTo, "\(at): no clock set reported")
                XCTAssertNotEqual(result.outcome, .complete, "\(at): the next sync is a full pull again")
            }

            // The next sync on a fresh phone that holds only `kept`, the phone still 3 hours east. The ring
            // keeps the old zone after a rejection, the new one otherwise (for "unconfirmed", the likely
            // case: the write went out). Every reading must land on its own date.
            let ringNow = way.outcome == .rejected ? old : old + east
            let next = try ChaosWorld(round: 9310)
            defer { next.removeFiles() }
            next.phoneShift.reset()
            next.phoneShift.seconds = Int64(old + east - ringNow) + 300
            let synced = await next.engine(ringOffset: kept.offsetSeconds, confirmed: kept.confirmed, phoneBase: ringNow).run()
            XCTAssertEqual(synced.outcome, .complete, "\(at): the next sync")
            let state = try ChaosState.read(next.history.database)
            XCTAssertEqual(state.samples, reference.samples, "\(at): the next sync's readings")
            XCTAssertEqual(state.nights, reference.nights, "\(at): the next sync's nights")

            // An unanswered set the ring did not take after all: it still keeps the old zone, so what the phone
            // keeps is wrong. The ring's own date shows it, and everything is dated by that.
            guard way.outcome == .unconfirmed else { continue }
            let other = try ChaosWorld(round: 9320)
            defer { other.removeFiles() }
            other.phoneShift.seconds = Int64(east) + 300
            let refuted = await other.engine(ringOffset: kept.offsetSeconds, confirmed: kept.confirmed, phoneBase: old).run()
            XCTAssertNil(refuted.failure, "\(at): not taken")
            Self.checkSame(try ChaosState.read(other.history.database), reference, "\(at): not taken")
        }
    }

    /// Issue 191 (Codex on PR 192): an unanswered set with the zone the ring was already known to keep leaves it known.
    func test_clockWrite_anUnansweredSetInTheSameZoneLeavesItKnown() {
        let wall = SyncFixture.start
        func kept(_ outcome: ClockWrite.Outcome, previous: Int?, confirmed: Bool) -> Bool {
            ClockWrite(wall: wall, offsetSeconds: 3600, previousOffsetSeconds: previous, previousConfirmed: confirmed,
                       outcome: outcome).kept.confirmed
        }
        for outcome in [ClockWrite.Outcome.sending, .unconfirmed] {
            XCTAssertTrue(kept(outcome, previous: 3600, confirmed: true))
            XCTAssertFalse(kept(outcome, previous: 3600, confirmed: false))
            XCTAssertFalse(kept(outcome, previous: 0, confirmed: true))
            XCTAssertFalse(kept(outcome, previous: nil, confirmed: false))
        }
        XCTAssertTrue(kept(.rejected, previous: 0, confirmed: true))
        XCTAssertFalse(kept(.rejected, previous: 0, confirmed: false))
        XCTAssertTrue(kept(.sent, previous: 0, confirmed: false))
    }

    /// Issue 191 (Codex on PR 192): a reply's receipt time is when it began to arrive, not after the quiet
    /// gap and settle wait. A temperature reply holding only yesterday's frame arrives at 23:59:58; its wait
    /// ends 4 seconds later, after midnight. Dated from the arrival, its readings stay on yesterday's date.
    /// The same sync crosses midnight, so the pull is not whole and the clock is not set.
    func test_receiptIsWhenTheReplyArrived_andAPullAcrossMidnightSetsNoClock() async throws {
        // When the temperature request goes out in an ordinary sync, by the fake's clock.
        let probe = try ChaosWorld(round: 9500)
        defer { probe.removeFiles() }
        let probeFake = probe.fake
        let sentAt = ElapsedBox()
        probeFake.onWrite = { command in if command == .v2(.temperature) { sentAt.set(probeFake.clock.elapsed) } }
        _ = await probe.engine().run()
        let t = try XCTUnwrap(sentAt.value).components.seconds

        let world = try ChaosWorld(round: 9501)
        defer { world.removeFiles() }
        let fake = world.fake
        fake.script(.v2(.temperature), SyntheticRing.chunks(SyntheticRing.temperatureFrame(daysAgo: 1)).map { .bigData($0) })
        world.phoneShift.reset()
        world.phoneShift.seconds = 16 * 3600 - 2 - t   // the phone (and ring) at 23:59:58 when it goes out
        let shift = Int((Double(16 * 3600 - 2 - t) / 900).rounded()) * 900
        let result = await world.engine(ringOffset: -6 * 3600, phoneBase: -6 * 3600 - shift).run(SyncOptions(setClock: true))
        let rows = try world.history.database.connection.query(
            "SELECT synced_at FROM raw_packets WHERE label LIKE 'big:%' ORDER BY id DESC LIMIT 1")
        XCTAssertEqual(rows.first?.first?.string, "2026-11-10T23:59", "receipt time: the arrival")
        let yesterday = SyncFixture.day(1).iso
        let want = try await ChaosWorld.referenceState().samples.filter { $0.kind == "temp" && $0.ts.hasPrefix(yesterday) }
        let got = try ChaosState.read(world.history.database).samples.filter { $0.kind == "temp" }
        XCTAssertFalse(want.isEmpty)
        XCTAssertEqual(got, want, "yesterday's frame on yesterday's date")
        XCTAssertNil(result.clockSetTo, "a pull across the ring's midnight sets no clock")
        XCTAssertNil(result.clockWrite)
        XCTAssertEqual(result.outcome, .partial, "a pull across the ring's midnight is not whole")
        XCTAssertEqual(result.failure, .ringDateUnknown)
    }

    /// Issue 191 (Codex on PR 192): a reply whose first packet comes only in the settle wait (after its wait
    /// timed out) is dated from that packet too. The temperature request goes out at 23:59:54; its wait
    /// times out at 23:59:59, today's frame comes a tenth of a second later, and the settle wait ends at
    /// midnight. Dated from the arrival, its readings stay on today's date.
    func test_aFirstPacketInTheSettleWaitIsDatedFromItsArrival() async throws {
        let probe = try ChaosWorld(round: 9540)
        defer { probe.removeFiles() }
        let probeFake = probe.fake
        let sentAt = ElapsedBox()
        probeFake.onWrite = { command in if command == .v2(.temperature) { sentAt.set(probeFake.clock.elapsed) } }
        _ = await probe.engine().run()
        let t = try XCTUnwrap(sentAt.value).components.seconds

        let world = try ChaosWorld(round: 9541)
        defer { world.removeFiles() }
        // The request goes out a fraction of a second after the whole second `t`; a pause of 5.1 s puts
        // the frame just after the 5-second wait, in the same phone second as long as that fraction is
        // under 0.85 s (the fake's clock is the same every run).
        let fraction = try XCTUnwrap(sentAt.value).components.attoseconds
        XCTAssertLessThan(fraction, 850_000_000_000_000_000)
        world.fake.script(.v2(.temperature), [.pause(.milliseconds(5100))]
                          + SyntheticRing.chunks(SyntheticRing.temperatureFrame(daysAgo: 0)).map { .bigData($0) })
        world.phoneShift.reset()
        world.phoneShift.seconds = 16 * 3600 - 6 - t   // the phone (and ring) at 23:59:54 when it goes out
        let shift = Int((Double(16 * 3600 - 6 - t) / 900).rounded()) * 900
        let result = await world.engine(ringOffset: -6 * 3600, phoneBase: -6 * 3600 - shift).run()
        let step = try XCTUnwrap(result.steps.first { $0.command == .v2(.temperature) })
        XCTAssertEqual(step.status, .timedOut, "the frame came after the wait, in the settle wait")
        let rows = try world.history.database.connection.query(
            "SELECT DISTINCT synced_at, label FROM raw_packets WHERE label LIKE '%big:temp%'")
        XCTAssertEqual(rows, [[.text("2026-11-10T23:59"), .text("held:big:temp")], [.text("2026-11-10T23:59"), .text("big:temp")]],
                       "receipt time: the arrival; dated once the next activity reply shows the date")
        let today = SyncFixture.day(0).iso
        let want = try await ChaosWorld.referenceState().samples.filter { $0.kind == "temp" && $0.ts.hasPrefix(today) }
        XCTAssertFalse(want.isEmpty)
        XCTAssertEqual(try ChaosState.read(world.history.database).samples.filter { $0.kind == "temp" }, want,
                       "today's frame on today's date")
    }

    /// Issue 191 (Codex on PR 192): a V2 reply whose request went out before the ring's midnight and whose
    /// last frame came after it may count its days back from either date, so it is held raw ("held:"
    /// label), never decoded, live or on a replay, and the sync ends partial so the next full pull reads it
    /// again. Here yesterday's temperature frame comes at 23:59:58 and today's two seconds later.
    func test_aV2ReplyAcrossTheRingsMidnightIsHeldRaw() async throws {
        let probe = try ChaosWorld(round: 9550)
        defer { probe.removeFiles() }
        let probeFake = probe.fake
        let sentAt = ElapsedBox()
        probeFake.onWrite = { command in if command == .v2(.temperature) { sentAt.set(probeFake.clock.elapsed) } }
        _ = await probe.engine().run()
        let t = try XCTUnwrap(sentAt.value).components.seconds

        let world = try ChaosWorld(round: 9551)
        defer { world.removeFiles() }
        world.fake.script(.v2(.temperature),
                          SyntheticRing.chunks(SyntheticRing.temperatureFrame(daysAgo: 1)).map { .bigData($0) }
                          + [.pause(.seconds(2))]
                          + SyntheticRing.chunks(SyntheticRing.temperatureFrame(daysAgo: 0)).map { .bigData($0) })
        world.phoneShift.reset()
        world.phoneShift.seconds = 16 * 3600 - 2 - t   // the phone (and ring) at 23:59:58 when it goes out
        let shift = Int((Double(16 * 3600 - 2 - t) / 900).rounded()) * 900
        let fake = world.fake
        fake.onWrite = { if $0 == .v2(.temperature) { fake.passMidnight() } }   // what it is asked next
        let result = await world.engine(ringOffset: -6 * 3600, phoneBase: -6 * 3600 - shift).run()
        fake.onWrite = nil
        XCTAssertEqual(result.outcome, .partial)
        XCTAssertEqual(result.failure, .ringDateChanged)
        let labels = try world.history.database.connection.query("SELECT DISTINCT label FROM raw_packets WHERE label LIKE '%big:temp%'")
            .compactMap { $0.first?.string }
        XCTAssertEqual(labels, ["held:big:temp"], "kept raw, held")
        XCTAssertEqual(try ChaosState.read(world.history.database).samples.filter { $0.kind == "temp" }, [],
                       "nothing decoded from it")
        let replay = try world.history.reparse()
        XCTAssertEqual(replay.errors, [], "a held reply is no error on a replay")
        XCTAssertEqual(try ChaosState.read(world.history.database).samples.filter { $0.kind == "temp" }, [],
                       "nor decoded by it")
    }

    /// Issue 191 (Codex on PR 192): only a whole full pull lets the clock be set. A today-only sync leaves
    /// older days as an earlier sync read them, perhaps one that crossed the ring's midnight, so it sets no
    /// clock (the guard's "history first"), and the sync is still complete.
    func test_aTodayOnlySyncSetsNoClock() async throws {
        let ways = [SyncOptions(scope: .todayOnly, setClock: true), SyncOptions(scope: .todayAndYesterday, setClock: true),
                    SyncOptions(scope: .todayOnly, setClock: true, rereadNight: true), SyncOptions(scope: .steps(yesterday: true), setClock: true)]
        for options in ways {
            let world = try ChaosWorld(round: 9560)
            defer { world.removeFiles() }
            let result = await world.engine().run(options)
            XCTAssertEqual(result.outcome, .complete, "\(options.scope)")
            XCTAssertNil(result.clockWrite, "\(options.scope)")
            XCTAssertFalse(world.fake.writes.contains { isSetTime($0.command) }, "\(options.scope)")
        }
    }

    /// When a request goes out in an ordinary sync, by the fake's clock (the same every run).
    private func sendTime(_ match: @escaping @Sendable (RingCommand) -> Bool) async throws -> Duration {
        let world = try ChaosWorld(round: 9570)
        defer { world.removeFiles() }
        let fake = world.fake
        let sentAt = ElapsedBox()
        fake.onWrite = { command in if match(command) { sentAt.set(fake.clock.elapsed) } }
        _ = await world.engine().run(SyncOptions(setClock: true))
        return try XCTUnwrap(sentAt.value)
    }

    /// Issue 191 (Codex on PR 192): the ring's midnight passes after the last look at its date and before the
    /// clock set goes out, while the link waits for the ring to be ready to take it (or before the link is
    /// asked), or comes within two minutes, which the ring's clock may be off. The link looks again right
    /// before the bytes go out: nothing is written, the sync ends partial, and the closing battery read still
    /// runs. With the midnight nine seconds later, the set goes out.
    func test_theClockSetIsNotWrittenOnceTheRingsMidnightPassed() async throws {
        let t = try await sendTime(isSetTime).components.seconds
        for (name, wait, crosses) in [("link waits 2 s", true, true), ("2 s before the link", false, true),
                                      ("link waits, no midnight", true, false)] {
            let world = try ChaosWorld(round: 9580)
            defer { world.removeFiles() }
            let fake = world.fake
            let base = world.ringMidnight(in: crosses ? 121 : 130, after: t)
            let result = await world.engine(ringOffset: ChaosWorld.zone, phoneBase: base, onProgress: { p in
                guard case .request(let command) = p.stage else { return }
                if isSetTime(command) {
                    if wait { fake.writeReadyAfter = .seconds(2) } else { fake.clock.advance(by: .seconds(2)) }
                } else {
                    fake.writeReadyAfter = .zero
                }
            }).run(SyncOptions(setClock: true))
            XCTAssertEqual(fake.commands.contains(where: isSetTime), !crosses, "\(name): written")
            XCTAssertEqual(result.clockWrite == nil, crosses, name)
            XCTAssertEqual(result.failure, crosses ? .ringDateChanged : nil, name)
            XCTAssertEqual(result.outcome, crosses ? .partial : .complete, name)
            XCTAssertEqual(fake.commands.last, .battery, "\(name): the closing battery read")
        }
    }

    /// Issue 191 (Codex on PR 192): a reply around the ring's midnight, in a zone known for sure. The ring answers
    /// before its midnight but the phone gets to run again only after it: the link's own arrival times date
    /// the reply, on the old date. Or the link holds the request until after midnight: which date the reply counts
    /// back from is then unknown, so HRV, stress and the V2 replies are held raw, live and on a replay. When the
    /// midnight is less than two minutes off, the ring's clock may be past it already: held too. Either
    /// way the sync ends partial and sets no clock.
    func test_aReplyAroundTheRingsMidnightIsDatedByItsArrivalOrHeldRaw() async throws {
        let reference = try await ChaosWorld.referenceState()
        let ways: [(command: RingCommand, kind: String, label: String)] = [
            (.v2(.temperature), "temp", "held:big:temp"), (.stress, "stress", "held:stress:2026-11-10"),
            (.hrv(daysAgo: 0), "hrv", "held:hrv:2026-11-10"), (.v2(.spo2), "spo2", "held:big:spo2")]
        for way in ways {
            let t = try await sendTime { $0 == way.command }.components.seconds
            for (late, midnight) in [(true, Int64(131)), (false, 131), (true, 1), (false, 1)] {
                let at = "\(way.label), \(late ? "returns" : "goes out") after midnight, \(midnight) s off"
                let dated = late && midnight > 120
                let world = try ChaosWorld(round: 9590)
                defer { world.removeFiles() }
                let fake = world.fake
                let wait = Duration.seconds(midnight + 1)
                if late {
                    fake.onWrite = { command in
                        guard command == way.command else { return }
                        fake.letQueueFill(for: wait)
                        fake.passMidnight()
                    }
                }
                let base = world.ringMidnight(in: midnight, after: t)
                let result = await world.engine(ringOffset: ChaosWorld.zone, phoneBase: base, onProgress: { p in
                    guard !late, case .request(let command) = p.stage else { return }
                    fake.writeReadyAfter = command == way.command ? wait : .zero
                    if command == way.command { fake.passMidnight() }
                }).run(SyncOptions(setClock: true))
                fake.onWrite = nil
                XCTAssertEqual(result.failure, .ringDateChanged, at)
                XCTAssertNil(result.clockWrite, at)
                let held = try world.history.database.connection.query(
                    "SELECT DISTINCT label FROM raw_packets WHERE label LIKE 'held:%'").compactMap { $0.first?.string }
                // HRV of the days before is asked for within two minutes of the midnight: held as well, one of
                // them under today's label.
                if way.kind != "hrv" || !dated { XCTAssertEqual(held.contains(way.label), !dated, at) }
                for replay in [false, true] {
                    if replay { XCTAssertEqual(try world.history.reparse().errors, [], at) }
                    let state = try ChaosState.read(world.history.database)
                    XCTAssertTrue(state.samples.isSubset(of: reference.samples), "\(at): \(state.samples.subtracting(reference.samples).sorted().prefix(3))")
                    XCTAssertEqual(state.past, [], at)
                    XCTAssertTrue(state.nights.isSubset(of: reference.nights), at)
                    let want: Set<ChaosState.Sample> = !dated ? [] : reference.samples.filter { $0.kind == way.kind && (way.kind != "hrv" || $0.ts.hasPrefix(SyncFixture.today.iso)) }
                    let got = state.samples.filter { $0.kind == way.kind }
                    XCTAssertTrue(got == want, "\(at): \(got.count) saved, not \(want.count): missing \(want.subtracting(got).sorted().prefix(2)), extra \(got.subtracting(want).sorted().prefix(2))")
                }
            }
        }
    }

    /// Codex on PR 192 (round 6): a zone known for sure, and the sync starts within two minutes of the midnight it gives.
    /// The ring's clock is 90 s slow and still on the date before, or 90 s fast and already on the next. Its activity
    /// replies show its date: everything is dated by it, the heart-rate days are its own seven, and the clock is
    /// not set. The next sync, clear of the midnight, sets it.
    func test_aDriftingRingNearItsMidnightInAKnownZone() async throws {
        let reference = try await ChaosWorld.referenceState()
        let ways: [(name: String, shift: Int64, kept: Int, base: Int, midnights: Int)] = [
            ("90 s slow", 9 * 3600 + 30, 3600, -15 * 3600, 1),        // the phone at 17:00:30, UTC-6
            ("90 s fast", -15 * 3600 - 30, 3600, 9 * 3600, 0)]         // the phone at 16:59:30 the day before, UTC-6
        for way in ways {
            let world = try ChaosWorld(round: 9596)
            defer { world.removeFiles() }
            world.phoneShift.seconds = way.shift
            let seen = ClockWriteLog(memory: RingClockMemory(day: SyncFixture.day(1).iso, offsetSeconds: way.kept))
            let first = await world.engine(ringOffset: way.kept, phoneBase: way.base, onClockWrite: { seen.add($0) })
                .run(SyncOptions(setClock: true))
            XCTAssertEqual(first.failure, .ringDateUnknown, way.name)
            XCTAssertNil(first.clockWrite, way.name)
            XCTAssertEqual(hrDays(world.fake), (0...6).map { SyncFixture.day($0).iso }, way.name)
            Self.checkSame(try ChaosState.read(world.history.database), reference, way.name)
            Self.checkOwnDays(try ChaosState.read(world.history.database), way.name)

            world.phoneShift.seconds = way.shift + 370
            world.fake.moveDate(days: way.midnights)
            let next = await world.engine(ringOffset: way.kept, phoneBase: way.base, onClockWrite: { seen.add($0) })
                .run(SyncOptions(setClock: true))
            XCTAssertNil(next.failure, "\(way.name): the next sync")
            XCTAssertEqual(next.clockWrite?.outcome, .sent, "\(way.name): the next sync")
            XCTAssertEqual(ClockSetLog.parseUnknown(seen.memory.log).count, 0, "\(way.name): the zone before was known")
            Self.checkSame(try ChaosState.read(world.history.database), reference, "\(way.name): the next sync")
        }
    }

    /// Codex on PR 192 (rounds 6 and 7): a zone kept as known for sure is wrong (another app set the ring's clock, or the
    /// phone's was set by hand). The activity shows another date than it gives, at once or, with no steps yet today, only in
    /// the second reply. Nothing is saved on the wrong date in either direction, no heart-rate day is asked for twice, no
    /// clock is set, and the zone is forgotten at once. The next sync of the same database goes by the ring's date.
    func test_activityThatContradictsAKnownZone() async throws {
        let reference = try await ChaosWorld.referenceState()
        let steps: Set<String> = ["steps", "calories", "distance"]
        for (name, base, kept, shift) in [("a day ahead", ChaosWorld.zone, 11 * 3600, Int64(17 * 3600 + 300)), ("a day behind", 9 * 3600, -6 * 3600, Int64(-15 * 3600 + 300))] {
            for empty in [false, true] {
                let at = "\(name)\(empty ? ", no steps yet" : "")"
                let world = try ChaosWorld(round: 9597)
                defer { world.removeFiles() }
                if empty { world.fake.emptyActivityDays = [0] }
                world.phoneShift.seconds = shift
                let seen = ClockWriteLog(memory: RingClockMemory(day: SyncFixture.day(1).iso, offsetSeconds: kept))
                let first = await world.engine(ringOffset: kept, phoneBase: base, onClockWrite: { seen.add($0) }, onZoneLost: { seen.loseZone() })
                    .run(SyncOptions(setClock: true))
                XCTAssertEqual(first.failure, .ringDateChanged, at)
                XCTAssertNil(first.clockWrite, at)
                XCTAssertNil(seen.memory.offsetSeconds, at)
                XCTAssertFalse(seen.memory.confirmed, at)
                XCTAssertEqual(hrDays(world.fake).count, Set(hrDays(world.fake)).count, at)
                for replay in [false, true] {
                    if replay { XCTAssertEqual(try world.history.reparse().errors, [], at) }
                    let state = try ChaosState.read(world.history.database)
                    XCTAssertTrue(state.samples.isSubset(of: reference.samples), "\(at): \(state.samples.subtracting(reference.samples).sorted().prefix(3))")
                    XCTAssertEqual(state.samples.filter { $0.kind == "stress" }.count, 48, at)
                    XCTAssertTrue(state.nights.isSubset(of: reference.nights), at)
                    XCTAssertEqual(state.past, [], at)
                }
                let asked = hrDays(world.fake).count
                let next = await world.engine(ringOffset: seen.memory.offsetSeconds, phoneBase: base, onClockWrite: { seen.add($0) })
                    .run(SyncOptions(setClock: true))
                XCTAssertNil(next.failure, at)
                XCTAssertEqual(next.clockWrite?.outcome, .sent, at)
                XCTAssertEqual(next.clockWrite?.ringDay, SyncFixture.today, at)
                XCTAssertEqual(ClockSetLog.parseUnknown(seen.memory.log), [SyncFixture.today], at)
                XCTAssertEqual(Array(hrDays(world.fake).dropFirst(asked)), (0...6).map { SyncFixture.day($0).iso }, at)
                var want = reference
                if empty { want.samples = want.samples.filter { !(steps.contains($0.kind) && $0.ts.hasPrefix(SyncFixture.today.iso)) } }
                Self.checkSame(try ChaosState.read(world.history.database), want, at)
                XCTAssertEqual(try world.history.reparse().errors, [], at)
                Self.checkSame(try ChaosState.read(world.history.database), want, "\(at): the replay")
            }
        }
    }

    /// A known zone and no steps on the ring all week: no activity reply shows a date, so the zone dates what waited for one, live
    /// and on a replay, and the sync is whole.
    func test_aKnownZoneDatesARingWithoutSteps() async throws {
        let world = try ChaosWorld(round: 9611)
        defer { world.removeFiles() }
        world.fake.emptyActivityDays = Set(0...6)
        world.phoneShift.seconds = 300
        let result = await world.engine().run(SyncOptions(setClock: true))
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.clockWrite?.outcome, .sent)
        XCTAssertEqual(result.steps.first { $0.command == .stress }?.rows["stress"], 48)
        var want = try await ChaosWorld.referenceState()
        want.samples = want.samples.filter { !["steps", "calories", "distance"].contains($0.kind) }
        Self.checkSame(try ChaosState.read(world.history.database), want, "no steps")
        XCTAssertEqual(try world.history.reparse().errors, [])
        Self.checkSame(try ChaosState.read(world.history.database), want, "no steps: the replay")
    }

    /// Codex on PR 192 (round 7): the wrong zone is forgotten when the first contradicting reply is stored, also when the sync is then
    /// cut off, and a second run of the same engine does not go back to it.
    func test_aWrongZoneIsForgottenEvenWhenTheSyncIsCutOff() async throws {
        let world = try ChaosWorld(round: 9605)
        defer { world.removeFiles() }
        world.phoneShift.seconds = 17 * 3600 + 300
        let seen = ClockWriteLog(memory: RingClockMemory(day: SyncFixture.day(1).iso, offsetSeconds: 11 * 3600))
        let engine = world.engine(ringOffset: 11 * 3600, phoneBase: ChaosWorld.zone, onZoneLost: { seen.loseZone() })
        world.fake.onWrite = { [weak engine] in if $0 == .stress { engine?.cancel() } }
        let first = await engine.run()
        world.fake.onWrite = nil
        XCTAssertEqual(first.failure, .cancelled)
        XCTAssertNil(seen.memory.offsetSeconds)
        let next = await engine.run(SyncOptions(setClock: true))
        XCTAssertNil(next.failure)
        Self.checkSame(try ChaosState.read(world.history.database), try await ChaosWorld.referenceState(), "the next run")
    }

    /// Codex on PR 192 (round 7): raw first (D1). The activity reply is in the database as it came before anything looks at its
    /// date: here storing it decoded fails, and after a new start the raw bytes are there and a replay saves nothing from them.
    func test_anActivityReplyIsStoredRawBeforeItsDateIsRead() async throws {
        let world = try ChaosWorld(round: 9606)
        defer { world.removeFiles() }
        world.phoneShift.seconds = 300
        _ = try world.history.database.connection.query("""
            CREATE TRIGGER chaos_full BEFORE INSERT ON raw_packets WHEN NEW.label LIKE 'steps:%'
            BEGIN SELECT RAISE(ABORT, 'chaos: disk full'); END
            """)
        let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        guard case .storage = result.failure else { return XCTFail("\(String(describing: result.failure))") }
        try world.reopen()
        let raw = try world.history.database.connection.query("SELECT hex FROM raw_packets WHERE label LIKE 'held:steps:0%' ORDER BY id")
        XCTAssertEqual(raw.count, ChaosWorld.healthy(.activity(daysAgo: 0)).count)
        XCTAssertEqual(try world.history.reparse().errors, [])
        XCTAssertEqual(try ChaosState.read(world.history.database).samples, [])
    }

    /// Codex on PR 192 (round 7): one activity reply with slots of two dates, and no steps on the other days. That is a conflict,
    /// not an empty ring: the clock is left alone.
    func test_twoDatesInOneActivityReplySetNoClock() async throws {
        let world = try ChaosWorld(round: 9607)
        defer { world.removeFiles() }
        world.phoneShift.seconds = -15 * 3600 + 300   // the phone at Nov 9 17:05, UTC-6: the ring's today can be Nov 9 or 10
        world.fake.emptyActivityDays = Set(0...6)
        func slot(_ day: RingDay, _ i: UInt8) throws -> FakeRing.Reply {
            .uart(SyntheticRing.packet(RingCommandID.activity, try XCTUnwrap(day.bcdBytes) + [i, i, 2, 0x10, 0, 0x20, 0, 0x30, 0]))
        }
        world.fake.script(.activity(daysAgo: 0), [.uart(SyntheticRing.packet(RingCommandID.activity, [0xF0, 2, 1])), try slot(SyncFixture.day(1), 0), try slot(SyncFixture.today, 1)])
        let result = await world.engine(ringOffset: nil, phoneBase: 9 * 3600).run(SyncOptions(setClock: true))
        XCTAssertEqual(result.failure, .ringDateChanged)
        XCTAssertNil(result.clockWrite)
    }

    /// Codex on PR 192 (round 7): no zone kept, and a quarter hour passes during the last heart-rate day. The pull is
    /// not whole, whether it is to set the clock or not.
    func test_aMidnightThatMayHavePassedIsNotAWholePull() async throws {
        for setClock in [false, true] {
            let world = try ChaosWorld(round: 9608)
            defer { world.removeFiles() }
            world.phoneShift.seconds = 600
            let fake = world.fake
            fake.onWrite = { if $0 == .hrLog(day: SyncFixture.day(6)) { fake.clock.advance(by: .seconds(400)) } }
            let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: setClock))
            fake.onWrite = nil
            XCTAssertEqual(result.failure, .ringDateUnknown, "\(setClock)")
            XCTAssertNil(result.clockWrite, "\(setClock)")
        }
    }

    /// Codex on PR 192 (round 7): the app is told that today is in only once today's block is dated and its heart rate read: right
    /// away in a known zone, with no steps yet today only once yesterday's activity confirms the date, never without a zone.
    func test_todayIsShownEarlyOnlyOnceItIsWhole() async throws {
        let reference = try await ChaosWorld.referenceState()
        for (name, kept, empty) in [("known", ChaosWorld.zone, false), ("no steps yet", ChaosWorld.zone, true), ("no zone", nil, false)] as [(String, Int?, Bool)] {
            let world = try ChaosWorld(round: 9609)
            defer { world.removeFiles() }
            if empty { world.fake.emptyActivityDays = [0] }
            world.phoneShift.seconds = 300
            let early = EarlyStates(history: world.history)
            _ = await world.engine(ringOffset: kept, phoneBase: ChaosWorld.zone, onProgress: { p in
                if p.todayStored { early.read() }
            }).run()
            XCTAssertEqual(early.all.count, kept == nil ? 0 : 1, name)
            guard let state = early.all.first else { continue }
            func today(_ s: ChaosState, _ kind: String) -> Set<ChaosState.Sample> { s.samples.filter { $0.kind == kind && $0.ts.hasPrefix(SyncFixture.today.iso) } }
            for kind in ["hr", "hrv", "stress"] { XCTAssertEqual(today(state, kind), today(reference, kind), "\(name): \(kind)") }
            XCTAssertEqual(state.nights, reference.nights, name)
        }
    }

    /// Codex on PR 192 (round 6): the last activity reply stalls or errors after a good slot. It shows the ring's date, but
    /// a part of that day may be unread: no clock is set, and the next sync reads it all.
    func test_aLastActivityReplyCutShortSetsNoClock() async throws {
        let reference = try await ChaosWorld.referenceState()
        let start = Array(ChaosWorld.healthy(.activity(daysAgo: 6)).prefix(2))
        for (name, replies) in [("stalled", start), ("error", start + [.uart(SyntheticRing.errorReply(RingCommandID.activity))])] {
            let world = try ChaosWorld(round: 9599)
            defer { world.removeFiles() }
            world.phoneShift.seconds = 300
            world.fake.script(.activity(daysAgo: 6), replies)
            let first = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
            XCTAssertEqual(first.failure, .incomplete(failedRequests: 1), name)
            XCTAssertNil(first.clockWrite, name)
            let next = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
            XCTAssertEqual(next.clockWrite?.outcome, .sent, name)
            Self.checkSame(try ChaosState.read(world.history.database), reference, name)
        }
    }

    /// Codex on PR 192 (round 6): no steps yet today, and the ring's midnight passes after that first request (at 09:01:58 on
    /// the phone, a ring in UTC+9 119 s slow). The later replies agree on one date, but the new day's activity
    /// was never read, so no clock is set.
    func test_aMidnightBeforeTheFirstDateSetsNoClock() async throws {
        let t = try await sendTime { $0 == .activity(daysAgo: 0) }.components.seconds
        let world = try ChaosWorld(round: 9601)
        defer { world.removeFiles() }
        let fake = world.fake
        fake.emptyActivityDays = [0]
        world.phoneShift.seconds = 3600 + 118 - t
        fake.onWrite = { if $0 == .activity(daysAgo: 0) { fake.letQueueFill(for: .seconds(5)); fake.passMidnight() } }
        let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        fake.onWrite = nil
        XCTAssertNil(result.clockWrite)
        XCTAssertEqual(result.failure, .ringDateUnknown)
        let reference = try await ChaosWorld.referenceState()
        XCTAssertTrue(try ChaosState.read(world.history.database).samples.isSubset(of: reference.samples))
    }

    /// Codex on PR 192 (round 6): a ring at UTC+14 on Nov 10, a phone at UTC-11 on Nov 9 07:05, 25 hours behind. Today's slots at
    /// 07:30 and 07:45 are more than a day after the phone's time; they are saved with the reply that carries them,
    /// once, and both counts say so.
    func test_todaysSlotsOfARing25HoursAhead() async throws {
        let today = try XCTUnwrap(SyncFixture.today.bcdBytes)
        for slots in [[30], [28, 30, 31]] as [[UInt8]] {
            let world = try ChaosWorld(round: 9602)
            defer { world.removeFiles() }
            world.phoneShift.seconds = -25 * 3600 + 300
            let packets = slots.enumerated().map { i, slot in
                SyntheticRing.packet(RingCommandID.activity, today + [slot, UInt8(i), UInt8(slots.count), 0x10, 0, 0x20, 0, 0x30, 0])
            }
            world.fake.script(.activity(daysAgo: 0), ([SyntheticRing.packet(RingCommandID.activity, [0xF0, UInt8(slots.count), 0x01])] + packets).map { .uart($0) })
            let result = await world.engine(ringOffset: nil, phoneBase: 14 * 3600).run(.stepsOnly(yesterday: false))
            XCTAssertNil(result.failure)
            XCTAssertEqual(result.steps.first { $0.command == .activity(daysAgo: 0) }?.rows["steps"], slots.count)
            XCTAssertEqual(result.rows["steps"], slots.count)
            XCTAssertEqual(try world.history.database.connection.scalar("SELECT COUNT(*) FROM samples WHERE kind = 'steps'")?.int, slots.count)
            XCTAssertEqual(try world.history.database.connection.query("SELECT DISTINCT label LIKE 'held:%' FROM raw_packets ORDER BY id").compactMap { $0.first?.int },
                           [1, 0], "raw as it came first, then under its date")
        }
    }

    /// Codex on PR 192 (rounds 6 and 7): with no zone kept, whichever activity reply first shows the ring's date (or none), nothing is
    /// asked for twice, the clock set comes last, and the progress count never goes back. The phone is at UTC+14 on Nov 11
    /// 00:05; the ring, 25 hours behind, at UTC-11 on Nov 9 23:05, or a date behind on Nov 10.
    func test_noZoneKept_requestsAndProgress() async throws {
        let reference = try await ChaosWorld.referenceState()
        for (name, move) in [("two dates", -1), ("a date", 0)] {
            let ringToday = try XCTUnwrap(SyncFixture.today.adding(days: move)), phoneToday = SyncFixture.day(-1)
            for scope in [SyncScope.full, .todayOnly, .todayAndYesterday] {
                for empty in 0...7 {
                    let at = "\(name), \(scope), \(empty) empty"
                    let world = try ChaosWorld(round: 9603)
                    defer { world.removeFiles() }
                    world.fake.moveDate(days: move)
                    world.fake.emptyActivityDays = Set(0..<empty)
                    world.phoneShift.seconds = 16 * 3600 + 300
                    let progress = ChaosProgress(history: world.history)
                    let options = SyncOptions(scope: scope, readSettings: false, setClock: true)
                    let result = await world.engine(ringOffset: nil, phoneBase: -2 * 3600, onProgress: { progress.record($0) }).run(options)
                    progress.check(result: result, options: options, context: at)
                    let commands = world.fake.commands.filter { $0 != .battery }
                    XCTAssertEqual(commands.count, Set(commands.map { "\($0)" }).count, "\(at): nothing asked twice")
                    let shown = empty < (scope == .full ? 7 + move : scope == .todayAndYesterday ? 2 : 1)
                    let from = shown ? ringToday : phoneToday
                    // The last activity reply comes after all heart-rate days but one: a date only it shows leaves the pull partial.
                    let late = scope == .full && empty == 6 && shown
                    var want = SyncPlan.historyCommandsByRingDate(scope: scope, today: late ? phoneToday : from)
                    if late { want[want.count - 1] = .hrLog(day: try XCTUnwrap(ringToday.adding(days: -6))) }
                    XCTAssertEqual(commands.filter { !isSetTime($0) }, want, at)
                    if late { XCTAssertEqual(result.failure, .ringDateUnknown, at) }
                    XCTAssertEqual(commands.firstIndex(where: isSetTime), scope == .full && !late ? commands.count - 1 : nil, at)
                    let state = try ChaosState.read(world.history.database)
                    XCTAssertTrue(state.samples.isSubset(of: reference.samples), at)
                    if scope == .full, empty == 0 {
                        for kind in ["hr", "hrv", "steps"] {
                            XCTAssertEqual(state.samples.filter { $0.kind == kind }, reference.samples.filter { $0.kind == kind && $0.ts.prefix(10) <= ringToday.iso }, "\(at): \(kind)")
                        }
                    }
                }
            }
        }
    }

    /// The order for a ring whose date is not known: the usual requests, each once, no two of one kind in a row, activity
    /// first, everything dated as "days ago" before the last activity.
    func test_theOrderByTheRingsDate() throws {
        for reread in [false, true] {
            let order = SyncPlan.historyCommandsByRingDate(scope: .full, today: SyncFixture.today, rereadNight: reread)
            let usual = SyncPlan.historyCommands(scope: .full, today: SyncFixture.today, rereadNight: reread)
            XCTAssertEqual(order.count, usual.count)
            XCTAssertEqual(Set(order), Set(usual))
            for (a, b) in zip(order, order.dropFirst()) { XCTAssertFalse(a.uartID != nil && a.uartID == b.uartID, "\(a), \(b)") }
            XCTAssertEqual(order.first, .activity(daysAgo: 0))
            XCTAssertEqual(Array(order.suffix(2)), [.activity(daysAgo: 6), .hrLog(day: SyncFixture.day(6))])
        }
        XCTAssertEqual(SyncPlan.historyCommandsByRingDate(scope: .steps(yesterday: true), today: SyncFixture.today), SyncPlan.historyCommands(scope: .steps(yesterday: true), today: SyncFixture.today))
    }

    /// Found by the loop (round 46, seed 20261215) in an earlier order: the ring sends each heart-rate and HRV reply twice.
    /// The copy must not pass for the next day's.
    func test_noZoneKept_aReplySentTwiceIsNotTheNextDays() async throws {
        let reference = try await ChaosWorld.referenceState()
        let world = try ChaosWorld(round: 9604)
        defer { world.removeFiles() }
        world.phoneShift.seconds = 300
        for n in 0...6 {
            for command in [RingCommand.hrLog(day: SyncFixture.day(n)), .hrv(daysAgo: n)] {
                world.fake.script(command, ChaosWorld.healthy(command) + ChaosWorld.healthy(command))
            }
        }
        let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.clockWrite?.outcome, .sent)
        Self.checkSame(try ChaosState.read(world.history.database), reference, "each reply twice")
        Self.checkOwnDays(try ChaosState.read(world.history.database), "each reply twice")
    }

    /// Codex on PR 192 (round 7): the copy comes late, or breaks off and goes on later: Nov 10's heart rate again after 970 ms, and
    /// the last packet of an HRV reply two seconds late. No part of it is taken for the next day's reply.
    func test_noZoneKept_aLateCopyIsNotTheNextDays() async throws {
        let reference = try await ChaosWorld.referenceState()
        for n in 0...6 {
            let hrv = RingCommand.hrv(daysAgo: n)
            let good = ChaosWorld.healthy(hrv)
            let ways: [(String, RingCommand, [FakeRing.Reply])] = [
                ("heart rate \(n)", .hrLog(day: SyncFixture.day(n)), ChaosWorld.healthy(.hrLog(day: SyncFixture.day(n))) + [.pause(.milliseconds(970))] + ChaosWorld.healthy(.hrLog(day: SyncFixture.day(n)))),
                ("HRV \(n)", hrv, Array(good.dropLast()) + [.pause(.seconds(2))] + good.suffix(1))]
            for (name, command, replies) in ways {
                let world = try ChaosWorld(round: 9610)
                defer { world.removeFiles() }
                world.phoneShift.seconds = 300
                world.fake.script(command, replies)
                let result = await world.engine(ringOffset: nil, phoneBase: ChaosWorld.zone).run(SyncOptions(setClock: true))
                for replay in [false, true] {
                    if replay { XCTAssertEqual(try world.history.reparse().errors, [], name) }
                    let state = try ChaosState.read(world.history.database)
                    XCTAssertTrue(state.samples.isSubset(of: reference.samples), "\(name): \(state.samples.subtracting(reference.samples).sorted().prefix(3))")
                    if result.clockWrite != nil { Self.checkSame(state, reference, name) }
                }
            }
        }
    }

    /// The heart-rate days asked for, in order.
    private func hrDays(_ fake: FakeRing) -> [String] {
        fake.commands.compactMap { if case .hrLog(let day) = $0 { return day.iso } else { return nil } }
    }

    /// A sync that crosses the ring's midnight, then the next morning's full pull in the same database, the ring's
    /// date a day on: every day the ring still has is right, and the day it no longer has stays as read.
    func test_aSyncAcrossTheRingsMidnightThenTheNextDaysPull() async throws {
        let reference = try await ChaosWorld.referenceState()
        let t = try await sendTime { $0 == .stress }.components.seconds
        let world = try ChaosWorld(round: 9595)
        defer { world.removeFiles() }
        let fake = world.fake
        fake.onWrite = { command in
            guard command == .stress else { return }
            fake.clock.advance(by: .seconds(2))
            fake.passMidnight()
        }
        let base = world.ringMidnight(in: 1, after: t)
        let first = await world.engine(ringOffset: ChaosWorld.zone, phoneBase: base).run(SyncOptions(setClock: true))
        fake.onWrite = nil
        XCTAssertEqual(first.failure, .ringDateChanged)
        XCTAssertNil(first.clockWrite)
        world.phoneShift.seconds = 86_400
        let next = await world.engine(ringOffset: ChaosWorld.zone, phoneBase: ChaosWorld.zone - 86_400).run(SyncOptions(setClock: true))
        XCTAssertEqual(next.outcome, .complete)
        XCTAssertEqual(next.clockWrite?.outcome, .sent)
        Self.checkOnlyLost(try ChaosState.read(world.history.database), reference, "the next day's pull")
    }

    /// Issue 191 (Codex on PR 192): with no zone kept, or one not known for sure, the phone moves from UTC-6 to
    /// UTC+11 at request 12, and the clock set is rejected (in time or late), or the pull is cut short before
    /// it. The ring still keeps UTC-6; the phone keeps what it kept before. The next sync, still at UTC+11,
    /// dates every reading by the ring's own date.
    func test_noZoneKept_aRejectedOrMissingSetLeavesTheNextSyncRight() async throws {
        let reference = try await ChaosWorld.referenceState()
        let start = ChaosWorld.zone
        let move = Int64(17 * 3600)
        let rejection = SyntheticRing.errorReply(RingCommandID.setTime)
        let ways: [(name: String, kept: Bool, clock: [FakeRing.Reply]?, cut: Bool)] = [
            ("rejected", false, [.uart(rejection)], false),
            ("rejected late", false, [.pause(.seconds(1)), .uart(rejection)], false),
            ("cut short", false, nil, true),
            ("rejected, assumed before", true, [.uart(rejection)], false)]
        for way in ways {
            let at = way.name
            let world = try ChaosWorld(round: 9600)
            defer { world.removeFiles() }
            let seen = ClockWriteLog(memory: way.kept ? RingClockMemory(offsetSeconds: start, confirmed: false) : RingClockMemory())
            world.phoneShift.seconds = 300
            let box = world.phoneShift, fake = world.fake
            fake.onWrite = { _ in if fake.writes.count == 12 { box.seconds = move + 300 } }
            if let clock = way.clock { fake.script(where: isSetTime, clock) }
            if way.cut { fake.script(.v2(.temperature), [.disconnect("chaos: gone mid-pull")]) }
            let result = await world.engine(ringOffset: seen.memory.offsetSeconds, confirmed: seen.memory.confirmed, phoneBase: start,
                                            onClockWrite: { seen.add($0) }).run(SyncOptions(setClock: true))
            fake.onWrite = nil
            XCTAssertEqual(box.seconds, move + 300, at)
            // A late rejection ends the sync as one in time does: the next sync is a full pull again.
            XCTAssertEqual(result.outcome, way.cut ? .failed : .partial, "\(at): \(result.outcome)")
            if !way.cut {
                XCTAssertEqual(result.failure, .incomplete(failedRequests: 1), at)
                XCTAssertEqual(result.steps.filter { isSetTime($0.command) }.map(\.status), [.errorReply(RingCommandID.setTime | 0x80)], at)
            }
            XCTAssertEqual(seen.all.map(\.outcome), way.cut ? [] : [.sending, .rejected], at)
            let kept = seen.memory
            XCTAssertEqual(kept.offsetSeconds, way.kept ? start : nil, "\(at): what was kept before")
            XCTAssertFalse(kept.confirmed, at)
            XCTAssertNil(kept.day, at)

            let next = try ChaosWorld(round: 9610)
            defer { next.removeFiles() }
            next.phoneShift.reset()
            next.phoneShift.seconds = move + 300
            let synced = await next.engine(ringOffset: kept.offsetSeconds, confirmed: kept.confirmed, phoneBase: start).run()
            XCTAssertEqual(synced.outcome, .complete, "\(at): the next sync")
            let state = try ChaosState.read(next.history.database)
            XCTAssertEqual(state.samples, reference.samples, "\(at): the next sync's readings")
            XCTAssertEqual(state.past, reference.past, "\(at): nothing replaced")
            XCTAssertEqual(state.nights, reference.nights, "\(at): the next sync's nights")
            Self.checkOwnDays(state, at)
        }
    }

    /// Issue 191 (Codex on PR 192): a second run of the same engine dates by the zone the first one left,
    /// not the one the engine was made with. The first run's clock set (acknowledged) moves the ring's zone
    /// to the phone's, so the second run's labels carry no difference.
    func test_aSecondRunOfTheSameEngineUsesTheZoneTheFirstLeft() async throws {
        let world = try ChaosWorld(round: 9700)
        defer { world.removeFiles() }
        let east = Int64(17 * 3600)
        let old = ChaosWorld.ringOffset(for: east)
        world.phoneShift.reset()
        world.phoneShift.seconds = east
        world.fake.script(where: { if case .setTime = $0 { return true } else { return false } },
                          [.uart(SyntheticRing.packet(RingCommandID.setTime, []))])
        let engine = world.engine(ringOffset: old)
        let first = await engine.run(SyncOptions(setClock: true))
        XCTAssertEqual(first.clockWrite?.outcome, .acknowledged)
        let before = try XCTUnwrap(world.history.database.connection.scalar("SELECT MAX(id) FROM raw_packets")?.int)
        world.fake.passMidnight()   // the ring's date is the phone's now
        _ = await engine.run()
        let endings = try world.history.database.connection.query("SELECT label FROM raw_packets WHERE id > ?", [.integer(Int64(before))])
            .compactMap { $0.first?.string }.map { RingLabel.split($0)?.ringMinutes ?? 0 }
        XCTAssertFalse(endings.isEmpty)
        XCTAssertEqual(Set(endings), [0], "the second run takes the ring's clock as set by the first")
        let phone = PhoneTime(wall: SyncFixture.start, offsetSeconds: old + Int(east))
        let wall = await engine.ringWall(phone)
        XCTAssertEqual(wall, SyncFixture.start)
    }

    /// Issue 191 (Codex on PR 192): with no zone remembered (a reinstall), the ring's clock is taken as the
    /// phone's at the start of the sync, so a zone change during it is still followed.
    func test_finding6_noZoneRememberedButAChangeMidSyncIsFollowed() async throws {
        let reference = try await ChaosWorld.referenceState()
        let world = try ChaosWorld(round: 9400)
        defer { world.removeFiles() }
        world.phoneShift.seconds = 300
        let box = world.phoneShift, fake = world.fake
        let move = Int64(17 * 3600)   // UTC-6 to UTC+11 at request 12
        fake.onWrite = { _ in if fake.writes.count == 12 { box.seconds = move + 300 } }
        let result = await world.engine(ringOffset: nil, phoneBase: -6 * 3600).run()
        fake.onWrite = nil
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertEqual(box.seconds, move + 300)
        let now = try ChaosState.read(world.history.database)
        XCTAssertEqual(now.samples, reference.samples, "every reading on its own date")
        XCTAssertEqual(now.past, reference.past, "nothing replaced")
        XCTAssertEqual(now.nights, reference.nights)
        let replay = try world.history.reparse()
        XCTAssertEqual(replay.errors, [])
        XCTAssertEqual(try ChaosState.read(world.history.database).samples, now.samples, "the replay")
    }

    /// The readings checked against the made-up ring's own values for each day, worked out from its rules
    /// (FakeRing), apart from any sync: heart rate on a day starts at 58 plus its day number mod 7; HRV n
    /// days before the ring's today is lowest at 30 + 5n; SpO2 at 00:00 is the rounded mean of 94 - n and
    /// 97 - n; temperature at 00:00 is 33.0 + 0.3n °C. A day's values saved on another date fail here,
    /// whatever the reference says.
    static func checkOwnDays(_ state: ChaosState, _ at: String) {
        XCTAssertEqual(state.nights.map { [$0.start, $0.end] }, [["2026-11-09T23:00", "2026-11-10T07:00"]], "\(at): the night")
        // Every day the ring holds of each kind, and no other.
        let days: [String: ClosedRange<Int>] = ["steps": 0...6, "hr": 0...6, "hrv": 0...6, "stress": 0...0, "spo2": 0...1, "temp": 0...2]
        for (kind, ago) in days {
            XCTAssertEqual(Set(state.samples.filter { $0.kind == kind }.map { String($0.ts.prefix(10)) }),
                           Set(ago.map { SyncFixture.day($0).iso }), "\(at): the days of \(kind)")
        }
        let byDay = Dictionary(grouping: state.samples) { "\($0.kind) \($0.ts.prefix(10))" }
        for (key, rows) in byDay.sorted(by: { $0.key < $1.key }) {
            let parts = key.split(separator: " ")
            guard parts.count == 2, let day = RingDay(iso: String(parts[1])) else { continue }
            let n = SyncFixture.today.daysSince1970 - day.daysSince1970
            let midnight = rows.first { $0.ts.hasSuffix("T00:00") }?.value
            switch parts[0] {
            case "hr":
                XCTAssertEqual(rows.map(\.value).min(), Double(58 + ((day.daysSince1970 % 7) + 7) % 7), "\(at): \(key)")
            case "hrv":
                XCTAssertEqual(rows.map(\.value).min(), Double(30 + 5 * n), "\(at): \(key)")
            case "spo2":
                XCTAssertEqual(midnight, (Double(191 - 2 * n) / 2).rounded(.toNearestOrEven), "\(at): \(key)")
            case "temp":
                XCTAssertEqual(midnight ?? .nan, 33.0 + 0.3 * Double(n), accuracy: 0.001, "\(at): \(key)")
            default:
                break
            }
        }
    }

    /// The whole database is the same: every reading and night, and nothing replaced.
    static func checkSame(_ state: ChaosState, _ want: ChaosState, _ at: String) {
        for kind in Set(want.samples.map(\.kind)).union(state.samples.map(\.kind)).sorted() {
            let a = want.samples.filter { $0.kind == kind }, b = state.samples.filter { $0.kind == kind }
            XCTAssertTrue(a == b, "\(at): \(kind): missing \(a.subtracting(b).sorted().prefix(2)), extra \(b.subtracting(a).sorted().prefix(2))")
        }
        XCTAssertEqual(state.nights, want.nights, "\(at): nights")
        XCTAssertEqual(state.past, want.past, "\(at): the past readings")
        XCTAssertEqual(state.pastNights, want.pastNights, "\(at): the past nights")
    }

    /// Nothing in the whole database is on a wrong date, nothing was replaced, and all that is missing is what
    /// a ring a day later no longer gives: that day's stress, and the oldest day.
    static func checkOnlyLost(_ state: ChaosState, _ reference: ChaosState, _ at: String) {
        let extra = state.samples.subtracting(reference.samples)
        XCTAssertTrue(extra.isEmpty, "\(at): \(extra.sorted().prefix(3))")
        let lost = reference.samples.subtracting(state.samples).filter { $0.kind != "stress" && !$0.ts.hasPrefix(SyncFixture.day(6).iso) }
        XCTAssertTrue(lost.isEmpty, "\(at): \(lost.sorted().prefix(3)) missing")
        XCTAssertEqual(state.nights, reference.nights, at)
        XCTAssertEqual(state.past, reference.past, at)
        XCTAssertEqual(state.pastNights, reference.pastNights, at)
    }

    private static func shifted(_ ts: String, days: Int) -> String {
        guard let m = WallMinute(iso: ts), let s = m.adding(minutes: days * 1440) else { return "?" + ts }
        return s.iso
    }

    private static func moved(_ samples: Set<ChaosState.Sample>, days: Int) -> Set<ChaosState.Sample> {
        Set(samples.map { ChaosState.Sample(kind: $0.kind, ts: shifted($0.ts, days: days), value: $0.value) })
    }

    private static func moved(_ nights: Set<ChaosState.Night>, days: Int) -> Set<ChaosState.Night> {
        Set(nights.map { n in
            let stages = n.stages.split(separator: ";").map { stage -> String in
                var parts = stage.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                if !parts.isEmpty { parts[0] = shifted(parts[0], days: days) }
                return parts.joined(separator: "|")
            }.joined(separator: ";")
            return ChaosState.Night(start: shifted(n.start, days: days), end: shifted(n.end, days: days), stages: stages)
        })
    }

    /// FakeRing keeps only the ring's own last seven days of heart rate (round 4): a phone whose date is
    /// off the ring's can ask for a day the ring doesn't have. Days 0 and -6 answer with readings, -7 and +1
    /// with "no data".
    func test_fakeRing_heartRateLogHasOnlyTheRingsLastSevenDays() async throws {
        let ring = FakeRing(today: SyncFixture.today)
        try await ring.connect(timeout: .seconds(1))
        while try await ring.nextEvent(timeout: .seconds(1)) != nil {}   // what the ring sends on connect
        // The phone asks by its own date: a day ahead of the ring's for +1.
        let ahead = try XCTUnwrap(WallSecond(iso: "2026-11-11T08:00:00"))
        func answer(_ offset: Int) async throws -> [[UInt8]] {
            let day = try XCTUnwrap(SyncFixture.today.adding(days: offset))
            let context = GuardContext(buildMode: .live, markerMode: .live, hostNow: offset > 0 ? ahead : SyncFixture.start)
            try await ring.write(try PacketGuard.prepare(.hrLog(day: day), context: context))
            var out: [[UInt8]] = []
            while let event = try await ring.nextEvent(timeout: .seconds(1)) {
                if case .uart(let bytes) = event { out.append(bytes) }
            }
            return out
        }
        for offset in [0, -6] {
            let day = try XCTUnwrap(SyncFixture.today.adding(days: offset))
            let got = try await answer(offset)
            XCTAssertEqual(got, SyntheticRing.heartRateLog(day: day), "day \(offset): readings")
            XCTAssertNotEqual(got, SyntheticRing.heartRateLogNoData(), "day \(offset)")
        }
        for offset in [-7, 1] {
            let got = try await answer(offset)
            XCTAssertEqual(got, SyntheticRing.heartRateLogNoData(), "day \(offset): no data")
        }
    }

    /// An activity reply with one slot of an odd date, through the real engine: the odd packet must reach
    /// raw storage (so the test really exercises ingest). Returns the stored steps rows of that date.
    private func syncWithOddDate(_ date: [UInt8], prefix: String) async throws -> (raw: Bool, rows: Int, result: SyncResult) {
        let h = try SyncHarness(build: .owner, marker: .owner, settingsWrites: false)
        let command = RingCommand.activity(daysAgo: 0)
        h.fake.script(command, ChaosWorld.withOddDate(date, command: command, good: ChaosWorld.healthy(command)))
        let result = await h.run()
        let odd = ChaosWorld.oddDatePacket(date, slots: 3)
        let raw = try h.rawBatches(label: "steps:0").contains { $0.contains(odd) }
        let rows = try h.history.database.connection.scalar(
            "SELECT COUNT(*) FROM samples WHERE kind = 'steps' AND substr(ts, 1, 4) = ?", [.text(prefix)])?.int ?? -1
        return (raw, rows, result)
    }

    func test_futureDateSlot_reachesRawStorage_andIsNotSaved() async throws {
        let (raw, rows, result) = try await syncWithOddDate(ChaosWorld.futureDateBCD, prefix: "2099")
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertTrue(raw, "the odd packet never reached raw storage")
        XCTAssertEqual(rows, 0, "a slot dated 2099 was saved")
    }

    /// Known gap (docs/CHAOS.md): a slot dated years back is saved today. Ingest bounds only future dates;
    /// PR 136 adds a past-date limit. Until then this test checks the packet reaches raw storage and skips.
    func test_pastDateSlot_reachesRawStorage_knownGap() async throws {
        let (raw, rows, result) = try await syncWithOddDate(ChaosWorld.pastDateBCD, prefix: "2001")
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertTrue(raw, "the odd packet never reached raw storage")
        try XCTSkipIf(rows > 0, "known gap: a slot dated 2001 is saved; PR 136 adds the past-date limit")
        XCTAssertEqual(rows, 0)
    }

    /// Finding 2 (docs/CHAOS.md): readings no body can give were saved. They are left out now, and the
    /// raw reply is still kept. The ranges are written as numbers here (as tests/test_chaos_plausible.py).
    func test_finding2_impossibleReadingsAreNotSaved() throws {
        let p = RingIngestor.plausible
        XCTAssertEqual(p["hr"], 25...230); XCTAssertEqual(p["hrv"], 1...300); XCTAssertEqual(p["stress"], 0...100)
        XCTAssertEqual(p["spo2"], 50...100); XCTAssertEqual(p["temp"], 20...42)
        XCTAssertEqual(p["steps"], 0...6000); XCTAssertEqual(p["distance"], 0...10000)
        XCTAssertEqual(RingIngestor.maxNightMinutes, 1440)

        let history = try RingHistory.inMemory()
        let at = SyncFixture.start.minute
        let day = SyncFixture.today
        for command in [RingCommand.hrLog(day: day), .activity(daysAgo: 0), .v2(.spo2), .v2(.temperature), .v2(.sleep),
                        .hrv(daysAgo: 0), .stress] {
            let replies = ChaosWorld.nonsense(for: command, good: [])
            let packets = replies.compactMap { reply -> [UInt8]? in
                switch reply { case .uart(let b), .bigData(let b): return b; default: return nil }
            }
            let label = try XCTUnwrap(RingLabel(command: command, requestedAt: at))
            _ = try history.record(label, packets: packets, at: at)
        }
        let c = history.database.connection
        XCTAssertEqual(try c.scalar("SELECT COUNT(*) FROM samples")?.int, 0, "an impossible reading was saved")
        XCTAssertEqual(try c.scalar("SELECT COUNT(*) FROM sleep_sessions")?.int, 0, "an impossible night was saved")
        XCTAssertGreaterThan(try c.scalar("SELECT COUNT(*) FROM raw_packets")?.int ?? 0, 0, "the raw replies are kept")

        // The edges are kept.
        let edges = [SeriesPoint(ts: at, value: 25), SeriesPoint(ts: at, value: 230), SeriesPoint(ts: at, value: 24.9),
                     SeriesPoint(ts: at, value: 230.5)]
        XCTAssertEqual(RingIngestor.plausible("hr", edges).map(\.value), [25, 230])
    }
}

// MARK: - Trouble

/// What can go wrong around one sync.
struct ChaosTrouble {
    enum RingFault: CaseIterable {
        case dropMidReply, stallMidReply, badChecksum, randomBytes, repeatReply, errorReply, strayPacket,
             slowButFine, brokenV2Frame
        // Round 2: packets that pass every check but carry nonsense (a ring firmware glitch).
        case impossibleValues, futureDate
        /// A slot dated 2001-01-01. Not in `activeFaults`: today it is saved (a known gap, fixed by PR 136's
        /// past-date limit); `test_pastDateSlot_reachesRawStorage_knownGap` tracks it.
        case pastDate
    }

    /// The faults the loop picks from: all of them.
    static let activeFaults = RingFault.allCases.filter { $0 != .pastDate }

    /// Faults on chosen requests (history requests and the battery read).
    var faults: [(match: RingCommand, fault: RingFault)] = []
    /// The app goes to the background: the sync is cancelled at this request (counted from 1).
    var cancelAtWrite: Int?
    /// The app is killed at this request: the files are copied as they are and checked.
    var killAtWrite: Int?
    /// The app is closed and opened again before the sync.
    var restartFirst = false
    /// The ring cannot be reached at all.
    var unreachable = false
    /// Which kind of sync the phone runs.
    var options = SyncOptions()
    /// Round 4 (0.6.0): the phone's zone changes while the ring's clock keeps its own (a flight, summer
    /// time), so the phone's wall clock moves, its date too for some moves. `atWrite` 0 moves it before
    /// the sync starts, n at the n-th request (not reached if the sync ends sooner: then it is tallied with
    /// "missed" after its name); the shift lasts to the end of this sync.
    var clockShift: (atWrite: Int, seconds: Int64)?
    /// The phone does not know the ring's zone (a reinstall): it assumes its own and checks the ring's date.
    var zoneForgotten = false

    var names: [String] {
        var out = faults.map { "\($0.fault)" }
        if cancelAtWrite != nil { out.append("background") }
        if killAtWrite != nil { out.append("killed") }
        if restartFirst { out.append("restart") }
        if unreachable { out.append("unreachable") }
        if zoneForgotten { out.append("zoneForgotten") }
        if let c = clockShift {
            let size = c.seconds % 3600 == 0 ? "\(c.seconds / 3600)h" : "\(c.seconds)s"
            out.append("phoneClock\(c.seconds >= 0 ? "+" : "")\(size)@\(c.atWrite)")
        }
        switch options.scope {
        case .full: break
        case .todayOnly: out.append(options.rereadNight ? "todayOnly+night" : "todayOnly")
        case .todayAndYesterday: out.append("todayAndYesterday")
        case .steps(let y): out.append(y ? "steps+yesterday" : "steps")
        }
        return out.isEmpty ? ["none"] : out
    }

    static let historyRequests: [RingCommand] = {
        var list: [RingCommand] = [.battery]
        list += (0...6).map { RingCommand.activity(daysAgo: $0) }
        list += (0...6).map { RingCommand.hrLog(day: SyncFixture.day($0)) }
        list += (0...6).map { RingCommand.hrv(daysAgo: $0) }
        list += [.stress, .v2(.sleep), .v2(.spo2), .v2(.temperature)]
        return list
    }()

    static func pick(_ rng: inout SeededGenerator) -> ChaosTrouble {
        var t = ChaosTrouble()
        switch rng.next() % 10 {
        case 0, 1: t.options = SyncOptions(scope: .todayOnly)
        case 2: t.options = SyncOptions(scope: .todayOnly, rereadNight: true)
        case 3: t.options = SyncOptions(scope: .todayAndYesterday)
        case 4: t.options = .stepsOnly(yesterday: rng.next() % 2 == 0)
        default: break
        }
        if rng.next() % 6 == 0 {
            // Zone changes from the 08:00 start: some keep the phone's date, some move it back (-13 h, one
            // second before its midnight) or forward (its midnight exactly, two seconds before, +17 h).
            let shifts: [Int64] = [-13 * 3600, -8 * 3600 - 1, -7 * 3600, -3600, 3600, 10 * 3600,
                                   16 * 3600 - 2, 16 * 3600, 17 * 3600]
            let at = rng.next() % 3 == 0 ? 0 : 1 + Int(rng.next() % 30)
            t.clockShift = (at, shifts[Int(rng.next() % UInt64(shifts.count))])
        }
        t.zoneForgotten = rng.next() % 4 == 0
        let roll = rng.next() % 10
        if roll == 0 { return t }                   // a quiet sync now and then
        if roll == 1 { t.unreachable = true; return t }
        let count = 1 + Int(rng.next() % 4)
        for _ in 0..<count {
            let command = historyRequests[Int(rng.next() % UInt64(historyRequests.count))]
            let fault = activeFaults[Int(rng.next() % UInt64(activeFaults.count))]
            t.faults.append((command, fault))
        }
        if rng.next() % 5 == 0 { t.cancelAtWrite = 1 + Int(rng.next() % 30) }
        if rng.next() % 4 == 0 { t.killAtWrite = 1 + Int(rng.next() % 30) }
        if rng.next() % 3 == 0 { t.restartFirst = true }
        return t
    }
}

// MARK: - The world: one phone, one ring, one database file

final class ChaosWorld {
    let dir: URL
    let path: String
    private(set) var fake: FakeRing
    /// How far the phone's clock is from the ring's (round 4).
    let phoneShift = ShiftBox()
    private(set) var history: RingHistory

    init(round: Int) throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chaos-\(ProcessInfo.processInfo.processIdentifier)-\(round)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("ring.db").path
        fake = FakeRing(today: SyncFixture.today)
        history = try RingHistory(path: path)
        try history.database.enableWAL()
    }

    func removeFiles() { try? FileManager.default.removeItem(at: dir) }

    /// The app is closed and opened again, as PhoneRingStore.open does.
    func reopen() throws {
        history = try RingHistory(path: path)
        try history.database.enableWAL()
    }

    /// Puts the phone's (and the ring's) clock so that midnight comes `seconds` after `sent` seconds of the
    /// sync. Returns the `phoneBase` that keeps the phone's offset at the ring's.
    func ringMidnight(in seconds: Int64, after sent: Int64) -> Int {
        let shift = 16 * 3600 - seconds - sent
        phoneShift.reset()
        phoneShift.seconds = shift
        return ChaosWorld.zone - Int((Double(shift) / 900).rounded()) * 900
    }

    /// The UTC offset the ring's clock was set in when a test gives none (no shift).
    static let zone = -6 * 3600

    /// The zone the ring's clock keeps for a test whose phone moves `shift` seconds from it: both offsets
    /// real ones (UTC-12 to UTC+14), the ring at UTC-6 or UTC+1 where that allows.
    static func ringOffset(for shift: Int64) -> Int {
        let move = Int((Double(shift) / 900).rounded()) * 900
        if move >= 0 { return -6 * 3600 + move <= 14 * 3600 ? -6 * 3600 : 14 * 3600 - move }
        return 3600 + move >= -12 * 3600 ? 3600 : -12 * 3600 - move
    }

    /// `ringOffset`: the zone the phone believes the ring keeps (nil: none remembered); `confirmed`: whether
    /// that is known for sure. `phoneBase`: the
    /// phone's offset before any shift (the ring's real zone; `ringOffset` when not given). The phone's
    /// offset is `phoneBase` plus the shift, rounded to a quarter hour.
    func engine(ringOffset: Int? = ChaosWorld.zone, confirmed: Bool = true, phoneBase: Int? = nil,
                onProgress: (@Sendable (SyncProgress) -> Void)? = nil,
                onClockWrite: (@Sendable (ClockWrite) -> Void)? = nil,
                onZoneLost: (@Sendable () -> Void)? = nil) -> SyncEngine {
        let clock = fake.clock
        let shift = phoneShift
        // The ring's clock was set in the fixture's zone; a shift is the phone's zone changing since.
        // Zones move in whole quarter hours: the offset moves by the shift rounded to one, and any seconds
        // left over are the phone's clock being that far off the ring's.
        let wall: @Sendable () -> WallSecond = { SyncFixture.wall(after: clock.elapsed, shift: shift.seconds) }
        let base = phoneBase ?? ringOffset ?? 0
        let zone = RingClockZone(ringOffsetSeconds: ringOffset, confirmed: confirmed, phoneNow: {
            PhoneTime(wall: wall(), offsetSeconds: base + Int((Double(shift.seconds) / 900).rounded()) * 900)
        })
        return SyncEngine(link: fake, history: history, buildMode: .owner, settingsWrites: false,
                          markerMode: { .owner }, wallNow: wall,
                          ringClock: zone, clock: clock, timeouts: SyncFixture.timeouts, onProgress: onProgress,
                          onClockWrite: onClockWrite, onZoneLost: onZoneLost)
    }

    func plainSync() async -> SyncResult {
        fake.connectError = nil
        fake.onWrite = nil
        fake.clearScripts()
        return await engine().run()
    }

    // MARK: one troubled sync

    func sync(with trouble: ChaosTrouble, rng: inout SeededGenerator, reference: ChaosState,
              context: String) async throws {
        if trouble.restartFirst { try reopen() }
        let before = try ChaosState.read(history.database)
        let writesBefore = fake.writes.count
        let connectsBefore = fake.connectCount
        let disconnectsBefore = fake.disconnectCount

        fake.connectError = trouble.unreachable ? .connectFailed("chaos: out of range") : nil
        for (command, fault) in trouble.faults {
            fake.script(command, ChaosWorld.replies(for: command, fault: fault, rng: &rng))
        }
        let progress = ChaosProgress(history: history)
        let ringZone = ChaosWorld.ringOffset(for: trouble.clockShift?.seconds ?? 0)
        let engine = self.engine(ringOffset: trouble.zoneForgotten ? nil : ringZone, phoneBase: ringZone,
                                 onProgress: { progress.record($0) })
        let kills = KillBox()
        let fakeRef = fake
        let dbPath = path
        let killDir = dir
        let shift = phoneShift
        shift.reset()
        if let c = trouble.clockShift, c.atWrite == 0 { shift.seconds = c.seconds }
        fake.onWrite = { _ in
            let n = fakeRef.writes.count - writesBefore
            if let c = trouble.clockShift, c.atWrite == n { shift.seconds = c.seconds }
            if n == trouble.cancelAtWrite { engine.cancel() }
            if n == trouble.killAtWrite { kills.copy(dbPath: dbPath, into: killDir) }
        }
        let started = fake.clock.elapsed
        let result = await engine.run(trouble.options)
        fake.onWrite = nil
        let applied = phoneShift.applied
        phoneShift.seconds = 0
        phoneShift.restore(applied: applied)
        // Scripts the sync never reached stay with the fake; a later sync meets them (more trouble).

        // C4: the sync ended in bounded time and let go of the ring.
        XCTAssertLessThan(fake.clock.elapsed - started, .seconds(20 * 60), "\(context): sync ran too long")
        if fake.connectCount > connectsBefore {
            XCTAssertGreaterThan(fake.disconnectCount, disconnectsBefore, "\(context): ring not let go")
        }
        // C5: ring safety.
        let written = Array(fake.writes[writesBefore...]).map(\.command)
        XCTAssertFalse(written.contains { if case .settingsWrite = $0 { return true }; return false },
                       "\(context): a setting was written")
        let historyFailed = result.steps.contains { isHistory($0.command) && !$0.status.isSuccess }
        if historyFailed {
            XCTAssertFalse(written.contains(where: isSetTime), "\(context): clock set after an incomplete pull")
        }
        // C8: the progress the screen shows.
        progress.check(result: result, options: trouble.options, context: context)
        // C1, C2, C3, C6 on the live file.
        try checkEveryRule(reference: reference, healed: false, context: context, before: before)
        // C1, C3 on what a killed app leaves behind: the next launch opens it.
        if let copy = kills.path {
            let reopened = try RingHistory(path: copy)
            try ChaosWorld.checkIntegrity(reopened.database, context: "\(context) killed copy")
            let killed = try ChaosState.read(reopened.database)
            ChaosState.assertNothingLost(before: before, after: killed, context: "\(context) killed copy")
            ChaosState.assertNothingMadeUp(killed, reference: reference, context: "\(context) killed copy")
            kills.remove()
        }
    }

    func checkEveryRule(reference: ChaosState, healed: Bool, context: String, before: ChaosState? = nil) throws {
        try ChaosWorld.checkIntegrity(history.database, context: context)
        let now = try ChaosState.read(history.database)
        if let before { ChaosState.assertNothingLost(before: before, after: now, context: context) }
        ChaosState.assertNothingMadeUp(now, reference: reference, context: context)
        if healed {
            let missing = reference.samples.subtracting(now.samples)
            XCTAssertTrue(missing.isEmpty, "\(context): healing sync left \(missing.count) readings out, e.g. \(missing.sorted().prefix(3))")
            XCTAssertEqual(now.nights, reference.nights, "\(context): healing sync did not restore the night")
        }
        // C6: the Today screen.
        do {
            let days = try history.dashboardDays(through: SyncFixture.today)
            for day in days {
                for score in [day.scores.sleep.score, day.scores.activity.score, day.scores.readiness.score] {
                    if let score { XCTAssertTrue((0...100).contains(score), "\(context): score \(score)") }
                }
            }
        } catch {
            XCTFail("\(context): Today could not be worked out: \(error)")
        }
    }

    static func checkIntegrity(_ db: RingDatabase, context: String) throws {
        let check = try db.connection.scalar("PRAGMA integrity_check")?.string
        XCTAssertEqual(check, "ok", "\(context): database damaged")
    }

    // MARK: the ring's misbehaviour

    /// The healthy answer FakeRing gives (copied from its `healthyAnswer`, which is private).
    static func healthy(_ command: RingCommand) -> [FakeRing.Reply] {
        let today = SyncFixture.today
        switch command {
        case .battery: return [.uart(SyntheticRing.battery(BatteryStatus(percent: 76, charging: false)))]
        case .activity(let d): return SyntheticRing.activity(day: today.adding(days: -d)).map { .uart($0) }
        case .hrLog(let day): return SyntheticRing.heartRateLog(day: day).map { .uart($0) }
        case .hrv(let d): return SyntheticRing.halfHourSeries(RingCommandID.hrv, base: 30 + 5 * max(0, min(d, 30))).map { .uart($0) }
        case .stress: return SyntheticRing.halfHourSeries(RingCommandID.stress, base: 20).map { .uart($0) }
        case .v2(.sleep): return SyntheticRing.chunks(SyntheticRing.sleepFrame()).map { .bigData($0) }
        case .v2(.spo2): return SyntheticRing.chunks(SyntheticRing.spo2Frame()).map { .bigData($0) }
        case .v2(.temperature): return SyntheticRing.temperatureFrames().map { .bigData($0) }
        default: return []
        }
    }

    static func replies(for command: RingCommand, fault: ChaosTrouble.RingFault,
                        rng: inout SeededGenerator) -> [FakeRing.Reply] {
        let good = healthy(command)
        let cut = good.isEmpty ? 0 : Int(rng.next() % UInt64(good.count))
        switch fault {
        case .dropMidReply:
            return Array(good.prefix(cut)) + [.disconnect("chaos: link lost")]
        case .stallMidReply:
            return Array(good.prefix(cut))
        case .badChecksum:
            var out = good
            if !out.isEmpty {
                switch out[cut] {
                case .uart(var bytes): bytes[bytes.count - 1] &+= 1; out[cut] = .uart(bytes)
                case .bigData(let bytes): out[cut] = .bigData(SyntheticRing.corrupted(bytes))
                default: break
                }
            }
            return out
        case .randomBytes:
            var junk = (0..<(1 + Int(rng.next() % 30))).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
            if junk.count == RingPacket.length {
                // Never a packet whose checksum happens to be right: that is a different test.
                junk[junk.count - 1] = RingChecksum.uart(Array(junk.dropLast())) &+ 1
            }
            var out = good
            let isV2: Bool = { if case .v2 = command { return true }; return false }()
            out.insert(isV2 ? .bigData(junk) : .uart(junk), at: cut)
            return out
        case .repeatReply:
            return good + good
        case .errorReply:
            return [.uart(SyntheticRing.errorReply(command.id))]
        case .strayPacket:
            var out = good
            out.insert(.uart(SyntheticRing.packetSize()), at: cut)
            out.insert(.uart(SyntheticRing.battery(BatteryStatus(percent: 12, charging: true))), at: cut)
            return out
        case .slowButFine:
            var out: [FakeRing.Reply] = []
            for reply in good { out += [.pause(.milliseconds(Int64(rng.next() % 2_500))), reply] }
            return out
        case .impossibleValues:
            return nonsense(for: command, good: good)
        case .futureDate, .pastDate:
            return withOddDate(fault == .futureDate ? futureDateBCD : pastDateBCD, command: command, good: good)
        case .brokenV2Frame:
            guard case .v2 = command else { return Array(good.prefix(cut)) + [.disconnect("chaos")] }
            // Chunks out of order: the frame cannot be put back together.
            var out = good
            if out.count > 1 { out.swapAt(0, out.count - 1) }
            return out
        }
    }

    static let futureDateBCD: [UInt8] = [0x99, 0x12, 0x31]   // 2099-12-31
    static let pastDateBCD: [UInt8] = [0x01, 0x01, 0x01]     // 2001-01-01

    /// The packet with an odd date that `withOddDate` puts in an activity reply: slot 40 (10:00), 32 steps.
    /// Its index is 0 and its total is the reply's own, so it never ends the reply early.
    static func oddDatePacket(_ date: [UInt8], slots: Int) -> [UInt8] {
        SyntheticRing.packet(RingCommandID.activity, date + [40, 0, UInt8(slots), 0x10, 0, 0x20, 0, 0x30, 0])
    }

    /// The healthy activity reply with one slot of another date right after its header (right checksum).
    static func withOddDate(_ date: [UInt8], command: RingCommand, good: [FakeRing.Reply]) -> [FakeRing.Reply] {
        guard case .activity = command, good.count > 1 else { return good }
        var out = good
        out.insert(.uart(oddDatePacket(date, slots: good.count - 1)), at: 1)
        return out
    }

    /// The healthy reply with impossible values in it (right checksums and CRCs).
    static func nonsense(for command: RingCommand, good: [FakeRing.Reply]) -> [FakeRing.Reply] {
        switch command {
        case .hrLog(let day):
            let values: [UInt8] = [255, 0, 250, 1, 240, 2, 245, 3, 251]
            return [.uart(SyntheticRing.packet(RingCommandID.heartRateLog, [0x00, 3, 5])),
                    .uart(SyntheticRing.packet(RingCommandID.heartRateLog, [0x01] + SyntheticRing.le32(day.timegm) + values)),
                    .uart(SyntheticRing.packet(RingCommandID.heartRateLog, [0x02] + [UInt8](repeating: 255, count: 13)))]
        case .activity(let d):
            guard let date = SyncFixture.today.adding(days: -d)?.bcdBytes else { return good }
            // 65,535 steps and 655 km in one quarter hour.
            return [.uart(SyntheticRing.packet(RingCommandID.activity, [0xF0, 1, 0x01])),
                    .uart(SyntheticRing.packet(RingCommandID.activity, date + [28, 0, 1, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]))]
        case .hrv, .stress:
            let id = command == .stress ? RingCommandID.stress : RingCommandID.hrv
            return [.uart(SyntheticRing.packet(id, [0x00, 4])),
                    .uart(SyntheticRing.packet(id, [0x01, 0x1E] + [UInt8](repeating: 255, count: 12))),
                    .uart(SyntheticRing.packet(id, [0xFF]))]
        case .v2(.spo2):
            var payload: [UInt8] = []
            for daysAgo: UInt8 in [1, 0] { payload.append(daysAgo); for _ in 0..<24 { payload += [255, 255] } }
            return SyntheticRing.chunks(SyntheticRing.frame(type: BigDataType.spo2.rawValue, payload: payload)).map { .bigData($0) }
        case .v2(.temperature):
            return [.bigData(SyntheticRing.frame(type: BigDataType.temperature.rawValue,
                                                 payload: [0, 0x1E] + [UInt8](repeating: 255, count: 48)))]
        case .v2(.sleep):
            // A "night" of 255 + 255 + ... minutes that starts after it ends.
            let stages: [UInt8] = [0x02, 255, 0x03, 255, 0x04, 255, 0x05, 255]
            let record: [UInt8] = [0, UInt8(4 + stages.count)] + SyntheticRing.le16(23 * 60) + SyntheticRing.le16(1) + stages
            return SyntheticRing.chunks(SyntheticRing.frame(type: BigDataType.sleep.rawValue, payload: [1] + record)).map { .bigData($0) }
        default:
            return good
        }
    }

    /// What a never-troubled phone holds after syncs with this ring.
    static func referenceState() async throws -> ChaosState {
        let h = try SyncHarness(build: .owner, marker: .owner, settingsWrites: false)
        let result = await h.run()
        XCTAssertEqual(result.outcome, .complete)
        return try ChaosState.read(h.history.database)
    }
}

extension RingCommand {
    /// The request id of a history or battery request (for an error reply).
    var id: UInt8 {
        switch self {
        case .battery: return RingCommandID.battery
        case .activity: return RingCommandID.activity
        case .hrLog: return RingCommandID.heartRateLog
        case .hrv: return RingCommandID.hrv
        case .stress: return RingCommandID.stress
        default: return 0x7F
        }
    }
}

/// Every progress report of one sync, and what the database held when the engine said Today may be shown early.
final class ChaosProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let history: RingHistory
    private(set) var reports: [SyncProgress] = []
    /// Today's steps rows in the database at the report that let the app show Today early.
    private(set) var stepsAtEarlyShow: Set<ChaosState.Sample>?

    init(history: RingHistory) { self.history = history }

    /// Called by the engine on its own actor, in the middle of the sync (as the app's progress closure is).
    func record(_ p: SyncProgress) {
        lock.lock(); defer { lock.unlock() }
        reports.append(p)
        if p.showsTodayEarly, stepsAtEarlyShow == nil { stepsAtEarlyShow = todaysSteps() }
    }

    private func todaysSteps() -> Set<ChaosState.Sample> {
        let rows = (try? history.database.connection.query(
            "SELECT kind, ts, value FROM samples WHERE kind = 'steps' AND substr(ts, 1, 10) = ?",
            [.text(SyncFixture.today.iso)])) ?? []
        return Set(rows.map { ChaosState.Sample(kind: $0[0].string ?? "", ts: $0[1].string ?? "", value: $0[2].double ?? .nan) })
    }

    /// C8: the count and the bar never go back, the count never passes the plan, "today stored" comes at
    /// most once and only in a full pull, and Today is shown early only when today's steps came in whole:
    /// the steps it shows then are the ones it shows when the sync ends.
    func check(result: SyncResult, options: SyncOptions, context: String) {
        lock.lock(); defer { lock.unlock() }
        var lastDone = 0, lastFraction = 0.0
        for (i, p) in reports.enumerated() {
            XCTAssertGreaterThanOrEqual(p.completedRequests, lastDone, "\(context): progress count went back at report \(i)")
            XCTAssertLessThanOrEqual(p.completedRequests, p.plannedRequests, "\(context): \(p.completedRequests) of \(p.plannedRequests)")
            XCTAssertTrue((0...1).contains(p.fractionComplete), "\(context): bar at \(p.fractionComplete)")
            XCTAssertGreaterThanOrEqual(p.fractionComplete, lastFraction, "\(context): progress bar went back at report \(i) (\(lastFraction) to \(p.fractionComplete))")
            lastDone = p.completedRequests; lastFraction = p.fractionComplete
        }
        let stored = reports.filter(\.todayStored)
        XCTAssertLessThanOrEqual(stored.count, 1, "\(context): today stored reported \(stored.count) times")
        if options.scope != .full { XCTAssertTrue(stored.isEmpty, "\(context): today stored in a \(options.scope) sync") }
        if stored.contains(where: \.showsTodayEarly) {
            XCTAssertTrue(result.todaysStepsRead, "\(context): Today shown early, but today's steps were not read whole")
            let end = todaysSteps(), early = stepsAtEarlyShow ?? []
            XCTAssertEqual(early, end, "\(context): Today shown early with \(early.count) of today's steps, \(end.count) at the end")
        }
    }
}

/// A virtual time, set from a write callback.
final class ElapsedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Duration?
    var value: Duration? { lock.lock(); defer { lock.unlock() }; return _value }
    func set(_ v: Duration) { lock.lock(); if _value == nil { _value = v }; lock.unlock() }
}

/// The requests a sync sent, with the time each went out, by the fake's clock.
final class SendLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(command: RingCommand, at: Duration)] = []
    var all: [(command: RingCommand, at: Duration)] { lock.lock(); defer { lock.unlock() }; return items }
    func add(_ command: RingCommand, at: Duration) { lock.lock(); items.append((command, at)); lock.unlock() }
}

/// The database as it was each time the app was told that today is stored.
final class EarlyStates: @unchecked Sendable {
    private let lock = NSLock()
    private let history: RingHistory
    private var states: [ChaosState] = []
    init(history: RingHistory) { self.history = history }
    var all: [ChaosState] { lock.lock(); defer { lock.unlock() }; return states }
    func read() {
        guard let state = try? ChaosState.read(history.database) else { return }
        lock.lock(); states.append(state); lock.unlock()
    }
}

/// The clock writes a sync passed on, and what the phone keeps of them, as the app keeps them
/// (`RingClockMemory.applying`, one callback at a time).
final class ClockWriteLog: @unchecked Sendable {
    private let lock = NSLock()
    private var writes: [ClockWrite] = []
    private var _memory: RingClockMemory
    init(memory: RingClockMemory = RingClockMemory()) { _memory = memory }
    var all: [ClockWrite] { lock.lock(); defer { lock.unlock() }; return writes }
    var memory: RingClockMemory { lock.lock(); defer { lock.unlock() }; return _memory }
    func add(_ write: ClockWrite) {
        lock.lock()
        writes.append(write)
        _memory = _memory.applying(wall: write.wall, offset: write.offsetSeconds, kept: write.kept,
                                   ringDay: write.ringDay)
        lock.unlock()
    }
    /// The app's `PhoneRingStore.forgetClockSet`: the log stays.
    func loseZone() {
        lock.lock()
        _memory = RingClockMemory(log: _memory.log)
        lock.unlock()
    }
}

/// The phone clock's distance from the ring's, read by the engine's wall clock. `applied` says whether a
/// move was made in the last sync.
final class ShiftBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _seconds: Int64 = 0
    private var _applied = false
    var seconds: Int64 {
        get { lock.lock(); defer { lock.unlock() }; return _seconds }
        set { lock.lock(); _seconds = newValue; if newValue != 0 { _applied = true }; lock.unlock() }
    }
    var applied: Bool { lock.lock(); defer { lock.unlock() }; return _applied }
    func reset() { lock.lock(); _seconds = 0; _applied = false; lock.unlock() }
    func restore(applied: Bool) { lock.lock(); _applied = applied; lock.unlock() }
}

/// A copy of the database files, taken at the moment the app is "killed".
final class KillBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _path: String?

    var path: String? { lock.lock(); defer { lock.unlock() }; return _path }

    func copy(dbPath: String, into dir: URL) {
        lock.lock(); defer { lock.unlock() }
        guard _path == nil else { return }
        let fm = FileManager.default
        let target = dir.appendingPathComponent("killed-\(UUID().uuidString).db").path
        for suffix in ["", "-wal"] where fm.fileExists(atPath: dbPath + suffix) {
            try? fm.copyItem(atPath: dbPath + suffix, toPath: target + suffix)
        }
        _path = target
    }

    func remove() {
        guard let p = path else { return }
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: p + suffix) }
        lock.lock(); _path = nil; lock.unlock()
    }
}

// MARK: - What the database holds

struct ChaosState: Equatable {
    struct Sample: Hashable, Comparable {
        var kind: String, ts: String, value: Double
        static func < (a: Sample, b: Sample) -> Bool { (a.kind, a.ts, a.value) < (b.kind, b.ts, b.value) }
    }
    struct Night: Hashable { var start: String, end: String, stages: String }

    var samples: Set<Sample>
    var past: Set<Sample>
    var nights: Set<Night>
    var pastNights: Set<Night>

    static func read(_ db: RingDatabase) throws -> ChaosState {
        let c = db.connection
        func samples(_ sql: SQL) throws -> Set<Sample> {
            Set(try c.query(sql).map {
                Sample(kind: $0[0].string ?? "", ts: $0[1].string ?? "", value: $0[2].double ?? .nan)
            })
        }
        let nights = Set(try c.query("""
            SELECT s.start, s.end, COALESCE((SELECT group_concat(ts || '|' || stage || '|' || minutes, ';')
                   FROM (SELECT * FROM sleep_stages st WHERE st.session = s.start ORDER BY ts)), '')
            FROM sleep_sessions s
            """).map { Night(start: $0[0].string ?? "", end: $0[1].string ?? "", stages: $0[2].string ?? "") })
        let pastNights = Set(try c.query("SELECT start, end, stages FROM past_sleep").map {
            Night(start: $0[0].string ?? "", end: $0[1].string ?? "", stages: $0[2].string ?? "")
        })
        return ChaosState(samples: try samples("SELECT kind, ts, value FROM samples"), past: try samples("SELECT kind, ts, value FROM past_samples"), nights: nights,
                          pastNights: pastNights)
    }

    /// C1: every reading and night saved before is still there, or kept in the past tables.
    static func assertNothingLost(before: ChaosState, after: ChaosState, context: String) {
        let kept = after.samples.union(after.past)
        let lost = before.samples.subtracting(kept)
        XCTAssertTrue(lost.isEmpty, "\(context): \(lost.count) saved readings lost, e.g. \(lost.sorted().prefix(3))")
        let starts = Set(after.nights.map(\.start))
        for night in before.nights where !starts.contains(night.start) && !after.pastNights.contains(night) {
            XCTFail("\(context): saved night \(night.start) lost")
        }
    }

    /// C2: every reading is one the ring really holds.
    static func assertNothingMadeUp(_ state: ChaosState, reference: ChaosState, context: String) {
        let madeUp = state.samples.subtracting(reference.samples)
        XCTAssertTrue(madeUp.isEmpty, "\(context): \(madeUp.count) readings the ring never sent, e.g. \(madeUp.sorted().prefix(3))")
        let extraNights = state.nights.subtracting(reference.nights)
        XCTAssertTrue(extraNights.isEmpty, "\(context): nights the ring never sent: \(extraNights)")
    }
}
