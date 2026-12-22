// RingHealthTests: the plan of one run. What is written, with which version, what is deleted, what is left
// alone (skipped groups, kept identifiers, kinds not asked, days outside the window), the sweep, the run stamp
// and the high-water mark, the order of groups and writes, and a night written whole.
// Source of truth: HealthPlan's documented rules (HealthPlan.swift). Synthetic rows only.
import XCTest
@testable import RingHealth
import RingStore
import RingTime

final class HealthPlanTests: XCTestCase {
    private func plan(_ wanted: HealthWanted, ledger: [HealthLedgerRow] = [], kinds: Set<HealthKind> = E.both,
                      stamp: Int64 = 1_000, sweep: Bool = false) -> [HealthGroupPlan] {
        HealthPlan.make(wanted: wanted, ledger: ledger, window: E.window, kinds: kinds, runStamp: stamp, sweep: sweep)
    }

    /// The ledger after a first run over the base rows at stamp 1000.
    private var firstLedger: [HealthLedgerRow] { E.applied(plan(E.wanted(E.base)), to: []) }

    func testFirstRunWritesAll() {
        let wanted = E.wanted(E.base)
        XCTAssertEqual(wanted.samples.count, 11)
        let plans = plan(wanted)
        // Oldest first: by day, a day's steps before the night that ends on it.
        XCTAssertEqual(plans.map(\.group), [HealthGroup(kind: .steps, day: E.d17), HealthGroup(kind: .steps, day: E.d18),
                                            HealthGroup(kind: .sleep, day: E.d18), HealthGroup(kind: .sleep, day: E.d19)])
        XCTAssertEqual(E.content(plans.flatMap(\.writes)), E.content(wanted.samples))
        XCTAssertTrue(plans.allSatisfy { $0.deletes.isEmpty && $0.replaced == 0 && $0.unchanged == 0 })
        XCTAssertTrue(plans.flatMap(\.writes).allSatisfy { $0.version == 1_000 })
        // The time zone the mapping chose is carried as it is.
        XCTAssertEqual(Set(plans.flatMap(\.writes).filter { $0.kind == .sleep }.map(\.timeZoneID)), ["Test/Fixed"])
    }

    func testSecondRunDoesNothing() {
        let ledger = firstLedger
        XCTAssertEqual(ledger.count, 11)
        XCTAssertEqual(plan(E.wanted(E.base), ledger: ledger, stamp: 2_000), [])
        // Every wanted sample is counted as unchanged in the full list.
        let all = HealthPlan.allGroups(wanted: E.wanted(E.base), ledger: ledger, window: E.window, kinds: E.both,
                                       runStamp: 2_000, sweep: false)
        XCTAssertEqual(all.reduce(0) { $0 + $1.unchanged }, 11)
        XCTAssertTrue(all.allSatisfy(\.isEmpty))
    }

    func testRereadNightReplacesAndDeletesLeftovers() {
        let rows = E.rows(nights: [E.d18: E.night18Reread, E.d19: E.night19])
        let plans = plan(E.wanted(rows), ledger: firstLedger, stamp: 2_000)
        XCTAssertEqual(plans.count, 1)
        let p = plans[0]
        XCTAssertEqual(p.group, HealthGroup(kind: .sleep, day: E.d18))
        // The same identifiers, moved 4 minutes, replaced with the next version; the place that is gone is deleted.
        XCTAssertEqual(p.writes.map(\.syncID), ["roshiring.sleep.2026-11-18.bed", "roshiring.sleep.2026-11-18.s000",
                                                "roshiring.sleep.2026-11-18.s001", "roshiring.sleep.2026-11-18.s002"])
        XCTAssertEqual(p.writes.map(\.start).first, H.unix("2026-11-17T23:04", -21600))
        XCTAssertTrue(p.writes.allSatisfy { $0.version == 2_000 })
        XCTAssertEqual(p.replaced, 4)
        XCTAssertEqual(p.unchanged, 0)
        XCTAssertEqual(p.deletes, ["roshiring.sleep.2026-11-18.s003"])
    }

