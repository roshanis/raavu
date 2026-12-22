// RingHealthTests: export runs against the in-memory writer. No duplicates over runs, a failure half-way, a
// stop between a save and the ledger write, a reinstall, removing everything, kinds that are not allowed, the
// sweep only on a ledger with no row but marks, the high-water mark, the report's counts, the writer's version
// rule, the marks that let the next run repair a group stopped half-way, a night written whole, a sample
// deleted by hand, and failures of the ledger.
// Source of truth: HealthExporter's and FakeHealthWriter's documented rules (HealthExporter.swift). Synthetic
// rows only.
import Foundation
import XCTest
@testable import RingHealth
import RingStore
import RingTime

final class HealthExporterTests: XCTestCase {
    private var ledger: HealthLedger!
    private var writer: FakeHealthWriter!
    private var high: MemoryHighWater!

    override func setUpWithError() throws {
        ledger = try HealthLedger.inMemory()
        writer = FakeHealthWriter()
        high = MemoryHighWater(writer: writer)
    }

    private func run(_ rows: HealthSourceRows = E.base, now: Int64 = E.now,
                     zone: any ZoneRules = E.zone) async -> HealthExportReport {
        await HealthExporter.run(rows: rows, ledger: ledger, writer: writer, highWater: high, map: E.map, zone: zone,
                                 now: now)
    }

    private func ledgerRows() throws -> [HealthLedgerRow] { try ledger.rows(kinds: E.both, window: E.everything) }

    /// The identifiers of the marked ledger rows (`HealthLedger.markValue`), sorted.
    private func marked() throws -> [String] {
        try ledgerRows().filter { $0.value == HealthLedger.markValue }.map(\.syncID).sorted()
    }

    private func sleepIDs(_ day: String, _ places: Int) -> [String] {
        ["roshiring.sleep.\(day).bed"] + (0..<places).map { "roshiring.sleep.\(day).s00\($0)" }
    }

    /// Makes every DELETE on the ledger's table fail (an INSERT OR REPLACE does not fire it: SQLite's
    /// recursive_triggers is off).
    private func failLedgerDeletes() throws {
        try ledger.connection.executeScript("""
            CREATE TRIGGER test_fail_delete BEFORE DELETE ON health_samples BEGIN SELECT RAISE(ABORT, 'test'); END;
            """)
    }

    private var reread: HealthSourceRows { E.rows(nights: [E.d18: E.night18Reread, E.d19: E.night19]) }

    /// Fails the writer's next call that is `n` calls from now (1 = the next one).
    private func failCall(_ n: Int, applying: Bool = false) {
        writer.failOnCall = writer.calls.count + n
        writer.applyThenFail = applying
    }

