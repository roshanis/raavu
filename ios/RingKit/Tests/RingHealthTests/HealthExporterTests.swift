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
    /// Where a removal and a deletion note what stays in Health.
    private var folder: URL!
    private var note: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("health-kept-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        note = folder.appendingPathComponent("health-kept.json")
        ledger = try HealthLedger.inMemory()
        writer = FakeHealthWriter()
        high = MemoryHighWater(writer: writer)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func removeAll() async -> HealthRemovalReport {
        await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
    }

    private func noted() throws -> HealthKept { try HealthKept.load(note, today: E.d19) }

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

    /// The night of the 18th cut differently, and another count under the first steps identifier.
    private var changed: HealthSourceRows {
        var steps = E.steps
        steps[0] = SeriesPoint(ts: steps[0].ts, value: steps[0].value + 7)
        return E.rows(steps: steps, nights: [E.d18: E.night18Reread, E.d19: E.night19])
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
        let removal = await HealthExporter.removeAll(ledger: ledger, writer: gated.forRemoval, window: E.window, note: note)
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
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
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
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.removed, 8)
        // Steps failed: their rows and samples stay. Sleep went on: removed from Health and the ledger.
        XCTAssertEqual(try ledgerRows().map(\.syncID), stepsRows.map(\.syncID))
        XCTAssertTrue(try ledger.holdsOnlyMarks())
        XCTAssertEqual(writer.samples.map(\.kind), [.steps, .steps, .steps])
        // Trying again removes the rest.
        let again = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
        XCTAssertEqual(again.removed, 3)
        XCTAssertFalse(again.failed)
        XCTAssertTrue(try ledger.isEmpty())
        XCTAssertTrue(writer.stored.isEmpty)
    }

    func testRemoveAllWithAKindNotAllowed() async throws {
        _ = await run()
        writer.revoke(.sleep)
        let callsBefore = writer.calls.count
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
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
        let again = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
        XCTAssertEqual(again.refused, [])
        XCTAssertTrue(writer.stored.isEmpty)
        XCTAssertTrue(try ledger.isEmpty())
    }

    /// This ledger knows nothing of sleep, but an earlier install may have sent some: Health's refusal is said, until a
    /// removal has taken everything.
    func testRemoveAllSaysThatAKindItCannotReachMayBeThere() async throws {
        writer.revoke(.sleep)
        _ = await run()
        let result = await removeAll()
        XCTAssertEqual(result.refused, [.sleep])
        XCTAssertEqual(result.gone, [.steps])
        XCTAssertFalse(result.failed)
        writer.statuses[.sleep] = .allowed
        let whole = await removeAll()
        XCTAssertEqual(whole.gone, E.both)
        writer.revoke(.sleep)
        let known = await removeAll()
        XCTAssertEqual(known.refused, [])
        // Sent again, that is over.
        writer.statuses[.sleep] = .allowed
        let kept = try HealthKept.loadForSending(note, kinds: [.sleep], today: E.d19)
        XCTAssertFalse(kept.isRemoved(.sleep))
        XCTAssertTrue(kept.isRemoved(.steps))
        XCTAssertEqual(try noted(), kept)
        writer.revoke(.sleep)
        let again = await removeAll()
        XCTAssertEqual(again.refused, [.sleep])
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
        for rows in [empty, changed, empty, zero, changed, changed, zero, empty] {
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

    private var ledgerPath: String { folder.appendingPathComponent("ledger.db").path }

    private func add(_ id: String, _ kind: String, _ day: String, value: Int) throws {
        let db = try HealthLedger(path: ledgerPath)
        try db.connection.execute("INSERT INTO health_samples VALUES (?, ?, ?, 1, 2, ?, 4)",
                                  [.text(id), .text(kind), .text(day), .integer(Int64(value))])
    }

    private func remember(ledger: Bool, today: RingDay = E.d18) throws {
        try HealthKept.remember(ledgerPath: ledger ? ledgerPath : nil, note: note, today: today)
    }

    func test_D8_theNoteIsTheLastDaySentAndMergesWithAnEarlierOne() throws {
        XCTAssertTrue(try noted().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path), "looking writes nothing")
        // The last day of each kind, not today: a day sent before travelling back counts. A mark counts too.
        try add("a", "steps", "2026-11-01", value: 3)
        try add("b", "steps", "2026-11-19", value: HealthLedger.markValue)
        try add("c", "sleep", "2026-10-20", value: 3)
        let bytes = try Data(contentsOf: URL(fileURLWithPath: ledgerPath))
        try remember(ledger: true)
        XCTAssertEqual(try noted().through(.steps), E.d19)
        XCTAssertEqual(try noted().through(.sleep)?.iso, "2026-10-20")
        XCTAssertEqual(HealthKept.peek(note), try noted())
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: ledgerPath)), bytes)
        // Again after the ledger is gone (the second pass, or one that was cut short), and with a new ledger that ends
        // earlier.
        try FileManager.default.removeItem(atPath: ledgerPath)
        try remember(ledger: false)
        try add("d", "steps", "2026-11-02", value: 3)
        try remember(ledger: true)
        XCTAssertEqual(try noted().through(.steps), E.d19)
        XCTAssertEqual(try noted().through(.sleep)?.iso, "2026-10-20")
    }

    /// No row says nothing: an earlier install may have sent some, and older versions forgot what Health refused to
    /// delete. The same for a ledger that is damaged, empty, without its table, a folder or a link. None is changed.
    func test_D8_withoutARecordEverythingIsLeftAlone() throws {
        let fm = FileManager.default, url = URL(fileURLWithPath: ledgerPath)
        let elsewhere = folder.appendingPathComponent("elsewhere.db")
        try add("a", "steps", "2026-11-01", value: 3)
        try fm.moveItem(at: url, to: elsewhere)
        let sibling = try Data(contentsOf: elsewhere)
        let damage: [(String, () throws -> Void)] = [
            ("none", {}),
            ("no rows", { _ = try HealthLedger(path: self.ledgerPath) }),
            ("not a database", { try Data("not a database, and long enough to be read as one".utf8).write(to: url) }),
            ("no bytes", { try Data().write(to: url) }),
            ("no table", { try SQLiteConnection(path: self.ledgerPath).executeScript("CREATE TABLE other (a);") }),
            ("bad day", { try self.add("a", "steps", "soon", value: 3) }),
            ("folder", { try fm.createDirectory(at: url.appendingPathComponent("in-it"), withIntermediateDirectories: true) }),
            ("link", { try fm.createSymbolicLink(at: url, withDestinationURL: elsewhere) }),
        ]
        for (name, make) in damage {
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: note)
            try make()
            let before = try? Data(contentsOf: url)
            try remember(ledger: name != "none", today: E.d19)
            for kind in HealthKind.allCases { XCTAssertEqual(try noted().through(kind)?.iso, "2026-11-21", name) }
            XCTAssertEqual(try? Data(contentsOf: url), before, name)
            // The next pass, days later and without a ledger, moves nothing.
            try remember(ledger: false, today: E.d19.adding(days: 5)!)
            XCTAssertEqual(try noted().through(.steps)?.iso, "2026-11-21", name)
        }
        XCTAssertEqual(try Data(contentsOf: elsewhere), sibling)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)), ["ledger.db", "elsewhere.db", "health-kept.json"])
    }

    /// Entries of an install before this one, no record of them, and sleep not allowed: deleted on the phone only, then
    /// sending with an empty history.
    func test_D8_entriesWithoutARecordSurviveTheFirstExportAfterADeletion() async throws {
        _ = await run()
        let before = writer.stored
        ledger = try HealthLedger.inMemory()
        writer.revoke(.sleep)
        try remember(ledger: false, today: E.d19)
        writer.statuses[.sleep] = .allowed
        let kept = try HealthKept.loadForSending(note, kinds: E.both, today: E.d19)
        let report = await run(E.rows(steps: [], nights: [:]), kept: kept)
        XCTAssertFalse(report.failed)
        XCTAssertEqual(writer.stored, before)
    }

    /// Everything was removed first: the deletion that follows holds nothing back, in none of its passes.
    func test_D8_afterAWholeRemovalNothingIsHeldBack() async throws {
        _ = await run()
        let result = await removeAll()
        XCTAssertEqual(result.gone, E.both)
        for _ in 0..<2 { try remember(ledger: false) }
        for kind in HealthKind.allCases {
            XCTAssertNil(try noted().through(kind))
            XCTAssertTrue(try noted().isRemoved(kind))
        }
        // Unless the record can't be read: then nobody knows what was sent since.
        try Data().write(to: URL(fileURLWithPath: ledgerPath))
        try remember(ledger: true, today: E.d19)
        XCTAssertEqual(try noted().through(.sleep)?.iso, "2026-11-21")
    }

    /// What this app never writes is replaced by a note that leaves everything alone, up to the later of two days from
    /// now and the days that can still be made out.
    func test_D8_aNoteThatMakesNoSenseLeavesEverythingAlone() throws {
        let long = "{\"version\":1,\"steps\":\"2026-11-18\"}" + String(repeating: " ", count: 5000)
        for text in ["", "{}", "[]", "{\"version\":1}", "{\"version\":2,\"steps\":\"2026-11-18\"}", "{\"steps\":\"2026-11-18\"}",
                     "{\"version\":1,\"steps\":\"soon\",\"sleep\":\"2026-11-18\"}", "{\"version\":1,\"steps\":\"2026-11-18\",\"sleeep\":\"2026-11-18\"}",
                     "{\"version\":1,\"older\":[\"naps\"]}", "{\"version\":1,\"removed\":[\"steps\"],\"steps\":\"2026-11-18\"}", long] {
            try Data(text.utf8).write(to: note)
            XCTAssertNil(HealthKept.peek(note), text)
            for _ in 0..<2 {
                let kept = try noted()
                for kind in HealthKind.allCases { XCTAssertEqual(kept.through(kind)?.iso, "2026-11-21", text) }
            }
            // Written once: the days don't move on with every look.
            XCTAssertEqual(try HealthKept.load(note, today: E.d19.adding(days: 9)!).through(.steps)?.iso, "2026-11-21")
            // Also when a deletion finds it with no ledger left.
            try Data(text.utf8).write(to: note)
            try remember(ledger: false, today: E.d19)
            XCTAssertEqual(try noted().through(.sleep)?.iso, "2026-11-21", text)
        }
        // A later day it can make out stays: the clock may have been set back since.
        try Data("{\"version\":1,\"steps\":\"2027-03-01\",\"sleeep\":\"2026-11-18\"}".utf8).write(to: note)
        XCTAssertEqual(try noted().through(.steps)?.iso, "2027-03-01")
        XCTAssertEqual(try noted().through(.sleep)?.iso, "2026-11-21")
    }

    /// A folder or a link has the note's name, or its staging file's: no pass gets stuck, and nothing outside changes.
    func test_D8_aFolderInPlaceOfTheNoteIsReplaced() throws {
        let fm = FileManager.default, new = note.appendingPathExtension("new")
        let other = folder.appendingPathComponent("other.json")
        try Data("{}".utf8).write(to: other)
        for link in [false, true] {
            for places in [[note!], [new], [note!, new]] {
                for place in places {
                    try? fm.removeItem(at: place)
                    if link {
                        try fm.createSymbolicLink(at: place, withDestinationURL: other)
                    } else {
                        try fm.createDirectory(at: place.appendingPathComponent("in-it"), withIntermediateDirectories: true)
                    }
                }
                if places == [new] { try? fm.removeItem(at: note) }
                for _ in 0..<3 { try remember(ledger: false, today: E.d19) }
                for kind in HealthKind.allCases { XCTAssertEqual(try noted().through(kind)?.iso, "2026-11-21") }
                XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)), ["health-kept.json", "other.json"])
            }
        }
        XCTAssertEqual(try Data(contentsOf: other), Data("{}".utf8))
        // Cut short between the two names: the staging file is the note.
        let kept = try noted()
        try fm.moveItem(at: note, to: new)
        XCTAssertEqual(try HealthKept.load(note, today: E.d19.adding(days: 30)!), kept)
        XCTAssertFalse(fm.fileExists(atPath: new.path))
    }

    /// A note that may not be on the disk is a failure, at each of the times it waits for the disk.
    func test_D8_aNoteThatMayNotBeOnTheDiskIsAFailure() throws {
        var kept = HealthKept()
        kept.keep(.steps, through: E.d18)
        for failing in 1...2 {
            var calls = 0
            XCTAssertThrowsError(try kept.write(note, flush: { _ in calls += 1; return calls != failing }))
            XCTAssertEqual(calls, failing)
        }
        try kept.write(note)
        XCTAssertThrowsError(try HealthKept().write(note, flush: { _ in false }))
        // A full flush that failed is not made good by a plain one, unless the disk has no full one.
        for (code, works) in [(EIO, false), (ENOSPC, false), (ENOTSUP, true)] {
            var plain = 0
            let done = DiskFlush.flush(0, full: { _ in errno = code; return -1 }, plain: { _ in plain += 1; return 0 })
            XCTAssertEqual(done, works)
            XCTAssertEqual(plain, works ? 1 : 0)
        }
        XCTAssertFalse(DiskFlush.flush(0, full: { _ in errno = ENOTSUP; return -1 }, plain: { _ in -1 }))
    }

    /// Sleep was left in Health by an earlier deletion and Health no longer allows it. The new ledger knows nothing of
    /// it, the note does: the next deletion is told.
    func test_D8_whatAnEarlierDeletionLeftCountsAsRefused() async throws {
        _ = await run()
        try forgetLedger().write(note)
        writer.revoke(.sleep)
        let result = await removeAll()
        XCTAssertEqual(result.refused, [.sleep])
        XCTAssertEqual(result.gone, [.steps])
        XCTAssertFalse(result.failed)
        XCTAssertNil(try noted().through(.steps))
        XCTAssertEqual(try noted().through(.sleep), E.d19)
        writer.statuses[.sleep] = .allowed
        let again = await removeAll()
        XCTAssertEqual(again.gone, E.both)
        XCTAssertTrue(writer.stored.isEmpty)
        XCTAssertNil(try noted().through(.sleep))
    }

    /// Without a note nothing would know what a removal left, so none starts.
    func test_D8_aNoteThatCannotBeWrittenStopsTheRemoval() async throws {
        _ = await run()
        let before = writer.stored, calls = writer.calls.count
        note = folder.appendingPathComponent("not-there/health-kept.json")
        let result = await removeAll()
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.gone, [])
        XCTAssertEqual(writer.stored, before)
        XCTAssertEqual(writer.calls.count, calls)
    }

    private var old: HealthSample {
        HealthSample(syncID: "roshiring.steps.2026-08-01T08:00", kind: .steps, day: RingDay(iso: "2026-08-01")!,
                     start: 1, end: 901, steps: 10, version: 1)
    }

    /// Only the known identifiers could be deleted. That stays known over a restart, a new ledger and a refusal, until a
    /// delete by source has worked. Without a row in the ledger too: the entries can be an earlier install's.
    func test_D8_aRemovalByIdentifiersStaysUnresolvedUntilItIsWhole() async throws {
        for way in [FakeHealthWriter.BySource.findsNothing, .fails] {
            for knowsThem in [true, false] {
                try? FileManager.default.removeItem(at: note)
                ledger = try HealthLedger.inMemory()
                writer = FakeHealthWriter()
                high = MemoryHighWater(writer: writer)
                _ = await run()
                if !knowsThem { ledger = try HealthLedger.inMemory() }
                writer.seed([old])
                writer.bySource = way
                for _ in 0..<3 {
                    let result = await removeAll()
                    XCTAssertFalse(result.failed)
                    XCTAssertEqual(result.byIDOnly, E.both)
                    XCTAssertEqual(result.gone, [])
                    XCTAssertEqual(writer.samples, [old])
                    ledger = try HealthLedger.inMemory()   // also with its marks gone
                }
                writer.revoke(.steps)
                let refused = await removeAll()
                XCTAssertEqual(refused.refused, [.steps])
                XCTAssertEqual(refused.byIDOnly, [.sleep])
                writer.statuses[.steps] = .allowed
                // Deleted on the phone only: still known afterwards.
                try remember(ledger: false)
                XCTAssertTrue(try noted().mayHoldOlder(.steps) && noted().mayHoldOlder(.sleep))
                writer.bySource = .works
                let whole = await removeAll()
                XCTAssertEqual(whole.gone, [.steps])
                XCTAssertTrue(writer.stored.isEmpty)
                XCTAssertTrue(try noted().isRemoved(.steps))
            }
        }
    }

    /// Sending turned on again after such a removal: everything still wanted is back.
    func test_D8_afterARemovalByIdentifiersSendingWritesEverythingAgain() async throws {
        _ = await run()
        writer.bySource = .findsNothing
        let result = await removeAll()
        XCTAssertEqual(result.byIDOnly, E.both)
        XCTAssertTrue(try ledger.holdsOnlyMarks())
        XCTAssertFalse(try ledger.isEmpty())
        _ = await run()
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(E.base).samples))
    }

    /// A failure says nothing new about a kind this app has no trace of: the next try that finds nothing ends it.
    func test_D8_aFailureOfAKindWithoutATraceLeavesNoDoubt() async throws {
        failCall(1)
        let failed = await removeAll()
        XCTAssertTrue(failed.failed)
        XCTAssertFalse(try noted().mayHoldOlder(.steps))
        let next = await removeAll()
        XCTAssertEqual(next.gone, E.both)
        XCTAssertEqual(next.byIDOnly, [])
    }

    /// A stop after Health deleted and before the ledger knows: the next export writes again what it still wants.
    func testARemovalCutShortLeavesNothingTheLedgerWronglyCallsSent() async throws {
        _ = await run()
        failCall(1, applying: true)
        let cut = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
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
        let result = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window, note: note)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.removed, 11)
        XCTAssertTrue(writer.stored.isEmpty)
        // Marks: known as sent once, never as still there.
        XCTAssertEqual(try ledger.allSyncIDs(), sent)
        XCTAssertTrue(try ledger.holdsOnlyMarks())
    }
}