    func testNightGoneDeletesGroup() {
        let rows = E.rows(nights: [E.d19: E.night19])
        let plans = plan(E.wanted(rows), ledger: firstLedger, stamp: 2_000)
        // A plan with deletes only is a plan like any other.
        XCTAssertEqual(plans, [HealthGroupPlan(group: HealthGroup(kind: .sleep, day: E.d18), writes: [],
                                               deletes: ["roshiring.sleep.2026-11-18.bed", "roshiring.sleep.2026-11-18.s000",
                                                         "roshiring.sleep.2026-11-18.s001", "roshiring.sleep.2026-11-18.s002",
                                                         "roshiring.sleep.2026-11-18.s003"])])
    }

    func testSkippedNightLeftUntouched() {
        // The night read again with two overlapping stages: the mapping skips the group.
        var overlapping = E.night18Reread
        overlapping.stages[1].start = H.m("2026-11-17T23:30")
        let rows = E.rows(nights: [E.d18: overlapping, E.d19: E.night19])
        let wanted = E.wanted(rows)
        XCTAssertEqual(wanted.skippedGroups, [HealthGroup(kind: .sleep, day: E.d18)])
        XCTAssertEqual(plan(wanted, ledger: firstLedger, stamp: 2_000), [])
        // A clock set with a new offset inside the night: the clock map does not place it; same result.
        let map = RingClockMap(sets: [H.set("2026-10-01T07:40:00", -21600), H.set("2026-11-18T03:00:00", -18000)],
                               zone: E.zone)
        let straddling = HealthMapping.wanted(E.rows(nights: [E.d18: E.night18Reread, E.d19: E.night19]), kinds: [.sleep],
                                              map: map, now: E.now, zone: E.zone)
        XCTAssertTrue(straddling.skippedGroups.contains(HealthGroup(kind: .sleep, day: E.d18)))
        let plans = plan(straddling, ledger: firstLedger, kinds: [.sleep], stamp: 2_000)
        XCTAssertFalse(plans.contains { $0.group == HealthGroup(kind: .sleep, day: E.d18) })
        // Nor does the sweep touch a skipped group.
        let swept = plan(wanted, ledger: [], stamp: 2_000, sweep: true)
        XCTAssertFalse(swept.contains { $0.group == HealthGroup(kind: .sleep, day: E.d18) })
        XCTAssertTrue(swept.allSatisfy { !$0.writes.isEmpty })
    }

    func testImportedDaysWritten() {
        // History imported later: days in the window that gained rows are written; a day before it is not.
        let imported = E.rows(steps: [E.point("2026-10-20T10:00", 50), E.point("2026-10-21T10:00", 60)] + E.steps,
                              nights: [H.day("2026-10-20"): H.night("2026-10-19T23:00", "2026-10-20T06:00", [("light", 300)]),
                                       H.day("2026-10-21"): H.night("2026-10-20T23:00", "2026-10-21T06:00", [("deep", 300)]),
                                       E.d18: E.night18, E.d19: E.night19])
        let plans = plan(E.wanted(imported), ledger: firstLedger, stamp: 2_000)
        XCTAssertEqual(plans.map(\.group), [HealthGroup(kind: .steps, day: H.day("2026-10-21")),
                                            HealthGroup(kind: .sleep, day: H.day("2026-10-21"))])
        XCTAssertEqual(E.ids(plans), ["roshiring.steps.2026-10-21T10:00", "roshiring.sleep.2026-10-21.bed",
                                      "roshiring.sleep.2026-10-21.s000"])
        XCTAssertTrue(plans.flatMap(\.writes).allSatisfy { $0.version == 2_000 })
        XCTAssertTrue(plans.allSatisfy { $0.replaced == 0 && $0.deletes.isEmpty })
    }