    // The fake destination stays authorised throughout. Only the app's own switches change.
    func test_P1_stepsOffAfterFirstSaveLeavesSleepRunningAndStepsCanCatchUp() async throws {
        // Start with a recorded night so this run has no first-install sweep.
        _ = await run(E.rows(steps: [], nights: [E.d19: E.night19]))
        let destination = try XCTUnwrap(writer)
        let before = destination.calls.count
        let gated = ForegroundOnlyWriter(base: destination, mayCall: { true }, mayWrite: { true },
                                         isKindEnabled: { $0 != .steps || destination.calls.count == before })
        let report = await HealthExporter.run(rows: E.base, ledger: ledger, writer: gated, highWater: high,
                                              map: E.map, zone: E.zone, now: E.now)
        XCTAssertFalse(report.failed)
        XCTAssertEqual(Array(destination.calls.dropFirst(before)), [
            .save(ids: E.steps.prefix(2).map { HealthIDs.steps(slot: $0.ts) }),
            .save(ids: sleepIDs("2026-11-18", 4))
        ])
        XCTAssertEqual(destination.samples.filter { $0.kind == .steps }.map(\.day), [E.d17, E.d17])
        XCTAssertEqual(E.content(try ledgerRows()), E.content(destination.samples))

        let retry = await run()
        XCTAssertEqual(retry.written, 1)
        XCTAssertEqual(E.content(destination.samples), E.content(E.wanted(E.base).samples))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(destination.samples))
    }

    func test_P1_sleepOffBetweenSaveAndDeletePreservesThePendingCorrection() async throws {
        _ = await run()
        let destination = try XCTUnwrap(writer)
        let before = destination.calls.count
        let gated = ForegroundOnlyWriter(base: destination, mayCall: { true }, mayWrite: { true },
                                         isKindEnabled: { $0 != .sleep || destination.calls.count == before })
        let report = await HealthExporter.run(rows: reread, ledger: ledger, writer: gated, highWater: high,
                                              map: E.map, zone: E.zone, now: E.now)
        XCTAssertEqual(Array(destination.calls.dropFirst(before)), [.save(ids: sleepIDs("2026-11-18", 3))])
        XCTAssertFalse(report.failed)
        XCTAssertEqual(report.deleted, 0)
        XCTAssertEqual(try marked(), sleepIDs("2026-11-18", 4))

        let retry = await run(reread)
        XCTAssertFalse(retry.failed)
        XCTAssertEqual(retry.deleted, 1)
        XCTAssertEqual(try marked(), [])
        XCTAssertEqual(E.content(destination.samples), E.content(E.wanted(reread).samples))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(destination.samples))
    }

    func test_P1_currentSwitchesGuardMixedSavesAndDeletesButAllowExplicitRemoval() async throws {
        _ = await run()
        let destination = try XCTUnwrap(writer)
        let before = destination.calls.count
        let gated = ForegroundOnlyWriter(base: destination, mayCall: { true }, mayWrite: { true },
                                         isKindEnabled: { $0 == .steps })
        do {
            try await gated.save(destination.samples)
            XCTFail("A mixed batch must be refused if any kind is off")
        } catch is ForegroundOnlyWriter.KindDisabled {}
        do {
            _ = try await gated.delete(syncIDs: sleepIDs("2026-11-18", 4), kind: .sleep)
            XCTFail("An ordinary delete needs the Sleep switch")
        } catch is ForegroundOnlyWriter.KindDisabled {}
        XCTAssertEqual(destination.calls.count, before)
        do {
            try await gated.forRemoval.save(destination.samples)
            XCTFail("Remove cannot send samples")
        } catch is ForegroundOnlyWriter.NotInForeground {}
        XCTAssertEqual(destination.calls.count, before)
        let removal = await HealthExporter.removeAll(ledger: ledger, writer: gated.forRemoval, window: E.window)
        XCTAssertFalse(removal.failed)
        XCTAssertEqual(removal.removed, 11)
        XCTAssertTrue(destination.stored.isEmpty)
        XCTAssertTrue(try ledger.isEmpty())
        XCTAssertEqual(gated.status(.sleep), .refused)
    }

    func test_P1_stepsOffAfterMarkingLeavesOnlyTheStartedGroupPending() async throws {
        _ = await run(E.rows(steps: [], nights: [E.d19: E.night19]))
        let destination = try XCTUnwrap(writer)
        let switches = FakeHealthWriter()
        let before = destination.calls.count
        let gated = ForegroundOnlyWriter(base: destination, mayCall: { true }, mayWrite: {
            // Eligibility was checked while planning. Revoke Steps while awaiting the first save.
            switches.revoke(.steps)
            return true
        }, isKindEnabled: { switches.status($0) == .allowed })
        let report = await HealthExporter.run(rows: E.base, ledger: ledger, writer: gated, highWater: high,
                                              map: E.map, zone: E.zone, now: E.now)
        XCTAssertFalse(report.failed)
        XCTAssertEqual(Array(destination.calls.dropFirst(before)), [.save(ids: sleepIDs("2026-11-18", 4))])
        XCTAssertEqual(try marked(), E.steps.prefix(2).map { HealthIDs.steps(slot: $0.ts) }.sorted())
        XCTAssertFalse(destination.samples.contains { $0.kind == .steps })

        let retry = await run(now: E.now + 60)
        XCTAssertFalse(retry.failed)
        XCTAssertEqual(try marked(), [])
        XCTAssertEqual(E.content(destination.samples), E.content(E.wanted(E.base).samples))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(destination.samples))
    }

    func test_P1_switchChangesWhileWaitingForTheForegroundCheck() async throws {
        let destination = try XCTUnwrap(writer)
        let switches = FakeHealthWriter()
        let gated = ForegroundOnlyWriter(base: destination, mayCall: { false }, mayWrite: {
            switches.revoke(.steps)
            return true
        }, isKindEnabled: { switches.status($0) == .allowed })
        XCTAssertEqual(gated.status(.steps), .allowed)
        let steps = E.wanted(E.base, kinds: [.steps]).samples
        do {
            try await gated.save(steps)
            XCTFail("The last check must follow the wait")
        } catch is ForegroundOnlyWriter.KindDisabled {}
        do {
            _ = try await gated.forRemoval.deleteAllFromThisApp(.sleep, knownIDs: [])
            XCTFail("Remove must still require an unlocked phone in the foreground")
        } catch is ForegroundOnlyWriter.NotInForeground {}
        XCTAssertTrue(destination.calls.isEmpty)
    }

    func testNoDuplicatesAfterTwoRunsAndARereadNight() async throws {
        let first = await run()
        XCTAssertFalse(first.failed)
        let callsAfterFirst = writer.calls.count
        let second = await run()
        XCTAssertEqual(writer.calls.count, callsAfterFirst)   // nothing to do: no call
        XCTAssertEqual(second, HealthExportReport(at: E.now, unchanged: 11))
        let reread = E.rows(nights: [E.d18: E.night18Reread, E.d19: E.night19])
        let third = await run(reread, now: E.now + 600)
        XCTAssertFalse(third.failed)
        // The store holds exactly the wanted set, and the ledger the same.
        let wanted = E.wanted(reread, now: E.now + 600)
        XCTAssertEqual(E.content(writer.samples), E.content(wanted.samples))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(wanted.samples))
        XCTAssertEqual(writer.ignored, 0)
        // The ledger keeps the versions Health holds.
        XCTAssertEqual(try ledgerRows().map(\.version).sorted(), writer.samples.map(\.version).sorted())
        XCTAssertEqual(Set(writer.samples.filter { $0.day == E.d18 && $0.kind == .sleep }.map(\.version)), [E.now + 600])
    }

    func testFailureMidRunKeepsLedgerAndNextRunCatchesUp() async throws {
        _ = await run()
        let before = try ledgerRows()
        // Four groups to apply, in this order: a steps slot of the 17th, a steps slot of the 18th, the night of
        // the 18th read again (save and delete), the night of the 19th read again. The delete of the 18th's
        // night fails.
        var night19 = E.night19
        night19.end = H.m("2026-11-19T06:45")
        let changed = E.rows(steps: [E.point("2026-11-17T08:00", 150), E.point("2026-11-17T08:15", 200),
                                     E.point("2026-11-18T09:00", 350)],
                             nights: [E.d18: E.night18Reread, E.d19: night19])
        let callsBefore = writer.calls.count
        failCall(4)
        let report = await run(changed)
        // Unchanged: the slot of 08:15 only. The night of the 19th has a changed in-bed sample, so it is written
        // whole and its two stages are not counted as unchanged.
        XCTAssertEqual(report, HealthExportReport(at: E.now, written: 0, replaced: 2, deleted: 0, unchanged: 1 + 0 + 0 + 0,
                                                  skipped: 0, clockSkips: 0, groupsLeft: 2, failed: true))
        XCTAssertEqual(Array(writer.calls[callsBefore...]), [
            .save(ids: ["roshiring.steps.2026-11-17T08:00"]),
            .save(ids: ["roshiring.steps.2026-11-18T09:00"]),
            .save(ids: ["roshiring.sleep.2026-11-18.bed", "roshiring.sleep.2026-11-18.s000",
                        "roshiring.sleep.2026-11-18.s001", "roshiring.sleep.2026-11-18.s002"]),
            .delete(ids: ["roshiring.sleep.2026-11-18.s003"], kind: .sleep),
        ])
        // The first two groups are recorded; the failed group holds its marks; the group after it keeps its old
        // rows.
        let after = try ledgerRows()
        let steps = ["roshiring.steps.2026-11-17T08:00", "roshiring.steps.2026-11-18T09:00"]
        XCTAssertEqual(after.filter { steps.contains($0.syncID) }.map(\.value), [150, 350])
        XCTAssertEqual(after.filter { $0.day == E.d17 && !steps.contains($0.syncID) },
                       before.filter { $0.day == E.d17 && !steps.contains($0.syncID) })
        XCTAssertEqual(try marked(), sleepIDs("2026-11-18", 4))
        XCTAssertEqual(after.filter { $0.kind == .sleep && $0.day == E.d19 }, before.filter { $0.kind == .sleep && $0.day == E.d19 })
        // The next run catches up: Health and the ledger hold exactly the wanted set.
        writer.failOnCall = nil
        let next = await run(changed)
        XCTAssertFalse(next.failed)
        XCTAssertEqual(next.replaced, 4 + 3)
        XCTAssertEqual(next.deleted, 1)
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(changed).samples))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(E.wanted(changed).samples))
        XCTAssertEqual(writer.ignored, 0)
    }

    func testCrashAfterSaveBeforeLedgerReplacesNotDuplicates() async throws {
        _ = await run()
        let before = try ledgerRows()
        // The night is read again; its save lands in Health, then the app stops before the ledger write.
        failCall(1, applying: true)
        let crashed = await run(E.rows(nights: [E.d18: E.night18Reread, E.d19: E.night19]))
        XCTAssertTrue(crashed.failed)
        // The other groups keep their rows; the night's rows are its marks.
        let notNight = { (row: HealthLedgerRow) in !(row.kind == .sleep && row.day == E.d18) }
        XCTAssertEqual(try ledgerRows().filter(notNight), before.filter(notNight))
        XCTAssertEqual(try marked(), sleepIDs("2026-11-18", 4))
        XCTAssertEqual(writer.stored["roshiring.sleep.2026-11-18.bed"]?.start, H.unix("2026-11-17T23:04", -21600))
        let savedVersion = try XCTUnwrap(writer.stored["roshiring.sleep.2026-11-18.bed"]).version
        // The next run, with the phone's clock moved back ten minutes, finds the night changed once more.
        writer.failOnCall = nil
        var again = E.night18Reread
        again.start = H.m("2026-11-17T23:08")
        for i in again.stages.indices { again.stages[i].start = again.stages[i].start!.adding(minutes: 4) }
        let rows = E.rows(nights: [E.d18: again, E.d19: E.night19])
        let report = await run(rows, now: E.now - 600)
        XCTAssertFalse(report.failed)
        // Same identifiers, greater versions: replaced, not doubled, nothing ignored.
        XCTAssertGreaterThan(try XCTUnwrap(writer.stored["roshiring.sleep.2026-11-18.bed"]).version, savedVersion)
        XCTAssertEqual(writer.ignored, 0)
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(rows, now: E.now - 600).samples))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(writer.samples))
    }

    func testReinstallReplacesAndSweeps() async throws {
        // An earlier install wrote the window with older values and versions, plus places that are not wanted
        // now and a day before the window. The ledger and the high-water mark are gone.
        let old = E.now - 10 * 86_400
        let wanted = E.wanted(E.base)
        var seeded = wanted.samples.map { s -> HealthSample in
            var o = s
            o.start -= 120
            o.version = old
            if o.kind == .steps { o.steps = 1 }
            return o
        }
        func extra(_ id: String, _ kind: HealthKind, _ day: String) -> HealthSample {
            HealthSample(syncID: id, kind: kind, day: H.day(day), start: 1, end: 2, steps: kind == .steps ? 5 : nil,
                         sleep: kind == .sleep ? .core : nil, version: old)
        }
        let leftovers = [extra("roshiring.sleep.2026-11-18.s004", .sleep, "2026-11-18"),
                         extra("roshiring.sleep.2026-11-18.s005", .sleep, "2026-11-18"),
                         extra("roshiring.steps.2026-11-17T23:00", .steps, "2026-11-17")]
        let beforeWindow = extra("roshiring.steps.2026-10-01T08:00", .steps, "2026-10-01")
        seeded += leftovers + [beforeWindow]
        writer.seed(seeded)
        XCTAssertTrue(writer.calls.isEmpty)
        let report = await run()
        XCTAssertFalse(report.failed)
        // After one run Health holds the wanted set; the day before the window stays as it was.
        XCTAssertEqual(E.content(writer.samples.filter { $0.syncID != beforeWindow.syncID }), E.content(wanted.samples))
        XCTAssertEqual(writer.stored[beforeWindow.syncID], beforeWindow)
        XCTAssertEqual(report.written, 11)
        XCTAssertEqual(report.deleted, 3)
        XCTAssertEqual(E.content(try ledgerRows()), E.content(wanted.samples))
    }

    func testRemoveAllEmptiesLedgerAndStore() async throws {
        _ = await run()
        let callsBefore = writer.calls.count
        let known = try ledger.allSyncIDs()
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertEqual(result.removed, 11)
        XCTAssertFalse(result.failed)
        XCTAssertTrue(writer.stored.isEmpty)
        XCTAssertTrue(try ledger.isEmpty())
        // One call per kind, with the ledger's identifiers and every possible one in the window.
        let calls = Array(writer.calls[callsBefore...])
        XCTAssertEqual(calls.count, 2)
        guard case .deleteAll(.steps, let stepsIDs) = calls[0], case .deleteAll(.sleep, let sleepIDs) = calls[1] else {
            return XCTFail("\(calls)")
        }
        XCTAssertEqual(stepsIDs.count, 30 * 96)
        XCTAssertEqual(sleepIDs.count, 30 * 126)
        XCTAssertTrue(Set(known).isSubset(of: stepsIDs + sleepIDs))
        XCTAssertEqual(stepsIDs, stepsIDs.sorted())
    }

    // MARK: - Decisions

    func testHighWaterStoredBeforeTheFirstWriterCall() async throws {
        _ = await run()
        XCTAssertEqual(high.stores, [E.now])
        XCTAssertEqual(high.callsAtStore, [0])
        // A run with nothing to do stores nothing.
        _ = await run()
        XCTAssertEqual(high.stores, [E.now])
        // The first save of a run fails: the stamp was stored all the same.
        failCall(1)
        let failed = await run(E.rows(nights: [E.d18: E.night18Reread, E.d19: E.night19]), now: E.now - 60)
        XCTAssertTrue(failed.failed)
        XCTAssertEqual(failed.groupsLeft, 1)
        XCTAssertEqual(high.stores, [E.now, E.now + 1])
    }

    func testHighWaterUntouchedWhenTheRunFailsBeforeItsFirstSave() async throws {
        try ledger.connection.executeScript("DROP TABLE health_samples;")
        let report = await run()
        XCTAssertEqual(report, HealthExportReport(at: E.now, failed: true))
        XCTAssertEqual(high.stores, [])
        XCTAssertNil(high.value)
        XCTAssertTrue(writer.calls.isEmpty)
    }

    func testRefusedKindLeftAloneByTheRun() async throws {
        _ = await run()
        let sleepRows = try ledger.rows(kinds: [.sleep], window: E.everything)
        let sleepStored = writer.samples.filter { $0.kind == .sleep }
        writer.revoke(.sleep)
        let callsBefore = writer.calls.count
        // The night of the 18th is gone and the 19th's changed; a slot changed.
        let rows = E.rows(steps: [E.point("2026-11-17T08:00", 101)] + E.steps.dropFirst(), nights: [E.d19: E.night18Reread])
        let report = await run(rows)
        XCTAssertFalse(report.failed)
        XCTAssertEqual(Array(writer.calls[callsBefore...]), [.save(ids: ["roshiring.steps.2026-11-17T08:00"])])
        XCTAssertEqual(try ledger.rows(kinds: [.sleep], window: E.everything), sleepRows)
        XCTAssertEqual(writer.samples.filter { $0.kind == .sleep }, sleepStored)
        // The report counts steps only.
        XCTAssertEqual(report, HealthExportReport(at: E.now, replaced: 1, unchanged: 2))
        // A kind never asked about is left alone the same way; with no kind allowed the run does nothing.
        writer.statuses = [.steps: .notAsked, .sleep: .refused]
        let none = await run(E.rows(nights: [:]))
        XCTAssertEqual(none, HealthExportReport(at: E.now))
        XCTAssertEqual(writer.calls.count, callsBefore + 1)
    }

    func testSweepOnlyWhileTheLedgerHoldsNoRecordedRow() async throws {
        // First run on an empty ledger: every group in the window is swept, days with no data too.
        _ = await run()
        let deletes = writer.calls.compactMap { call -> [String]? in
            if case .delete(let ids, _) = call { return ids } else { return nil }
        }
        XCTAssertEqual(deletes.count, 60)
        XCTAssertEqual(deletes.flatMap { $0 }.count, 30 * (96 + 126) - 11)
        // Later runs find recorded rows and do not sweep: a sample in Health the ledger does not know stays.
        let stray = HealthSample(syncID: "roshiring.steps.2026-11-18T10:00", kind: .steps, day: E.d18, start: 1, end: 901,
                                 steps: 9, version: 1)
        writer.seed([stray])
        let callsBefore = writer.calls.count
        _ = await run()
        XCTAssertEqual(writer.calls.count, callsBefore)
        XCTAssertEqual(writer.stored[stray.syncID], stray)
    }

    func testReportCounts() async throws {
        // Today's 12:00 slot has not ended (kept, not counted); a slot of 0 steps is skipped.
        let rows = E.rows(steps: E.steps + [E.point("2026-11-18T10:00", 0), E.point("2026-11-19T12:00", 5)])
        let first = await run(rows)
        XCTAssertEqual(first, HealthExportReport(at: E.now, written: 11, skipped: 1))
        // The night of the 18th read again, with a clock set inside it: the night is skipped, counted as a clock
        // skip, and its rows stay.
        let sleep18 = try ledger.rows(kinds: [.sleep], window: E.d18...E.d18)
        let map = RingClockMap(sets: [H.set("2026-10-01T07:40:00", -21600), H.set("2026-11-18T03:00:00", -18000)],
                               zone: E.zone)
        let report = await HealthExporter.run(rows: E.rows(nights: [E.d18: E.night18Reread, E.d19: E.night19]), ledger: ledger,
                                              writer: writer, highWater: high, map: map, zone: E.zone, now: E.now)
        XCTAssertFalse(report.failed)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(report.clockSkips, 1)
        XCTAssertEqual(try ledger.rows(kinds: [.sleep], window: E.d18...E.d18), sleep18)
    }

    func testDeleteOnlyGroupIsAGroup() async throws {
        _ = await run()
        // The night of the 18th is gone (a plan with deletes only) and a slot of the 18th changed. The first call
        // fails: both plans are left.
        let gone = E.rows(steps: [E.point("2026-11-17T08:00", 100), E.point("2026-11-17T08:15", 200),
                                  E.point("2026-11-18T09:00", 301)],
                          nights: [E.d19: E.night19])
        failCall(1)
        let failed = await run(gone)
        XCTAssertEqual(writer.calls.last, .save(ids: ["roshiring.steps.2026-11-18T09:00"]))
        XCTAssertEqual(failed, HealthExportReport(at: E.now, unchanged: 2 + 3, groupsLeft: 2, failed: true))
        writer.failOnCall = nil
        let next = await run(gone)
        XCTAssertEqual(next, HealthExportReport(at: E.now, replaced: 1, deleted: 5, unchanged: 5))
        XCTAssertEqual(Array(writer.calls.suffix(2)), [
            .save(ids: ["roshiring.steps.2026-11-18T09:00"]),
            .delete(ids: ["roshiring.sleep.2026-11-18.bed", "roshiring.sleep.2026-11-18.s000", "roshiring.sleep.2026-11-18.s001",
                          "roshiring.sleep.2026-11-18.s002", "roshiring.sleep.2026-11-18.s003"], kind: .sleep),
        ])
    }

    func testRemoveAllWhenOneKindFails() async throws {
        _ = await run()
        let stepsRows = try ledger.rows(kinds: [.steps], window: E.everything)
        failCall(1)
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.removed, 8)
        // Steps failed: their rows and samples stay. Sleep went on: removed from Health and the ledger.
        XCTAssertEqual(try ledgerRows().map(\.syncID), stepsRows.map(\.syncID))
        XCTAssertTrue(try ledger.holdsOnlyMarks())
        XCTAssertEqual(writer.samples.map(\.kind), [.steps, .steps, .steps])
        // Trying again removes the rest.
        let again = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertEqual(again.removed, 3)
        XCTAssertFalse(again.failed)
        XCTAssertTrue(try ledger.isEmpty())
        XCTAssertTrue(writer.stored.isEmpty)
    }

    func testRemoveAllWithAKindNotAllowed() async throws {
        _ = await run()
        writer.revoke(.sleep)
        let callsBefore = writer.calls.count
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertEqual(result.removed, 3)
        XCTAssertFalse(result.failed)
        // Sleep cannot be deleted by this app any more: it stays in Health, the ledger still knows it, and the
        // report says so.
        XCTAssertEqual(result.refused, [.sleep])
        XCTAssertEqual(result.gone, [.steps])
        XCTAssertEqual(writer.calls.count, callsBefore + 1)
        XCTAssertEqual(writer.samples.map(\.kind), Array(repeating: .sleep, count: 8))
        XCTAssertEqual(try ledger.allSyncIDs(kind: .sleep).count, 8)
        XCTAssertTrue(try ledger.allSyncIDs(kind: .steps).isEmpty)
        // Allowed again: the same removal finishes.
        writer.statuses[.sleep] = .allowed
        let again = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertEqual(again.refused, [])
        XCTAssertTrue(writer.stored.isEmpty)
        XCTAssertTrue(try ledger.isEmpty())
    }

    func testRemoveAllOfAKindNeverSentIsNotCalledRefused() async throws {
        writer.revoke(.sleep)
        _ = await run()
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertEqual(result.refused, [])
        XCTAssertFalse(result.failed)
    }

    // MARK: entries left in Health by Delete all my data (D8)

    /// A new ledger and a note, as after the deletion.
    private func forgetLedger(keeping kinds: Set<HealthKind> = [.steps, .sleep]) throws -> HealthKept {
        ledger = try HealthLedger.inMemory()
        var kept = HealthKept()
        for kind in kinds { kept.keep(kind, through: E.d19) }
        return kept
    }

    private func run(_ rows: HealthSourceRows, kept: HealthKept) async -> HealthExportReport {
        await HealthExporter.run(rows: rows, ledger: ledger, writer: writer, highWater: high, kept: kept, map: E.map,
                                 zone: E.zone, now: E.now + 86_400)
    }

    /// Every order of what can come after the deletion: the ring's history is empty, still holds the days (one night cut
    /// differently, one step count changed), loses them again, and a save that fails in between.
    func test_D8_whatIsLeftInHealthIsNeverChangedByALaterExport() async throws {
        _ = await run()
        let before = writer.stored
        let empty = E.rows(steps: [], nights: [:])
        let zero = E.rows(steps: E.steps.map { SeriesPoint(ts: $0.ts, value: 0) }, nights: [:])
        let kept = try forgetLedger()
        let callsBefore = writer.calls.count
        for rows in [empty, reread, empty, zero, reread, reread, zero, empty] {
            let report = await run(rows, kept: kept)
            XCTAssertFalse(report.failed)
            XCTAssertEqual(writer.stored, before)
        }
        XCTAssertEqual(writer.calls.count, callsBefore, "Health isn't called for those days at all")
        XCTAssertTrue(try ledger.isEmpty())
    }

    /// The same with days after the note, whose first save fails: they are sent on the next run, the days before never.
    func test_D8_aFailedSaveOfALaterDayTouchesNothingLeftInHealth() async throws {
        _ = await run(E.rows(nights: [E.d18: E.night18]))
        let before = writer.stored
        ledger = try HealthLedger.inMemory()
        var kept = HealthKept()
        for kind in HealthKind.allCases { kept.keep(kind, through: E.d18) }
        failCall(1)
        let failed = await run(E.base, kept: kept)
        XCTAssertTrue(failed.failed)
        XCTAssertEqual(writer.stored, before)
        writer.failOnCall = nil
        let next = await run(E.base, kept: kept)
        XCTAssertFalse(next.failed)
        XCTAssertEqual(writer.stored.filter { $0.value.day <= E.d18 }, before)
        XCTAssertTrue(writer.samples.contains { $0.day == E.d19 })
        // The later days are the app's own: gone from the history, gone from Health.
        _ = await run(E.rows(steps: [], nights: [:]), kept: kept)
        XCTAssertEqual(writer.stored, before)
    }

    func test_D8_withoutTheNoteTheFirstExportWouldDeleteThem() async throws {
        _ = await run()
        _ = try forgetLedger()
        _ = await run(E.rows(steps: [], nights: [:]), kept: HealthKept())
        XCTAssertTrue(writer.stored.isEmpty, "the sweep the note is there for")
    }

    func test_D8_daysAfterTheNoteAndKindsWithoutOneAreSentAsAlways() async throws {
        let kept = try forgetLedger(keeping: [.sleep])
        var early = HealthKept()
        early.keep(.sleep, through: E.d18)
        XCTAssertNotEqual(kept, early)
        let report = await run(E.base, kept: early)
        XCTAssertFalse(report.failed)
        XCTAssertEqual(Set(writer.samples.filter { $0.kind == .sleep }.map(\.day)), [E.d19])
        XCTAssertFalse(writer.samples.filter { $0.kind == .steps }.isEmpty)
    }

    private func noteFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("health-kept-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func test_D8_theNoteIsTheLastDaySentAndMergesWithAnEarlierOne() throws {
        let folder = try noteFolder()
        let note = folder.appendingPathComponent("note"), path = folder.appendingPathComponent("ledger.db").path
        func kept() throws -> HealthKept { try HealthKept.load(note, today: E.d18) }
        XCTAssertTrue(try kept().isEmpty)
        // An empty ledger, or none, leaves nothing to remember.
        try HealthKept.remember(ledgerPath: path, note: note, today: E.d18)
        try HealthKept.remember(ledgerPath: nil, note: note, today: E.d18)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
        // The last day of each kind, not today: a day sent before travelling back counts, and one weeks ago doesn't
        // hold back what was never sent. A mark counts too.
        func add(_ id: String, _ kind: String, _ day: String, value: Int) throws {
            let db = try HealthLedger(path: path)
            try db.connection.execute("INSERT INTO health_samples VALUES (?, ?, ?, 1, 2, ?, 4)",
                                      [.text(id), .text(kind), .text(day), .integer(Int64(value))])
        }
        try add("a", "steps", "2026-11-01", value: 3)
        try add("b", "steps", "2026-11-19", value: HealthLedger.markValue)
        try add("c", "sleep", "2026-10-20", value: 3)
        try HealthKept.remember(ledgerPath: path, note: note, today: E.d18)
        XCTAssertEqual(try kept().through(.steps), E.d19)
        XCTAssertEqual(try kept().through(.sleep)?.iso, "2026-10-20")
        // Again after the ledger is gone (a deletion that was cut short), and with a new ledger that ends earlier.
        try FileManager.default.removeItem(atPath: path)
        try HealthKept.remember(ledgerPath: nil, note: note, today: E.d18)
        try add("d", "steps", "2026-11-02", value: 3)
        try HealthKept.remember(ledgerPath: path, note: note, today: E.d18)
        XCTAssertEqual(try kept().through(.steps), E.d19)
        XCTAssertEqual(try kept().through(.sleep)?.iso, "2026-10-20")
        // A ledger that can't be read: both kinds, two days past today.
        try Data("not a database, and long enough to be read as one".utf8).write(to: URL(fileURLWithPath: path))
        try HealthKept.remember(ledgerPath: path, note: note, today: E.d19)
        for kind in HealthKind.allCases { XCTAssertEqual(try kept().through(kind)?.iso, "2026-11-21") }
        // Nothing left in Health: the file goes.
        var last = try kept()
        last.forget(.steps)
        last.forget(.sleep)
        try last.write(note)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["ledger.db"])
        try last.write(note)
    }

    /// What this app never writes says nothing about the days, so everything is left alone, and that is written down:
    /// sending goes on after those days. A note that can't be read or written at all stops everything.
    func test_D8_aNoteThatMakesNoSenseLeavesEverythingAlone() throws {
        let folder = try noteFolder(), note = folder.appendingPathComponent("note")
        for text in ["", "{}", "[]", "{\"version\":1}", "{\"version\":2,\"steps\":\"2026-11-18\"}", "{\"steps\":\"2026-11-18\"}",
                     "{\"version\":1,\"steps\":\"soon\",\"sleep\":\"2026-11-18\"}"] {
            try Data(text.utf8).write(to: note)
            for _ in 0..<2 {
                let kept = try HealthKept.load(note, today: E.d19)
                for kind in HealthKind.allCases { XCTAssertEqual(kept.through(kind)?.iso, "2026-11-21", text) }
            }
            // Written once: the days don't move on with every look.
            XCTAssertEqual(try HealthKept.load(note, today: E.d19.adding(days: 9)!).through(.steps)?.iso, "2026-11-21")
            // Also when a deletion finds it with no ledger left.
            try Data(text.utf8).write(to: note)
            try HealthKept.remember(ledgerPath: nil, note: note, today: E.d19)
            XCTAssertEqual(try HealthKept.load(note, today: E.d19).through(.sleep)?.iso, "2026-11-21", text)
        }
        // A folder has the note's name.
        try FileManager.default.removeItem(at: note)
        try FileManager.default.createDirectory(at: note.appendingPathComponent("in-it"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try HealthKept.load(note, today: E.d19))
        XCTAssertThrowsError(try HealthKept.remember(ledgerPath: nil, note: note, today: E.d19))
    }

    /// Sleep was left in Health by an earlier deletion and Health no longer allows it. The new ledger knows nothing of
    /// it, the note does: the next deletion is told.
    func test_D8_whatAnEarlierDeletionLeftCountsAsRefused() async throws {
        let note = try noteFolder().appendingPathComponent("note")
        _ = await run()
        let kept = try forgetLedger()
        try kept.write(note)
        writer.revoke(.sleep)
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
        XCTAssertEqual(result.refused, [.sleep])
        XCTAssertEqual(result.gone, [.steps])
        XCTAssertFalse(result.failed)
        let left = try HealthKept.load(note, today: E.d19)
        XCTAssertNil(left.through(.steps))
        XCTAssertEqual(left.through(.sleep), E.d19)
        writer.statuses[.sleep] = .allowed
        let again = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
        XCTAssertEqual(again.gone, E.both)
        XCTAssertTrue(writer.stored.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
    }

    /// The entries are gone but the note can't be removed: said as a failure, since it would hold exports back.
    func test_D8_aNoteThatCannotBeUpdatedIsAFailure() async throws {
        let note = try noteFolder().appendingPathComponent("note")
        try FileManager.default.createDirectory(at: note.appendingPathComponent("in-it"), withIntermediateDirectories: true)
        writer.revoke(.sleep)
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.refused, [.sleep], "a note that can't be read counts as naming both")
    }

    /// Only the known identifiers could be deleted. That stays known over a restart and a refusal, until a delete by
    /// source has worked, and what is still wanted is sent again afterwards.
    func test_D8_aRemovalByIdentifiersStaysUnresolvedUntilItIsWhole() async throws {
        _ = await run()
        let old = HealthSample(syncID: "roshiring.steps.2026-08-01T08:00", kind: .steps, day: RingDay(iso: "2026-08-01")!,
                               start: 1, end: 901, steps: 10, version: 1)
        writer.seed([old])
        writer.byIDOnly = true
        for _ in 0..<2 {
            let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
            XCTAssertFalse(result.failed)
            XCTAssertEqual(result.byIDOnly, E.both)
            XCTAssertEqual(result.gone, [])
            XCTAssertEqual(writer.samples, [old])
        }
        XCTAssertTrue(try ledger.holdsOnlyMarks())
        XCTAssertFalse(try ledger.isEmpty())
        writer.revoke(.steps)
        let refused = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertEqual(refused.refused, [.steps])
        writer.statuses[.steps] = .allowed
        writer.byIDOnly = false
        // Sending turned on again instead: everything still wanted is back.
        _ = await run()
        XCTAssertEqual(E.content(writer.samples.filter { $0 != old }), E.content(E.wanted(E.base).samples))
        let whole = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertEqual(whole.gone, E.both)
        XCTAssertTrue(writer.stored.isEmpty)
        XCTAssertTrue(try ledger.isEmpty())
    }

    /// A stop after Health deleted and before the ledger knows: the next export writes again what it still wants.
    func testARemovalCutShortLeavesNothingTheLedgerWronglyCallsSent() async throws {
        _ = await run()
        failCall(1, applying: true)
        let cut = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertTrue(cut.failed)
        writer.failOnCall = nil
        _ = await run()
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(E.base).samples))
    }

    func testFakeWriterFollowsTheVersionRule() async throws {
        let a = HealthSample(syncID: "roshiring.steps.2026-11-18T08:00", kind: .steps, day: E.d18, start: 1, end: 901,
                             steps: 10, version: 5)
        var b = a
        b.steps = 20
        try await writer.save([a])
        try await writer.save([b])                    // equal version: ignored
        XCTAssertEqual(writer.stored[a.syncID]?.steps, 10)
        b.version = 4
        try await writer.save([b])                    // smaller: ignored
        XCTAssertEqual(writer.stored[a.syncID]?.steps, 10)
        XCTAssertEqual(writer.ignored, 2)
        b.version = 6
        try await writer.save([b])                    // greater: replaces
        XCTAssertEqual(writer.stored[a.syncID], b)
        XCTAssertEqual(writer.stored.count, 1)
        // A delete with another kind deletes nothing.
        let other = try await writer.delete(syncIDs: [a.syncID], kind: .sleep)
        XCTAssertEqual(other, 0)
        XCTAssertEqual(writer.stored[a.syncID], b)
        // A kind that is not allowed is refused, and a chosen call fails.
        writer.revoke(.steps)
        do { try await writer.save([a]); XCTFail("saved") } catch {
            XCTAssertEqual(error as? FakeHealthWriter.Failure, .notAllowed(.steps))
        }
        writer.statuses[.steps] = .allowed
        failCall(1)
        do { _ = try await writer.delete(syncIDs: [a.syncID], kind: .steps); XCTFail("deleted") } catch {
            XCTAssertEqual(error as? FakeHealthWriter.Failure, .call(writer.calls.count))
        }
        XCTAssertEqual(writer.stored.count, 1)
        // A delete of identifiers that are not there counts 0.
        let none = try await writer.delete(syncIDs: ["roshiring.steps.2026-11-18T09:00"], kind: .steps)
        XCTAssertEqual(none, 0)
    }

    // MARK: - Marks before the writer calls

    func testMarksDeleteANightSavedThenGone() async throws {
        // Run 1 has only the night of the 19th. In run 2 the night of the 18th arrives: its save lands, then the
        // app stops. Before run 3 that night is gone.
        let without18 = E.rows(nights: [E.d19: E.night19])
        _ = await run(without18)
        failCall(1, applying: true)
        let stopped = await run(E.base)
        XCTAssertTrue(stopped.failed)
        XCTAssertEqual(stopped.groupsLeft, 1)
        XCTAssertEqual(writer.samples.filter { $0.kind == .sleep && $0.day == E.d18 }.count, 5)
        XCTAssertEqual(try marked(), sleepIDs("2026-11-18", 4))
        writer.failOnCall = nil
        let report = await run(without18)
        XCTAssertFalse(report.failed)
        XCTAssertEqual(report.deleted, 5)
        // Deleted from Health and from the ledger.
        let wanted = E.wanted(without18).samples
        XCTAssertEqual(E.content(writer.samples), E.content(wanted))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(wanted))
    }

    func testMarksRewriteASaveWhoseDeleteFailed() async throws {
        _ = await run()
        // The night read again: its save lands, its delete fails.
        failCall(2)
        let failed = await run(reread)
        XCTAssertTrue(failed.failed)
        XCTAssertEqual(writer.stored["roshiring.sleep.2026-11-18.bed"]?.start, H.unix("2026-11-17T23:04", -21600))
        XCTAssertNotNil(writer.stored["roshiring.sleep.2026-11-18.s003"])
        // Before the next run the night reads back as the ledger held it before.
        writer.failOnCall = nil
        let report = await run()
        XCTAssertFalse(report.failed)
        XCTAssertEqual(report.replaced, 5)
        let wanted = E.wanted(E.base).samples
        XCTAssertEqual(E.content(writer.samples), E.content(wanted))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(wanted))
        XCTAssertEqual(writer.ignored, 0)
    }

    func testMarksRewriteWhenSaveAndDeleteLandedButNotTheLedger() async throws {
        _ = await run()
        // The night read again: its save and its delete land, then the app stops before the ledger write.
        failCall(2, applying: true)
        let stopped = await run(reread)
        XCTAssertTrue(stopped.failed)
        XCTAssertNil(writer.stored["roshiring.sleep.2026-11-18.s003"])
        // The next run gets the night as it was: the deleted stage is written again. A marked row counts as
        // replaced, also when its sample was not in Health.
        writer.failOnCall = nil
        let back = await run()
        XCTAssertFalse(back.failed)
        XCTAssertEqual(back.written, 0)
        XCTAssertEqual(back.replaced, 5)
        XCTAssertNotNil(writer.stored["roshiring.sleep.2026-11-18.s003"])
        let wanted = E.wanted(E.base).samples
        XCTAssertEqual(E.content(writer.samples), E.content(wanted))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(wanted))
        // A steps day: one slot changes and one goes. The save and the delete land, and the ledger write fails.
        try failLedgerDeletes()
        let failed = await run(E.rows(steps: [E.point("2026-11-17T08:00", 150), E.point("2026-11-18T09:00", 300)]))
        XCTAssertTrue(failed.failed)
        XCTAssertEqual(failed.groupsLeft, 1)
        XCTAssertNil(writer.stored["roshiring.steps.2026-11-17T08:15"])
        XCTAssertEqual(try marked(), ["roshiring.steps.2026-11-17T08:00", "roshiring.steps.2026-11-17T08:15"])
        try ledger.connection.executeScript("DROP TRIGGER test_fail_delete;")
        // The next run gets the slots as they were: the deleted slot is written again.
        let again = await run()
        XCTAssertFalse(again.failed)
        XCTAssertEqual(again.replaced, 2)
        XCTAssertEqual(E.content(writer.samples), E.content(wanted))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(wanted))
        XCTAssertEqual(writer.ignored, 0)
    }

    func testNoMarkLeftAfterARunWithoutFailure() async throws {
        _ = await run()
        XCTAssertEqual(try marked(), [])
        // The save of the night read again fails: the group's rows are its marks.
        failCall(1)
        _ = await run(reread)
        XCTAssertEqual(try marked(), sleepIDs("2026-11-18", 4))
        writer.failOnCall = nil
        let report = await run(reread)
        XCTAssertFalse(report.failed)
        XCTAssertEqual(try marked(), [])
        XCTAssertEqual(E.content(try ledgerRows()), E.content(E.wanted(reread).samples))
    }

    func testMarkFailureStopsBeforeTheWriter() async throws {
        _ = await run()
        let before = try ledgerRows()
        let stored = writer.samples
        let callsBefore = writer.calls.count
        // Marking a delete fails, after the writes were marked: nothing is marked and no writer call is made.
        try ledger.connection.executeScript("""
            CREATE TRIGGER test_fail_mark BEFORE UPDATE ON health_samples BEGIN SELECT RAISE(ABORT, 'test'); END;
            """)
        let report = await run(reread)
        XCTAssertEqual(report, HealthExportReport(at: E.now, unchanged: 3 + 3, groupsLeft: 1, failed: true))
        XCTAssertEqual(writer.calls.count, callsBefore)
        XCTAssertEqual(try ledgerRows(), before)
        XCTAssertEqual(writer.samples, stored)
    }

    // MARK: - The high-water mark, the whole night, and failures of the ledger

    func testHighWaterCoversEveryVersionTheRunSaves() async throws {
        // Run 1's clock was ahead, so the ledger's versions are E.now + 5000. Then the high-water mark is lost and
        // the ledger kept.
        _ = await run(now: E.now + 5_000)
        high.value = nil
        // Run 2: the night read again is saved with the ledger's version + 1, then the app stops.
        failCall(1, applying: true)
        let stopped = await run(reread)
        XCTAssertTrue(stopped.failed)
        XCTAssertEqual(writer.stored["roshiring.sleep.2026-11-18.bed"]?.version, E.now + 5_001)
        // What is stored covers that version, not only the stamp (E.now).
        XCTAssertEqual(high.value, E.now + 5_001)
        // Run 3, a minute later, with the night changed once more.
        writer.failOnCall = nil
        var again = E.night18Reread
        again.start = H.m("2026-11-17T23:08")
        for i in again.stages.indices { again.stages[i].start = again.stages[i].start!.adding(minutes: 4) }
        let rows = E.rows(nights: [E.d18: again, E.d19: E.night19])
        let third = await run(rows, now: E.now + 60)
        XCTAssertFalse(third.failed)
        XCTAssertEqual(writer.ignored, 0)
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(rows, now: E.now + 60).samples))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(high.value), try XCTUnwrap(writer.samples.map(\.version).max()))
        // The ledger is then lost and the high-water mark kept: the next stamp still passes every version in Health.
        ledger = try HealthLedger.inMemory()
        let fourth = await run(rows, now: E.now + 120)
        XCTAssertFalse(fourth.failed)
        XCTAssertEqual(writer.ignored, 0)
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(rows, now: E.now + 120).samples))
    }

    func testNightWrittenWholeKeepsOneTimeZone() async throws {
        _ = await run()
        func zones(_ day: RingDay) -> Set<String?> {
            Set(writer.samples.filter { $0.kind == .sleep && $0.day == day }.map(\.timeZoneID))
        }
        XCTAssertEqual(zones(E.d18), ["Test/Fixed"])
        // The phone's zone now has another offset than the clock map used, and one stage of the night of the 18th
        // changed (awake to REM).
        var night = E.night18
        night.stages[3].stage = "rem"
        let report = await run(E.rows(nights: [E.d18: night, E.d19: E.night19]), zone: H.fixed(-18_000))
        XCTAssertFalse(report.failed)
        XCTAssertEqual(report, HealthExportReport(at: E.now, replaced: 5, unchanged: 3 + 3))
        // Every sample of that night carries the same time zone key (here none).
        XCTAssertEqual(writer.samples.filter { $0.kind == .sleep && $0.day == E.d18 }.count, 5)
        XCTAssertEqual(zones(E.d18), [nil])
        // The night of the 19th did not change: it is not written and keeps its key.
        XCTAssertEqual(zones(E.d19), ["Test/Fixed"])
    }

    func testHandDeletedSampleBackOnlyWithItsNightWrittenWhole() async throws {
        _ = await run()
        // The person deletes the deep stage of the 18th and the slot of 08:15 on the 17th in Health by hand.
        _ = try await writer.delete(syncIDs: ["roshiring.sleep.2026-11-18.s001"], kind: .sleep)
        _ = try await writer.delete(syncIDs: ["roshiring.steps.2026-11-17T08:15"], kind: .steps)
        let callsBefore = writer.calls.count
        // Nothing changed on the ring: the run makes no call, and both stay deleted.
        let same = await run()
        XCTAssertEqual(same, HealthExportReport(at: E.now, unchanged: 11))
        XCTAssertEqual(writer.calls.count, callsBefore)
        XCTAssertNil(writer.stored["roshiring.sleep.2026-11-18.s001"])
        XCTAssertNil(writer.stored["roshiring.steps.2026-11-17T08:15"])
        // Another stage of that night changes (awake to REM), and the other slot of the 17th. The night is written
        // whole, so its deep stage is back; a steps day is not, so the slot stays deleted.
        var night = E.night18
        night.stages[3].stage = "rem"
        let rows = E.rows(steps: [E.point("2026-11-17T08:00", 150)] + E.steps.dropFirst(),
                          nights: [E.d18: night, E.d19: E.night19])
        let report = await run(rows)
        XCTAssertEqual(report, HealthExportReport(at: E.now, replaced: 1 + 5, unchanged: 2 + 3))
        XCTAssertEqual(Array(writer.calls[callsBefore...]), [
            .save(ids: ["roshiring.steps.2026-11-17T08:00"]),
            .save(ids: sleepIDs("2026-11-18", 4)),
        ])
        XCTAssertNotNil(writer.stored["roshiring.sleep.2026-11-18.s001"])
        XCTAssertNil(writer.stored["roshiring.steps.2026-11-17T08:15"])
        XCTAssertEqual(writer.ignored, 0)
    }

    /// The first run sweeps, and its first save fails (with `applying`, after it landed). An earlier install left
    /// samples this app no longer wants on the 18th, a day after the first group with a write (the steps of the
    /// 17th), and the ledger is empty.
    private func sweepStoppedAtItsFirstSave(applying: Bool) async throws {
        func stray(_ id: String, _ kind: HealthKind) -> HealthSample {
            HealthSample(syncID: id, kind: kind, day: E.d18, start: 1, end: 2, steps: kind == .steps ? 5 : nil,
                         sleep: kind == .sleep ? .core : nil, version: 1)
        }
        writer.seed([stray("roshiring.steps.2026-11-18T10:00", .steps), stray("roshiring.sleep.2026-11-18.s004", .sleep)])
        // Every group of the days before the 17th has deletes only, so it leaves no row in the ledger.
        let daysBefore = try XCTUnwrap(HealthPlan.days(E.window).firstIndex(of: E.d17))
        failCall(2 * daysBefore + 1, applying: applying)
        let stopped = await run()
        XCTAssertTrue(stopped.failed)
        let slots17 = ["roshiring.steps.2026-11-17T08:00", "roshiring.steps.2026-11-17T08:15"]
        XCTAssertEqual(writer.calls.last, .save(ids: slots17))
        XCTAssertEqual(writer.calls.dropLast().filter { if case .delete = $0 { return false } else { return true } }, [])
        XCTAssertEqual(try ledgerRows().map(\.syncID), slots17)
        XCTAssertEqual(try marked(), slots17)
        // The ledger holds only marks, so the next run sweeps too: the strays go, and Health and the ledger hold
        // the wanted samples.
        writer.failOnCall = nil
        let report = await run()
        XCTAssertFalse(report.failed)
        XCTAssertEqual(report.written, 11 - 2)
        XCTAssertEqual(report.replaced, 2)
        XCTAssertEqual(report.deleted, 2)
        let wanted = E.wanted(E.base).samples
        XCTAssertEqual(E.content(writer.samples), E.content(wanted))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(wanted))
        XCTAssertEqual(writer.ignored, 0)
    }

    func testSweepRunStoppedAtItsFirstSaveSweepsAgain() async throws {
        try await sweepStoppedAtItsFirstSave(applying: false)
    }

    func testSweepRunStoppedAfterItsFirstSaveLandedSweepsAgain() async throws {
        try await sweepStoppedAtItsFirstSave(applying: true)
    }

    func testSweepDecidedFromTheWholeLedger() async throws {
        // The ledger holds one recorded row (not a mark), of a day before the window, so the run does not sweep.
        let old = HealthSample(syncID: "roshiring.steps.2026-10-01T08:00", kind: .steps, day: H.day("2026-10-01"), start: 1,
                               end: 901, steps: 5, version: 1)
        try ledger.commit(HealthGroupPlan(group: HealthGroup(kind: .steps, day: H.day("2026-10-01")), writes: [old]))
        let report = await run()
        XCTAssertFalse(report.failed)
        XCTAssertEqual(report.written, 11)
        XCTAssertEqual(writer.calls.count, 4)
        XCTAssertFalse(writer.calls.contains { if case .delete = $0 { return true } else { return false } })
    }

    func testLedgerCommitFailureStopsTheRun() async throws {
        _ = await run()
        let before = try ledgerRows()
        try failLedgerDeletes()
        // The groups of testFailureMidRunKeepsLedgerAndNextRunCatchesUp. The night of the 18th is the first group
        // with a delete, so its ledger record fails, after its save and its delete landed.
        var night19 = E.night19
        night19.end = H.m("2026-11-19T06:45")
        let changed = E.rows(steps: [E.point("2026-11-17T08:00", 150), E.point("2026-11-17T08:15", 200),
                                     E.point("2026-11-18T09:00", 350)],
                             nights: [E.d18: E.night18Reread, E.d19: night19])
        let callsBefore = writer.calls.count
        let report = await run(changed)
        XCTAssertEqual(report, HealthExportReport(at: E.now, replaced: 2, unchanged: 1, groupsLeft: 2, failed: true))
        // No writer call after the failed group.
        XCTAssertEqual(Array(writer.calls[callsBefore...]), [
            .save(ids: ["roshiring.steps.2026-11-17T08:00"]),
            .save(ids: ["roshiring.steps.2026-11-18T09:00"]),
            .save(ids: sleepIDs("2026-11-18", 3)),
            .delete(ids: ["roshiring.sleep.2026-11-18.s003"], kind: .sleep),
        ])
        // The steps groups are recorded; the night of the 18th holds its marks (the moved start, value -1); the
        // night of the 19th keeps its rows.
        let after = try ledgerRows()
        XCTAssertEqual(after.filter { $0.kind == .steps }.map(\.value), [150, 200, 350])
        let marks = after.filter { $0.kind == .sleep && $0.day == E.d18 }
        XCTAssertEqual(marks.map(\.syncID), sleepIDs("2026-11-18", 4))
        XCTAssertTrue(marks.allSatisfy { $0.value == HealthLedger.markValue })
        XCTAssertEqual(marks.first?.start, H.unix("2026-11-17T23:04", -21600))
        XCTAssertEqual(after.filter { $0.kind == .sleep && $0.day == E.d19 }, before.filter { $0.kind == .sleep && $0.day == E.d19 })
        // With the ledger working again, the next run leaves Health equal to the wanted samples.
        try ledger.connection.executeScript("DROP TRIGGER test_fail_delete;")
        let next = await run(changed)
        XCTAssertFalse(next.failed)
        XCTAssertEqual(next.replaced, 4 + 3)
        XCTAssertEqual(next.deleted, 0)   // the failed run's delete had landed
        let wanted = E.wanted(changed).samples
        XCTAssertEqual(E.content(writer.samples), E.content(wanted))
        XCTAssertEqual(E.content(try ledgerRows()), E.content(wanted))
        XCTAssertEqual(writer.ignored, 0)
    }

    func testRemoveAllWhenTheLedgerRemovalFails() async throws {
        _ = await run()
        let sent = try ledger.allSyncIDs()
        try failLedgerDeletes()
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.removed, 11)
        XCTAssertTrue(writer.stored.isEmpty)
        // Marks: known as sent once, never as still there.
        XCTAssertEqual(try ledger.allSyncIDs(), sent)
        XCTAssertTrue(try ledger.holdsOnlyMarks())
    }
}
