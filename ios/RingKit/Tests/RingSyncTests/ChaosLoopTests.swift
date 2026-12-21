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

    /// Finding 6, a known gap (docs/CHAOS.md, issue 191): the ring dates HRV, stress, sleep, SpO2 and
    /// temperature only as "days ago" from its own date, and the phone counts back from its own. When the
    /// two dates differ (the first sync after a flight, before it sets the ring's clock, or the phone's
    /// clock moving across midnight during a sync), those readings are saved a day off; heart rate is asked
    /// for the phone's days, so one of the ring's days can go unread; a move mid-sync can date later
    /// requests a day on, so two days' readings land on one date (one lost); and a reply dated before the
    /// move can be checked against the moved receipt time, so its last hours count as "in the future".
    /// Each case checks that its clock move happened, then checks every saved row exactly, as far as the gap
    /// allows: kinds with their own dates (steps, calories, distance) unchanged; the past tables unchanged
    /// but for the 48 HRV rows the store archives in the +17 h at request 12 case; heart rate exactly the
    /// seven days asked for exactly and in order (worked out apart from the plan), and the reference's rows
    /// on those the ring keeps; sleep
    /// (with its stages), SpO2, temperature and stress each the reference's whole set, unchanged or moved one
    /// day either way; HRV the same, or mid-sync whole days moved one way. The two named losses exactly:
    /// −13 h at request 10, stress through 19:00 (9 lost); +17 h at request 12, the six older HRV
    /// days a day on and today's own 48 HRV readings in past_samples. Then it skips, listing what moved. PR 192 (the fix) replaces this
    /// test with one that compares every row with the reference unmoved. The random loop uses only clock
    /// moves that keep the phone's date.
    func test_finding6_knownGap_aPhoneDateOffTheRingsMovesTheDates() async throws {
        let reference = try await ChaosWorld.referenceState()
        let cases: [(atWrite: Int, seconds: Int64)] = [(0, -13 * 3600), (0, 17 * 3600), (0, -86_400), (0, 86_400),
                                                         (10, -13 * 3600), (12, 17 * 3600)]
        // The losses the docs name (CHAOS.md finding 6), by case index and kind.
        let namedLoss: [Int: (kind: String, rows: Int)] = [4: ("stress", 9), 5: ("hrv", 48)]
        let ringDays = Set((0...6).map { SyncFixture.day($0) })
        var moved: [String] = []
        for (i, shift) in cases.enumerated() {
            let world = try ChaosWorld(round: 9000 + i)
            defer { world.removeFiles() }
            world.phoneShift.reset()
            if shift.atWrite == 0 { world.phoneShift.seconds = shift.seconds }
            let box = world.phoneShift
            let fake = world.fake
            fake.onWrite = { _ in if fake.writes.count == shift.atWrite { box.seconds = shift.seconds } }
            let result = await world.engine().run()
            fake.onWrite = nil
            let at = "phone clock \(shift.seconds / 3600) h from request \(shift.atWrite)"
            XCTAssertEqual(result.outcome, .complete, at)
            XCTAssertTrue(box.applied, "\(at): the clock move never happened")
            let now = try ChaosState.read(world.history.database)
            // The past tables change only where a reading was replaced by another day's on the same time
            // (the store keeps the replaced one there): the named HRV loss, checked below.
            let extraPast = now.past.subtracting(reference.past)
            XCTAssertTrue(reference.past.isSubset(of: now.past), "\(at): past readings were removed")
            if namedLoss[i]?.kind != "hrv" { XCTAssertTrue(extraPast.isEmpty, "\(at): the past readings changed") }
            XCTAssertEqual(now.pastNights, reference.pastNights, "\(at): the past nights changed")
            // Heart rate: the seven requests exactly, worked out apart from the plan: seven days in a row
            // counting back from the phone's date at sync start (a day on: from Nov 11, one the ring doesn't
            // have; a day back: from Nov 9; a move mid-sync: from Nov 10, as the plan is fixed at sync start,
            // though six of the requests follow the move). Then exactly the reference's rows on the days
            // asked for that the ring keeps.
            let asked = fake.writes.compactMap { w -> RingDay? in
                if case .hrLog(let day) = w.command { return day } else { return nil }
            }
            let firstDay = shift.atWrite > 0 ? 0 : shift.seconds > 0 ? -1 : 1
            XCTAssertEqual(asked.map(\.iso), (0...6).map { SyncFixture.day(firstDay + $0).iso },
                           "\(at): the heart-rate days asked for, in order")
            let hrDays = Set(Set(asked).intersection(ringDays).map(\.iso))
            let wantHR = reference.samples.filter { $0.kind == "hr" && hrDays.contains(String($0.ts.prefix(10))) }
            let gotHR = now.samples.filter { $0.kind == "hr" }
            XCTAssertEqual(gotHR, wantHR, "\(at): heart rate: \(wantHR.subtracting(gotHR).count) missing, "
                           + "\(gotHR.subtracting(wantHR).count) not asked for or not the ring's")
            if gotHR != reference.samples.filter({ $0.kind == "hr" }) {
                moved.append("\(at): hr \(reference.samples.filter { $0.kind == "hr" }.count - gotHR.count) rows unread")
            }
            for kind in Set(reference.samples.map(\.kind)).union(now.samples.map(\.kind)).sorted() where kind != "hr" {
                let want = reference.samples.filter { $0.kind == kind }
                let got = now.samples.filter { $0.kind == kind }
                // The two named losses first, so each is checked exactly even if it stopped happening.
                if let loss = namedLoss[i], loss.kind == kind {
                    if kind == "stress" {
                        // Asked once, before the move, so dated right, then checked against the receipt time
                        // moved 13 hours back: the readings after 19:00 count as over a day ahead. Exactly those.
                        let kept = want.filter { $0.ts.suffix(5) <= "19:00" }
                        XCTAssertEqual(got, kept, "\(at): stress: the readings through 19:00")
                        XCTAssertEqual(want.count - got.count, loss.rows, "\(at): stress: the loss the docs name")
                    } else {
                        // The HRV days asked for after the move are dated a day on: the six older days move
                        // forward one, and the one moved onto today replaces today's own reply, which the
                        // store keeps in past_samples. Both sets exact.
                        let today = SyncFixture.day(0).iso
                        let todays = want.filter { $0.ts.hasPrefix(today) }
                        XCTAssertEqual(got, Self.moved(want.subtracting(todays), days: 1), "\(at): hrv: the older days a day on")
                        XCTAssertEqual(extraPast, todays, "\(at): hrv: today's own readings kept in past_samples")
                        XCTAssertEqual(want.count - got.count, loss.rows, "\(at): hrv: the loss the docs name")
                    }
                    moved.append("\(at): \(kind) \(want.count - got.count) rows "
                                 + (kind == "hrv" ? "replaced (kept in past_samples)" : "lost"))
                    continue
                }
                if got == want { continue }
                guard Self.phoneDated.contains(kind) else {
                    XCTFail("\(at): \(kind) changed (\(want.subtracting(got).count) missing, "
                            + "\(got.subtracting(want).count) not in the reference)")
                    continue
                }
                let shifts = [-1, 1].filter { Self.moved(want, days: $0) == got }
                let direction = shift.seconds > 0 ? 1 : -1
                if let d = shifts.first {
                    moved.append("\(at): \(kind) all \(d > 0 ? "a day on" : "a day back")")
                } else if kind == "hrv", shift.atWrite > 0, let days = Self.daysMovedAsBlocks(want, got, days: direction) {
                    // HRV is asked for day by day: mid-sync, the days asked for after the move are dated a day
                    // on (or back), as whole days. A V2 reply or stress (one request) must move as a whole.
                    moved.append("\(at): \(kind) \(days) of \(Set(want.map { $0.ts.prefix(10) }).count) days "
                                 + (direction > 0 ? "a day on" : "a day back"))
                } else {
                    XCTFail("\(at): \(kind) is neither the reference's whole set nor it moved a day "
                            + "(\(want.subtracting(got).count) missing, \(got.subtracting(want).count) extra)")
                }
            }
            if now.nights != reference.nights {
                let shifts = [-1, 1].filter { Self.moved(reference.nights, days: $0) == now.nights }
                XCTAssertFalse(shifts.isEmpty, "\(at): the nights are neither the reference's nor them moved a day "
                               + "(\(now.nights.count) saved, \(reference.nights.count) in the reference)")
                moved.append("\(at): nights moved \(shifts.first.map(String.init) ?? "?") day")
            }
        }
        try XCTSkipIf(!moved.isEmpty, "known gap (issue 191, fixed in PR 192): \(moved.joined(separator: "; "))")
    }

    /// When `got` is `want` with some of its days moved `days` days as whole blocks and nothing else (no row
    /// lost, made up or changed), how many days moved; otherwise nil.
    private static func daysMovedAsBlocks(_ want: Set<ChaosState.Sample>, _ got: Set<ChaosState.Sample>,
                                          days: Int) -> Int? {
        let byDay = Dictionary(grouping: want) { String($0.ts.prefix(10)) }
        var rebuilt = Set<ChaosState.Sample>()
        var count = 0
        for (_, rows) in byDay {
            let block = Set(rows)
            let shifted = moved(block, days: days)
            if block.isSubset(of: got) && !(shifted.isSubset(of: got) && shifted != block) {
                rebuilt.formUnion(block)
            } else if shifted.isSubset(of: got) {
                rebuilt.formUnion(shifted)
                count += 1
            } else {
                return nil
            }
        }
        guard rebuilt == got, rebuilt.count == want.count, count > 0 else { return nil }
        return count
    }

    /// The kinds dated from the phone's date ("days ago"); heart rate is checked on its own.
    private static let phoneDated: Set<String> = ["hrv", "stress", "spo2", "temp"]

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
    /// raw storage (so the test really exercises ingest). Returns the stored steps rows of that date and
    /// any quarantined `past_samples` steps rows of that date.
    private func syncWithOddDate(_ date: [UInt8], prefix: String) async throws -> (raw: Bool, rows: Int, quarantined: Int, result: SyncResult) {
        let h = try SyncHarness(build: .owner, marker: .owner, settingsWrites: false)
        let command = RingCommand.activity(daysAgo: 0)
        h.fake.script(command, ChaosWorld.withOddDate(date, command: command, good: ChaosWorld.healthy(command)))
        let result = await h.run()
        let odd = ChaosWorld.oddDatePacket(date, slots: 3)
        let raw = try h.rawBatches(label: "steps:0").contains { $0.contains(odd) }
        let rows = try h.history.database.connection.scalar(
            "SELECT COUNT(*) FROM samples WHERE kind = 'steps' AND substr(ts, 1, 4) = ?", [.text(prefix)])?.int ?? -1
        let quarantined = try h.history.database.connection.scalar(
            "SELECT COUNT(*) FROM past_samples WHERE kind = 'steps' AND why = 'stale' AND substr(ts, 1, 4) = ?",
            [.text(prefix)])?.int ?? -1
        return (raw, rows, quarantined, result)
    }

    func test_futureDateSlot_reachesRawStorage_andIsNotSaved() async throws {
        let (raw, rows, quarantined, result) = try await syncWithOddDate(ChaosWorld.futureDateBCD, prefix: "2099")
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertTrue(raw, "the odd packet never reached raw storage")
        XCTAssertEqual(rows, 0, "a slot dated 2099 was saved")
        XCTAssertEqual(quarantined, 0, "a future slot is dropped, not quarantined as stale")
    }

    /// Stale-clock guard (docs/CHAOS.md, PR 136): a slot dated years back reaches raw storage, is excluded
    /// from `samples`, and is quarantined in `past_samples` (`why = 'stale'`).
    func test_pastDateSlot_reachesRawStorage_andIsQuarantined() async throws {
        let (raw, rows, quarantined, result) = try await syncWithOddDate(ChaosWorld.pastDateBCD, prefix: "2001")
        XCTAssertEqual(result.outcome, .complete)
        XCTAssertTrue(raw, "the odd packet never reached raw storage")
        XCTAssertEqual(rows, 0, "a slot dated 2001 was saved into samples")
        XCTAssertEqual(quarantined, 1, "a slot dated 2001 was not quarantined in past_samples")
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
        /// A slot dated 2001-01-01: quarantined into `past_samples` (`why = 'stale'`) by the 30-day
        /// past-date limit (`RingIngestor.pastLimitMinutes`), never written to `samples`.
        case pastDate
    }

    /// The faults the loop picks from: all of them.
    static let activeFaults = RingFault.allCases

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
    /// Round 4 (0.6.0): the phone's clock moves while the ring's stays (the clock put right by the network,
    /// daylight saving, a short trip), by hours that keep the phone's date. `atWrite` 0 moves it before
    /// the sync starts, n at the n-th request (not reached if the sync ends sooner: then it is tallied with
    /// "missed" after its name); the shift lasts to the end of this sync.
    var clockShift: (atWrite: Int, seconds: Int64)?

    var names: [String] {
        var out = faults.map { "\($0.fault)" }
        if cancelAtWrite != nil { out.append("background") }
        if killAtWrite != nil { out.append("killed") }
        if restartFirst { out.append("restart") }
        if unreachable { out.append("unreachable") }
        if let c = clockShift { out.append("phoneClock\(c.seconds >= 0 ? "+" : "")\(c.seconds / 3600)h@\(c.atWrite)") }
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
            // Moves that keep the phone's date (the sync starts at 08:00): a move that changes it is finding
            // 6, a known gap (`test_finding6_knownGap_…`, issue 191).
            let shifts: [Int64] = [-7 * 3600, -3600, 3600, 10 * 3600, 15 * 3600]
            let at = rng.next() % 3 == 0 ? 0 : 1 + Int(rng.next() % 30)
            t.clockShift = (at, shifts[Int(rng.next() % UInt64(shifts.count))])
        }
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
    let fake: FakeRing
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

    func engine(onProgress: (@Sendable (SyncProgress) -> Void)? = nil) -> SyncEngine {
        let clock = fake.clock
        let shift = phoneShift
        return SyncEngine(link: fake, history: history, buildMode: .owner, settingsWrites: false,
                          markerMode: { .owner }, wallNow: { SyncFixture.wall(after: clock.elapsed + .seconds(shift.seconds)) },
                          clock: clock, timeouts: SyncFixture.timeouts, onProgress: onProgress)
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
        let engine = self.engine(onProgress: progress.record)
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