    func testOldLedgerRowsUntouched() {
        // Rows from days before the window, no longer wanted: neither deleted nor rewritten, with or without
        // the sweep, and also when a wanted sample outside the window is handed in.
        let old = [HealthLedgerRow(syncID: "roshiring.steps.2026-10-01T08:00", kind: .steps, day: H.day("2026-10-01"),
                                   start: 1, end: 901, value: 5, version: 10),
                   HealthLedgerRow(syncID: "roshiring.sleep.2026-10-20.bed", kind: .sleep, day: H.day("2026-10-20"),
                                   start: 1, end: 2, value: 0, version: 10)]
        var wanted = E.wanted(E.base)
        wanted.samples.append(HealthSample(syncID: "roshiring.steps.2026-10-01T08:00", kind: .steps, day: H.day("2026-10-01"),
                                           start: 1, end: 901, steps: 6))
        let ledger = old + firstLedger
        XCTAssertEqual(plan(wanted, ledger: ledger, stamp: 2_000), [])
        let swept = plan(wanted, ledger: ledger, stamp: 2_000, sweep: true)
        XCTAssertTrue(swept.allSatisfy { E.window.contains($0.group.day) })
        XCTAssertFalse(swept.flatMap(\.deletes).contains { old.map(\.syncID).contains($0) })
        XCTAssertFalse(E.ids(swept).contains("roshiring.steps.2026-10-01T08:00"))
    }

    func testRefusedKindLeftAlone() {
        // Sleep is no longer allowed: the night that changed and the night that is gone are not touched, and
        // the sleep rows stay; steps still go on.
        let rows = E.rows(steps: [E.point("2026-11-17T08:00", 101)] + E.steps.dropFirst(), nights: [E.d19: E.night18Reread])
        let wanted = E.wanted(rows)   // holds sleep samples too: the plan leaves them out
        let plans = plan(wanted, ledger: firstLedger, kinds: [.steps], stamp: 2_000)
        XCTAssertEqual(plans.map(\.group), [HealthGroup(kind: .steps, day: E.d17)])
        XCTAssertEqual(E.ids(plans), ["roshiring.steps.2026-11-17T08:00"])
        XCTAssertEqual(plans[0].deletes, [])
        // With the sweep too.
        XCTAssertTrue(plan(wanted, ledger: [], kinds: [.steps], stamp: 2_000, sweep: true).allSatisfy { $0.group.kind == .steps })
        // No kind at all: no plan.
        XCTAssertEqual(plan(wanted, ledger: firstLedger, kinds: [], stamp: 2_000, sweep: true), [])
    }

    func testVersionAlwaysGrows() {
        // The ledger holds versions from a run whose clock was ahead (5000); this run's stamp is 3000.
        let ahead = firstLedger.map { row -> HealthLedgerRow in var r = row; r.version = 5_000; return r }
        let rows = E.rows(steps: [E.point("2026-11-17T08:00", 101), E.point("2026-11-17T08:15", 200),
                                  E.point("2026-11-17T08:30", 7), E.point("2026-11-18T09:00", 300)])
        let plans = plan(E.wanted(rows), ledger: ahead, stamp: 3_000)
        let writes = Dictionary(uniqueKeysWithValues: plans.flatMap(\.writes).map { ($0.syncID, $0.version) })
        XCTAssertEqual(writes, ["roshiring.steps.2026-11-17T08:00": 5_001,   // replaced: the ledger's version + 1
                                "roshiring.steps.2026-11-17T08:30": 3_000])  // new: the run stamp
        XCTAssertEqual(plans.map(\.replaced), [1])
        // A stamp above the ledger wins.
        XCTAssertEqual(plan(E.wanted(rows), ledger: ahead, stamp: 9_000).flatMap(\.writes).map(\.version), [9_000, 9_000])
        // The largest version does not wrap.
        let top = ahead.map { row -> HealthLedgerRow in var r = row; r.version = .max; return r }
        XCTAssertEqual(plan(E.wanted(rows), ledger: top, stamp: 3_000).flatMap(\.writes).map(\.version), [.max, 3_000])
    }

    func testVersionAfterCrashWithClockBack() async throws {
        // Run 1 at t1: the stamp goes to the high-water mark before the save; the save lands in Health; the app
        // stops before the ledger write, so the ledger stays empty.
        let writer = FakeHealthWriter()
        var highWater: Int64?
        let t1 = E.now
        let stamp1 = HealthPlan.runStamp(now: t1, highWater: highWater)
        highWater = stamp1
        let plans1 = plan(E.wanted(E.base), ledger: [], stamp: stamp1)
        for p in plans1 { try await writer.save(p.writes) }
        let ledger: [HealthLedgerRow] = []
        XCTAssertEqual(writer.stored.count, 11)
        // The phone's clock is moved back an hour, and the night is read again with new values.
        let t0 = t1 - 3_600
        let rows = E.rows(nights: [E.d18: E.night18Reread, E.d19: E.night19])
        let stamp2 = HealthPlan.runStamp(now: t0, highWater: highWater)
        XCTAssertEqual(stamp2, stamp1 + 1)
        // The ledger is empty, so this run sweeps.
        let plans2 = plan(E.wanted(rows), ledger: ledger, stamp: stamp2, sweep: true)
        XCTAssertTrue(plans2.flatMap(\.writes).allSatisfy { $0.version > stamp1 })
        for p in plans2 {
            if !p.writes.isEmpty { try await writer.save(p.writes) }
            _ = try await writer.delete(syncIDs: p.deletes, kind: p.group.kind)
        }
        // Every new value replaced the old one: nothing was ignored, nothing is doubled, the gone place is deleted.
        XCTAssertEqual(writer.ignored, 0)
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(rows).samples))
        XCTAssertNil(writer.stored["roshiring.sleep.2026-11-18.s003"])
        // Without the high-water mark the stamp would be below the saved version, and Health would ignore it.
        XCTAssertLessThan(HealthPlan.runStamp(now: t0, highWater: nil), stamp1)
    }

    func testSweepOnEmptyLedger() {
        // Today's 12:00 slot has not ended: it is kept. A night that is written also deletes every
        // other identifier it can have. Days with no data and steps slots with none are left alone: this app may have
        // sent them, and they are the person's to keep.
        let rows = E.rows(steps: E.steps + [E.point("2026-11-19T12:00", 40)])
        let wanted = E.wanted(rows)
        XCTAssertEqual(wanted.keepIDs, ["roshiring.steps.2026-11-19T12:00"])
        let plans = plan(wanted, ledger: [], stamp: 1_000, sweep: true)
        XCTAssertEqual(plans.count, Set(wanted.samples.map(\.group)).count)
        XCTAssertEqual(plans.map(\.group), plans.map(\.group).sorted())
        let wantedIDs = Set(wanted.samples.map(\.syncID))
        let deletes = plans.flatMap(\.deletes)
        XCTAssertTrue(wantedIDs.isDisjoint(with: deletes))
        XCTAssertFalse(deletes.contains("roshiring.steps.2026-11-19T12:00"))
        XCTAssertEqual(deletes.count, Set(deletes).count)
        func group(_ kind: HealthKind, _ day: RingDay) -> HealthGroupPlan? {
            plans.first { $0.group == HealthGroup(kind: kind, day: day) }
        }
        XCTAssertEqual(group(.steps, E.d17)?.deletes, [])
        XCTAssertEqual(group(.steps, E.d17)?.writes.count, 2)
        XCTAssertEqual(group(.sleep, E.d18)?.deletes.count, 126 - 5)
        XCTAssertNil(group(.steps, E.window.lowerBound))
        XCTAssertNil(group(.sleep, E.window.lowerBound))
        XCTAssertEqual(deletes.count, 2 * 126 - wanted.samples.filter { $0.kind == .sleep }.count)
        // Without the sweep: no deletes at all.
        XCTAssertEqual(plan(wanted, ledger: [], stamp: 1_000, sweep: false).flatMap(\.deletes), [])
        // With ledger rows that are not wanted: deleted once.
        let stray = HealthLedgerRow(syncID: "roshiring.steps.2026-11-18T10:00", kind: .steps, day: E.d18, start: 1, end: 901,
                                    value: 3, version: 1)
        let both = plan(wanted, ledger: [stray], stamp: 1_000, sweep: true).flatMap(\.deletes)
        XCTAssertEqual(both.filter { $0 == stray.syncID }.count, 1)
    }

    // MARK: - Decisions

    func testRunStamp() {
        XCTAssertEqual(HealthPlan.runStamp(now: 100, highWater: nil), 100)
        XCTAssertEqual(HealthPlan.runStamp(now: 100, highWater: 50), 100)
        XCTAssertEqual(HealthPlan.runStamp(now: 100, highWater: 99), 100)
        XCTAssertEqual(HealthPlan.runStamp(now: 100, highWater: 100), 101)
        XCTAssertEqual(HealthPlan.runStamp(now: 100, highWater: 200), 201)
        XCTAssertEqual(HealthPlan.runStamp(now: 100, highWater: .max), .max)
    }

    func testEachComparedFieldRewritesAndTheTimeZoneDoesNot() {
        let ledger = firstLedger
        let base = E.wanted(E.base)
        func changed(_ change: (inout HealthSample) -> Void) -> [HealthGroupPlan] {
            var w = base
            let i = w.samples.firstIndex { $0.syncID == "roshiring.sleep.2026-11-18.s001" }!
            change(&w.samples[i])
            return plan(w, ledger: ledger, stamp: 2_000)
        }
        // One stage of a night: the night is written whole, each sample with the next version.
        let night = ["roshiring.sleep.2026-11-18.bed", "roshiring.sleep.2026-11-18.s000", "roshiring.sleep.2026-11-18.s001",
                     "roshiring.sleep.2026-11-18.s002", "roshiring.sleep.2026-11-18.s003"]
        for plans in [changed { $0.start -= 60 }, changed { $0.end += 60 }, changed { $0.sleep = .rem }] {
            XCTAssertEqual(E.ids(plans), night)
            XCTAssertEqual(plans.map(\.replaced), [5])
            XCTAssertEqual(plans.map(\.unchanged), [0])
            XCTAssertTrue(plans.flatMap(\.writes).allSatisfy { $0.version == 2_000 })
        }
        // A steps value: only that slot.
        var steps = base
        steps.samples[0].steps = 999
        XCTAssertEqual(E.ids(plan(steps, ledger: ledger, stamp: 2_000)), [steps.samples[0].syncID])
        XCTAssertEqual(plan(steps, ledger: ledger, stamp: 2_000).map(\.unchanged), [1])
        // The time zone alone (the ledger does not keep it): nothing is written.
        XCTAssertEqual(changed { $0.timeZoneID = nil }, [])
        var allZones = base
        for i in allZones.samples.indices { allZones.samples[i].timeZoneID = "Test/Other" }
        XCTAssertEqual(plan(allZones, ledger: ledger, stamp: 2_000), [])
    }

    func testNightWrittenWhole() {
        // One stage of the night of the 18th changed: its other samples are written too, each with max(stamp, its
        // ledger version + 1), and counted as replaced.
        let s000 = "roshiring.sleep.2026-11-18.s000"
        let ledger = firstLedger.map { row -> HealthLedgerRow in
            var r = row
            if r.syncID == s000 { r.version = 5_000 }
            return r
        }
        var changed = E.wanted(E.base)
        let i = changed.samples.firstIndex { $0.syncID == "roshiring.sleep.2026-11-18.s003" }!
        changed.samples[i].sleep = .rem
        let plans = plan(changed, ledger: ledger, stamp: 2_000)
        XCTAssertEqual(plans.map(\.group), [HealthGroup(kind: .sleep, day: E.d18)])
        XCTAssertEqual(plans[0].writes.map(\.syncID), ["roshiring.sleep.2026-11-18.bed", s000, "roshiring.sleep.2026-11-18.s001",
                                                       "roshiring.sleep.2026-11-18.s002", "roshiring.sleep.2026-11-18.s003"])
        XCTAssertEqual(plans[0].writes.map(\.version), [2_000, 5_001, 2_000, 2_000, 2_000])
        XCTAssertEqual(plans[0].replaced, 5)
        XCTAssertEqual(plans[0].unchanged, 0)
        XCTAssertEqual(plans[0].deletes, [])
        // A night whose only change is a stage gone: the stage is deleted and nothing is written.
        var fewer = E.wanted(E.base)
        fewer.samples.removeAll { $0.syncID == "roshiring.sleep.2026-11-18.s003" }
        XCTAssertEqual(plan(fewer, ledger: ledger, stamp: 2_000),
                       [HealthGroupPlan(group: HealthGroup(kind: .sleep, day: E.d18), deletes: ["roshiring.sleep.2026-11-18.s003"],
                                        unchanged: 4)])
        // A marked row never equals a wanted sample: its night is written whole.
        let marked = ledger.map { row -> HealthLedgerRow in
            var r = row
            if r.syncID == "roshiring.sleep.2026-11-19.s001" { r.value = HealthLedger.markValue }
            return r
        }
        let again = plan(E.wanted(E.base), ledger: marked, stamp: 2_000)
        XCTAssertEqual(again.map(\.group), [HealthGroup(kind: .sleep, day: E.d19)])
        XCTAssertEqual(again.map(\.replaced), [3])
    }

    func testOrderOfGroupsAndWrites() {
        // Groups by day, steps before sleep; writes and deletes in identifier order (in bed before s000, slots in
        // time order), whatever the order of the wanted samples.
        let wanted = E.wanted(E.base)
        var shuffled = wanted
        shuffled.samples.reverse()
        let plans = plan(wanted)
        XCTAssertEqual(plan(shuffled), plans)
        XCTAssertEqual(plans[0].writes.map(\.syncID), ["roshiring.steps.2026-11-17T08:00", "roshiring.steps.2026-11-17T08:15"])
        XCTAssertEqual(plans[2].writes.map(\.syncID).first, "roshiring.sleep.2026-11-18.bed")
        for p in plans {
            XCTAssertEqual(p.writes.map(\.syncID), p.writes.map(\.syncID).sorted())
            XCTAssertEqual(p.deletes, p.deletes.sorted())
        }
        // A ledger row no longer wanted is deleted in its own group's plan; the group order stays.
        let extra = HealthLedgerRow(syncID: "roshiring.steps.2026-11-17T10:00", kind: .steps, day: E.d17, start: 1, end: 901,
                                    value: 1, version: 1)
        let again = plan(wanted, ledger: [extra], stamp: 2_000, sweep: false)
        XCTAssertEqual(again.map(\.group), plans.map(\.group))
        XCTAssertEqual(again[0].deletes, ["roshiring.steps.2026-11-17T10:00"])
    }

    func testKeptIDNeitherWrittenNorDeleted() {
        // A slot kept by the mapping (here: handed in as kept and also as a sample) is neither written nor
        // deleted, with or without the sweep, even when the ledger holds it with another value.
        var wanted = E.wanted(E.base)
        let kept = "roshiring.steps.2026-11-18T09:00"
        wanted.keepIDs = [kept, "roshiring.steps.2026-11-18T09:15"]
        var ledger = firstLedger
        let i = ledger.firstIndex { $0.syncID == kept }!
        ledger[i].value = 1
        ledger.append(HealthLedgerRow(syncID: "roshiring.steps.2026-11-18T09:15", kind: .steps, day: E.d18, start: 1, end: 901,
                                      value: 2, version: 1))
        XCTAssertEqual(plan(wanted, ledger: ledger, stamp: 2_000), [])
        let swept = plan(wanted, ledger: ledger, stamp: 2_000, sweep: true)
        XCTAssertFalse(E.ids(swept).contains(kept))
        XCTAssertFalse(swept.flatMap(\.deletes).contains(kept))
        XCTAssertFalse(swept.flatMap(\.deletes).contains("roshiring.steps.2026-11-18T09:15"))
        XCTAssertNil(swept.first { $0.group == HealthGroup(kind: .steps, day: E.d18) })
    }

    func testPossibleIdentifiers() {
        let steps = HealthIDs.possible(HealthGroup(kind: .steps, day: E.d18))
        XCTAssertEqual(steps.count, 96)
        XCTAssertEqual(steps.first, "roshiring.steps.2026-11-18T00:00")
        XCTAssertEqual(steps[1], "roshiring.steps.2026-11-18T00:15")
        XCTAssertEqual(steps.last, "roshiring.steps.2026-11-18T23:45")
        let sleep = HealthIDs.possible(HealthGroup(kind: .sleep, day: E.d18))
        XCTAssertEqual(sleep.count, 126)
        XCTAssertEqual(sleep.first, "roshiring.sleep.2026-11-18.bed")
        XCTAssertEqual(sleep[1], "roshiring.sleep.2026-11-18.s000")
        XCTAssertEqual(sleep.last, "roshiring.sleep.2026-11-18.s124")
        XCTAssertEqual(Set(steps + sleep).count, 96 + 126)
        // Every identifier the mapping can make for that day is among them.
        for sample in E.wanted(E.base).samples where sample.day == E.d18 {
            XCTAssertTrue((sample.kind == .steps ? steps : sleep).contains(sample.syncID), sample.syncID)
        }
    }
}
