// RingHealthTests: export runs against the in-memory writer. No duplicates over runs, a failure half-way, a
// stop between a save and the ledger write, a reinstall, removing everything, kinds that are not allowed,
// the high-water mark, the report's counts, the writer's version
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
    /// Where a deletion notes up to which day Health is left alone.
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
        await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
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
        // Start with a recorded night.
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

    func testAnEntryTheLedgerDoesntKnowStays() async throws {
        let stray = HealthSample(syncID: "roshiring.steps.2026-11-18T10:00", kind: .steps, day: E.d18, start: 1, end: 901,
                                 steps: 9, version: 1)
        writer.seed([stray])
        for _ in 0..<2 { _ = await run() }
        XCTAssertFalse(writer.calls.contains { if case .delete = $0 { true } else { false } })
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
        XCTAssertEqual(try marked().count, try ledgerRows().count)
        XCTAssertEqual(writer.samples.map(\.kind), [.steps, .steps, .steps])
        // Trying again removes the rest.
        let again = await HealthExporter.removeAll(ledger: ledger, writer: writer, window: E.window)
        XCTAssertEqual(again.removed, 3)
        XCTAssertFalse(again.failed)
        XCTAssertEqual(again.gone, [.steps])
        XCTAssertEqual(again.foundNone, [.sleep], "an earlier try took it, or something is left that nobody can see")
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
        XCTAssertEqual(again.gone, [.sleep])
        XCTAssertTrue(writer.stored.isEmpty)
        XCTAssertTrue(try ledger.isEmpty())
    }

    /// This ledger knows nothing of sleep, but an earlier install may have sent some: Health's refusal is always said,
    /// also after a removal that took everything there was.
    func testRemoveAllSaysThatAKindItCannotReachMayBeThere() async throws {
        writer.revoke(.sleep)
        _ = await run()
        for _ in 0..<2 {
            let result = await removeAll()
            XCTAssertEqual(result.refused, [.sleep])
            XCTAssertFalse(result.gone.contains(.sleep))
            XCTAssertFalse(result.failed)
        }
    }

    /// Only entries that were found by their source prove that all of a kind is gone. Health also answers "none" while
    /// some are there, and this app can't look.
    func testRemoveAllNeverCallsAKindGoneThatItDidNotFind() async throws {
        writer.seed([old])
        writer.bySource = .findsNothing
        ledger = try HealthLedger.inMemory()
        for _ in 0..<2 {
            let result = await removeAll()
            XCTAssertEqual(result.gone, [])
            XCTAssertEqual(result.foundNone, E.both)
            XCTAssertFalse(result.failed)
            XCTAssertEqual(writer.samples, [old])
        }
        writer.bySource = .works
        let whole = await removeAll()
        XCTAssertEqual(whole.gone, [.steps])
        XCTAssertEqual(whole.foundNone, [.sleep])
        XCTAssertTrue(writer.stored.isEmpty)
    }

    /// Deleting by identifier took effect and then failed. The next try, also one with a new ledger as after a restart,
    /// finds nothing, and doesn't take that for the end of it.
    func testRemoveAllAfterAnIdentifierDeleteThatFailedAfterwards() async throws {
        for restart in [false, true] {
            writer = FakeHealthWriter()
            ledger = try HealthLedger.inMemory()
            high = MemoryHighWater(writer: writer)
            _ = await run()
            writer.seed([old])
            writer.bySource = .fails
            writer.byIDFailsAfterwards = true
            let failed = await removeAll()
            XCTAssertTrue(failed.failed)
            XCTAssertEqual(failed.gone, [])
            XCTAssertEqual(writer.samples, [old])
            if restart { ledger = try HealthLedger.inMemory() }
            writer.bySource = .findsNothing
            writer.byIDFailsAfterwards = false
            let next = await removeAll()
            XCTAssertEqual(next.gone, [])
            XCTAssertEqual(next.foundNone, E.both)
        }
    }

    /// A ledger that can't be opened stops no removal: Health chooses by source.
    func testRemoveAllWithoutALedger() async throws {
        _ = await run()
        writer.seed([old])
        let result = await HealthExporter.removeAll(ledger: nil, writer: writer, window: E.window)
        XCTAssertEqual(result.gone, E.both)
        XCTAssertFalse(result.failed)
        XCTAssertTrue(writer.stored.isEmpty)
    }

    // MARK: entries left in Health by Delete all my data (D8)

    /// A new ledger, as after the deletion, and its note: by default up to the last day of the base rows.
    private func forgetLedger(through day: RingDay = E.d19) throws -> HealthKept {
        ledger = try HealthLedger.inMemory()
        return HealthKept(through: day)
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
        let kept = try forgetLedger(through: E.d18)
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

    /// What an export goes by when the app asks for it, with the note's own file.
    private func decided(installed: RingDay?, today: RingDay = E.d19) throws -> HealthKept {
        try HealthKept.decide(note, ledger: ledger, installed: installed, today: today)
    }

    /// The app was deleted from the phone and installed again: ledger, high-water mark and note are gone. Whatever an
    /// earlier install sent up to that day stays as it is: with an empty history, with one that the ring or a backup
    /// brought back in another shape, with failed saves and deletes, with a phone clock that was set back, and
    /// in a time zone where the database looks a day older.
    func test_D8_anAppInstalledAgainLeavesWhatAnEarlierInstallSent() async throws {
        for applying in [false, true] {
            for failing in 0...6 {
                writer = FakeHealthWriter()
                ledger = try HealthLedger.inMemory()
                high = MemoryHighWater(writer: writer)
                try? FileManager.default.removeItem(at: note)
                _ = await run(E.base, now: E.now + 5_000)
                let before = writer.stored.filter { $0.value.day <= E.d18 }
                XCTAssertTrue(before.values.contains { $0.kind == .sleep } && before.values.contains { $0.kind == .steps })
                // Of the day after, the earlier install sent nothing: it was gone.
                writer = FakeHealthWriter()
                writer.seed(Array(before.values))
                ledger = try HealthLedger.inMemory()
                high = MemoryHighWater(writer: writer)
                try HealthKept.noteInstall(note, today: E.d18)
                if failing > 0 { failCall(failing, applying: applying) }
                let empty = E.rows(steps: [], nights: [:])
                for (n, rows) in [empty, E.rows(nights: [:]), changed, E.base, empty, reread].enumerated() {
                    _ = await run(rows, kept: try decided(installed: E.d17))
                    XCTAssertEqual(writer.stored.filter { $0.value.day <= E.d18 }, before, "\(applying) \(failing) \(n)")
                }
                // Later days are this install's own, and end as the last history says.
                writer.failOnCall = nil
                _ = await run(E.base, kept: try decided(installed: E.d17))
                XCTAssertEqual(E.content(writer.samples.filter { $0.day > E.d18 }),
                               E.content(E.wanted(E.base).samples.filter { $0.day > E.d18 }))
            }
        }
    }

    /// A new install notes its day at once and once. Where that failed, the first export notes two days more than the
    /// database's day, or than today when that isn't known or is later.
    func test_D8_anInstallNotesItsDayOnce() throws {
        try HealthKept.noteInstall(note, today: E.d17)
        try HealthKept.noteInstall(note, today: E.d19)
        for installed in [nil, E.d18, E.d19] { XCTAssertEqual(try decided(installed: installed).through, E.d17) }
        for (installed, day) in [(E.d17, E.d19), (nil, E.d19.adding(days: 2)), (E.d19.adding(days: 5), E.d19.adding(days: 2))] {
            try FileManager.default.removeItem(at: note)
            XCTAssertEqual(try decided(installed: installed).through, day)
            XCTAssertEqual(HealthKept.peek(note)?.through, day)
        }
        // After Delete all my data the next database is no new install: its later day stays.
        try remember(ledger: false)
        try HealthKept.noteInstall(note, today: E.d19)
        XCTAssertEqual(try noted().through, E.d19.adding(days: 2))
        // Where the note can't be written, nothing may be sent.
        note = folder.appendingPathComponent("missing/health-kept.json")
        XCTAssertThrowsError(try decided(installed: E.d17))
    }

    /// A phone that was sending before this rule came, with one night recorded and installed that same day. A correction, a
    /// removal by identifiers or a whole one is cut short at any call: it stays a phone that sends as before.
    func test_D8_aPhoneThatWasSendingGoesOnAsBefore() async throws {
        let old = E.rows(steps: [], nights: [E.d18: E.night18]), new = E.rows(steps: [], nights: [E.d18: E.night18Reread])
        for removes in [false, true] {
            for (failing, applying) in (0...3).flatMap({ n in [false, true].map { (n, $0) } }) {
                writer = FakeHealthWriter()
                ledger = try HealthLedger.inMemory()
                high = MemoryHighWater(writer: writer)
                try? FileManager.default.removeItem(at: note)
                _ = await run(old)
                if failing > 0 { failCall(failing, applying: applying) }
                let kept = try decided(installed: E.d18)
                if removes { _ = await removeAll() } else { _ = await run(new, kept: kept) }
                writer.failOnCall = nil
                _ = await run(new, kept: try decided(installed: E.d18))
                XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(new).samples), "\(removes) \(failing) \(applying)")
            }
        }
        // Only marks when the update comes: it had begun to send.
        failCall(1)
        _ = await run(old)
        try FileManager.default.removeItem(at: note)
        XCTAssertFalse(try decided(installed: E.d18).covers(E.d17))
    }

    /// A phone already sending lost the foreground after saving the revised night but before removing the old
    /// last stage. Even a short write of the first upgrade note must leave that correction eligible for retry.
    func test_D8_aShortWriteOnUpgradeDoesNotFreezeAnUnfinishedNight() async throws {
        let old = E.rows(steps: [], nights: [E.d18: E.night18])
        let new = E.rows(steps: [], nights: [E.d18: E.night18Reread])
        _ = await run(old)
        failCall(2)
        let interrupted = await run(new)
        XCTAssertTrue(interrupted.failed)
        XCTAssertEqual(try marked(), sleepIDs(E.d18.iso, 4))
        let stale = HealthIDs.stage(wakeDay: E.d18, place: 3)
        XCTAssertNotNil(writer.stored[stale])

        // Before any more Health calls, writing the upgrade decision runs out of space.
        XCTAssertThrowsError(try HealthKept(through: HealthKept.beforeAll).write(note, stage: { bytes, url in
            try bytes.prefix(5).write(to: url)
            throw CocoaError(.fileWriteOutOfSpace)
        }))
        writer.failOnCall = nil
        let retried = await run(new, kept: try decided(installed: E.d18))
        XCTAssertFalse(retried.failed)
        XCTAssertNil(writer.stored[stale])
        XCTAssertEqual(try marked(), [])
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(new).samples))
    }

    func test_D8_daysAfterTheNoteAreSentAsAlways() async throws {
        let report = await run(E.base, kept: try forgetLedger(through: E.d18))
        XCTAssertFalse(report.failed)
        XCTAssertEqual(Set(writer.samples.map(\.day)), [E.d19])
        // One date for both kinds.
        writer = FakeHealthWriter()
        _ = await run(E.base, kept: try forgetLedger(through: E.d18.adding(days: -1)!))
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(E.base).samples.filter { $0.day >= E.d18 }))
        XCTAssertEqual(Set(writer.samples.map(\.kind)), E.both)
    }

    private var ledgerPath: String { folder.appendingPathComponent("ledger.db").path }

    private func add(_ id: String, _ kind: String, _ day: String, value: Int) throws {
        let db = try HealthLedger(path: ledgerPath)
        try db.connection.execute("INSERT INTO health_samples VALUES (?, ?, ?, 1, 2, ?, 4)",
                                  [.text(id), .text(kind), .text(day), .integer(Int64(value))])
    }

    private func remember(ledger: Bool, today: RingDay = E.d19) throws {
        try HealthKept.remember(ledgerPath: ledger ? ledgerPath : nil, note: note, today: today)
    }

    /// The one rule: two days from the deletion, whatever the ledger says or misses, and never earlier than before.
    func test_D8_theNoteIsTwoDaysFromTheDeletionOrLater() throws {
        XCTAssertNil(try noted().through)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path), "looking writes nothing")
        try add("a", "steps", "2026-11-01", value: 3)
        let bytes = try Data(contentsOf: URL(fileURLWithPath: ledgerPath))
        try remember(ledger: true)
        XCTAssertEqual(try noted().through?.iso, "2026-11-21")
        XCTAssertEqual(HealthKept.peek(note), try noted())
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: ledgerPath)), bytes)
        // Again with an earlier clock, and without a ledger: the day never moves back.
        try remember(ledger: false, today: E.d18)
        XCTAssertEqual(try noted().through?.iso, "2026-11-21")
        // Sent with a clock that was ahead: the last day in the ledger counts, a mark too, a day that is none never.
        try add("b", "sleep", "2026-12-05", value: HealthLedger.markValue)
        try add("c", "steps", "soon", value: 3)
        try remember(ledger: true)
        XCTAssertEqual(try noted().through?.iso, "2026-12-05")
    }

    /// Stopped before the note got its name: the card already shows the date the next export goes by.
    func test_D8_theCardShowsANoteThatWaitsForItsName() throws {
        try remember(ledger: false)
        try FileManager.default.moveItem(at: note, to: note.appendingPathExtension("new"))
        XCTAssertEqual(HealthKept.peek(note)?.through?.iso, "2026-11-21")
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path), "looking changes nothing")
        XCTAssertEqual(try noted().through?.iso, "2026-11-21")
    }

    /// Closed after the deletion on the 19th and opened again a week later: the pass that finishes it keeps the date the
    /// person was told. Anything that could still tell a later day, or a note that isn't from a deletion, counts as before.
    func test_D8_finishingADeletionLaterKeepsItsDate() throws {
        let later = try XCTUnwrap(E.d19.adding(days: 7))
        func finish(ledger: Bool) throws -> String? {
            try HealthKept.remember(ledgerPath: ledger ? ledgerPath : nil, note: note, today: later, finishing: true)
            return try noted().through?.iso
        }
        try remember(ledger: false)
        XCTAssertEqual(try finish(ledger: false), "2026-11-21")
        // The same day again, but a deletion confirmed now: two days from now.
        try remember(ledger: false, today: later)
        XCTAssertEqual(try noted().through?.iso, "2026-11-28")
        // Stopped before anything was noted, or with the ledger still there.
        try FileManager.default.removeItem(at: note)
        XCTAssertEqual(try finish(ledger: false), "2026-11-28")
        try FileManager.default.removeItem(at: note)
        try remember(ledger: false)
        try add("a", "steps", "2026-12-05", value: 3)
        XCTAssertEqual(try finish(ledger: true), "2026-12-05")
        // An install from before the rule has only "everything is sent".
        try FileManager.default.removeItem(at: note)
        try HealthKept(through: HealthKept.beforeAll).write(note)
        XCTAssertEqual(try finish(ledger: false), "2026-11-28")
    }

    /// A ledger that is damaged, empty, without its table, a folder or a link changes nothing about the day, and is not
    /// changed itself.
    func test_D8_noLedgerShortensWhatIsLeftAlone() throws {
        let fm = FileManager.default, url = URL(fileURLWithPath: ledgerPath)
        let elsewhere = folder.appendingPathComponent("elsewhere.db")
        try add("a", "steps", "2026-12-24", value: 3)
        try fm.moveItem(at: url, to: elsewhere)
        let sibling = try Data(contentsOf: elsewhere)
        let damage: [(String, () throws -> Void)] = [
            ("none", {}),
            ("no rows", { _ = try HealthLedger(path: self.ledgerPath) }),
            ("not a database", { try Data("not a database, and long enough to be read as one".utf8).write(to: url) }),
            ("no bytes", { try Data().write(to: url) }),
            ("no table", { try SQLiteConnection(path: self.ledgerPath).executeScript("CREATE TABLE other (a);") }),
            ("folder", { try fm.createDirectory(at: url.appendingPathComponent("in-it"), withIntermediateDirectories: true) }),
            ("link", { try fm.createSymbolicLink(at: url, withDestinationURL: elsewhere) }),
        ]
        for (name, make) in damage {
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: note)
            try make()
            let before = try? Data(contentsOf: url)
            try remember(ledger: name != "none")
            XCTAssertEqual(try noted().through?.iso, "2026-11-21", name)
            XCTAssertEqual(try? Data(contentsOf: url), before, name)
        }
        XCTAssertEqual(try Data(contentsOf: elsewhere), sibling)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)), ["ledger.db", "elsewhere.db", "health-kept.json"])
    }

    /// A write to the ledger was cut short: a reader can't open it as it is, and its last day still counts.
    func test_D8_aLedgerStoppedInTheMiddleOfAWriteStillCounts() throws {
        try add("a", "steps", "2026-12-05", value: 3)
        let writing = try HealthLedger(path: ledgerPath).connection
        try writing.executeScript("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 1; PRAGMA cache_spill = 1; BEGIN IMMEDIATE;")
        try writing.execute("DELETE FROM health_samples WHERE sync_id = 'a'")
        // Large rows, so that part of the write is in the file before it is finished, on Apple's SQLite too.
        let filler = String(repeating: "x", count: 200)
        for i in 0..<500 {
            try writing.execute("INSERT INTO health_samples VALUES (?, 'steps', '2026-11-01', 1, 2, 3, 4)", [.text("b\(i)\(filler)")])
        }
        let stopped = folder.appendingPathComponent("stopped.db").path
        for end in ["", "-journal"] { try FileManager.default.copyItem(atPath: ledgerPath + end, toPath: stopped + end) }
        XCTAssertThrowsError(try SQLiteConnection.openConcurrentReader(path: stopped).query("SELECT day FROM health_samples"))
        try HealthKept.remember(ledgerPath: stopped, note: note, today: E.d19)
        XCTAssertEqual(try noted().through?.iso, "2026-12-05")
    }

    /// The ledger can't be read now, but may be whole: no date is noted, so the deletion keeps it and says so.
    func test_D8_aLedgerThatCantBeReadNowStaysAndNothingIsNoted() throws {
        try add("a", "steps", "2026-12-05", value: 3)
        // SQLite's codes for busy, no memory, an unreadable disk and a file that can't be opened.
        for code: Int32 in [5, 7, 10, 266, 14] {
            let error = SQLiteError(code: code, message: "")
            XCTAssertFalse(error.saysNoLaterTryHelps)
            XCTAssertThrowsError(try HealthKept.remember(ledgerPath: ledgerPath, note: note, today: E.d19) { _ in throw error })
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
        try remember(ledger: true)
        XCTAssertEqual(try noted().through?.iso, "2026-12-05")
    }

    /// The ledger's index is damaged, or from before the last write, while its rows are whole: the last day counts.
    func test_D8_theLastDayIsReadFromTheRowsAndNotFromTheIndex() throws {
        try add("a", "steps", "2026-11-18", value: 3)
        let url = URL(fileURLWithPath: ledgerPath)
        let page: (Int, Int) = try {
            let db = try SQLiteConnection(path: ledgerPath)
            let size = try XCTUnwrap(db.scalar("PRAGMA page_size")?.int)
            return (Int(size), Int(try XCTUnwrap(db.scalar("SELECT rootpage FROM sqlite_master WHERE name = 'idx_health_kind_day'")?.int)))
        }()
        let place = (page.0 * (page.1 - 1))..<(page.0 * page.1)
        let older = try Data(contentsOf: url)[place]
        try add("b", "sleep", "2026-12-05", value: HealthLedger.markValue)
        let whole = try Data(contentsOf: url)
        for index in [Data(older), Data(repeating: 0xFF, count: page.0)] {
            var file = whole
            file.replaceSubrange(place, with: index)
            XCTAssertNotEqual(file, whole)
            try file.write(to: url)
            XCTAssertEqual(try HealthLedger.lastDay(inFile: ledgerPath)?.iso, "2026-12-05")
        }
    }

    /// Notes of which one or both are damaged and still tell a day, and a stop at each wait or before the new text is
    /// written: the latest day stays.
    func test_D8_aStopNeverShortensADateThatCanStillBeMadeOut() throws {
        let new = note.appendingPathExtension("new")
        func text(_ day: String, damaged: Bool) -> Data { Data("{\(damaged ? "\"extra\":1," : "")\"through\":\"\(day)\",\"version\":1}".utf8) }
        let far = "2026-12-05", near = "2026-11-18"
        let found: [(main: Data?, new: Data?)] = [
            (text(far, damaged: true), text(near, damaged: false)), (text(far, damaged: true), text(near, damaged: true)),
            (text(near, damaged: true), text(far, damaged: true)), (text(near, damaged: true), text(far, damaged: false)),
            (nil, text(far, damaged: true)), (Data("{}".utf8), text(far, damaged: true)), (text(far, damaged: true), nil),
        ]
        for (n, (main, staged)) in found.enumerated() {
            for failing in 1...7 {
                for url in [note!, new] { try? FileManager.default.removeItem(at: url) }
                try main?.write(to: note)
                try staged?.write(to: new)
                let kept = HealthKept(through: H.day(far))
                var calls = 0
                _ = try? kept.write(note, flush: { _ in
                    calls += 1
                    // At each wait, and with whatever is staged then not yet on the disk, the day can still be made out.
                    let days = [self.note!, new].compactMap { try? String(contentsOf: $0, encoding: .utf8) }
                    XCTAssertTrue(days.contains { $0.contains(far) }, "\(n) \(calls)")
                    return calls != failing
                })
                XCTAssertEqual(try HealthKept.load(note, today: E.d19), kept, "\(n) \(failing)")
            }
            // Stopped after the staged file was taken away and before the new text was written.
            for url in [note!, new] { try? FileManager.default.removeItem(at: url) }
            try main?.write(to: note)
            try staged?.write(to: new)
            struct Stopped: Error {}
            XCTAssertThrowsError(try HealthKept(through: H.day(far)).write(note, stage: { _, _ in throw Stopped() }))
            XCTAssertFalse(FileManager.default.fileExists(atPath: new.path))
            XCTAssertEqual(try HealthKept.load(note, today: E.d19).through?.iso, far, "\(n)")
        }
    }

    /// A removal opens the ledger to change it: not through a link, neither the file nor its folder.
    func test_D8_aLinkedLedgerIsNotOpened() throws {
        let fm = FileManager.default, elsewhere = folder.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let sibling = elsewhere.appendingPathComponent("ledger.db")
        try Data().write(to: sibling)
        let link = folder.appendingPathComponent("link.db"), linkedFolder = folder.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: sibling)
        try fm.createSymbolicLink(at: linkedFolder, withDestinationURL: elsewhere)
        for url in [link, linkedFolder.appendingPathComponent("ledger.db"), linkedFolder.appendingPathComponent("new.db"),
                    elsewhere, folder.appendingPathComponent("missing/ledger.db")] {
            XCTAssertThrowsError(try HealthLedger.open(at: url), url.lastPathComponent)
        }
        XCTAssertEqual(try Data(contentsOf: sibling), Data())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: elsewhere.path), ["ledger.db"])
        XCTAssertTrue(try HealthLedger.open(at: URL(fileURLWithPath: ledgerPath)).isEmpty())
    }

    /// Entries of an install before this one, of which this ledger has only the older half because its first export was
    /// stopped: deleted on the phone only, then sending with an empty history.
    func test_D8_entriesThatTheLedgerMissesSurviveTheFirstExportAfterADeletion() async throws {
        _ = await run()
        let before = writer.stored
        try add("a", "steps", "2026-11-17", value: 3)
        try add("b", "sleep", "2026-11-17", value: 3)
        try remember(ledger: true)
        ledger = try HealthLedger.inMemory()
        let kept = try noted()
        for _ in 0..<2 {
            let report = await run(E.rows(steps: [], nights: [:]), kept: kept)
            XCTAssertFalse(report.failed)
            XCTAssertEqual(writer.stored, before)
        }
    }

    /// What this app never writes is replaced by a note up to two days from now, or up to the day that can still be made
    /// out when that is later.
    func test_D8_aNoteThatMakesNoSenseLeavesEverythingAlone() throws {
        let long = "{\"through\":\"2026-11-18\",\"version\":1}" + String(repeating: " ", count: 5000)
        for text in ["", "{}", "[]", "{\"version\":1}", "{\"version\":2,\"through\":\"2026-11-18\"}", "{\"through\":\"2026-11-18\"}",
                     "{\"version\":1,\"through\":\"soon\"}", "{\"version\":1,\"through\":7}",
                     "{\"version\":1,\"through\":\"2026-11-18\",\"more\":[]}", long] {
            try Data(text.utf8).write(to: note)
            XCTAssertNil(HealthKept.peek(note), text)
            for _ in 0..<2 { XCTAssertEqual(try noted().through?.iso, "2026-11-21", text) }
            // Written once: the day doesn't move on with every look.
            XCTAssertEqual(try HealthKept.load(note, today: E.d19.adding(days: 9)!).through?.iso, "2026-11-21")
            try Data(text.utf8).write(to: note)
            try remember(ledger: false)
            XCTAssertEqual(try noted().through?.iso, "2026-11-21", text)
        }
        // A later day it can make out stays: the clock may have been set back since.
        try Data("{\"version\":1,\"through\":\"2027-03-01\",\"more\":[]}".utf8).write(to: note)
        XCTAssertEqual(try noted().through?.iso, "2027-03-01")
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
                for _ in 0..<3 { try remember(ledger: false) }
                XCTAssertEqual(try noted().through?.iso, "2026-11-21")
                XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)), ["health-kept.json", "other.json"])
            }
        }
        XCTAssertEqual(try Data(contentsOf: other), Data("{}".utf8))
    }

    /// Stopped (here: the disk gives up) at each wait of a write, with only the staged file there, with a folder in the
    /// note's place, and with an older note: a whole note can be read afterwards, and never an earlier day.
    func test_D8_aStopWhileTheNoteIsWrittenNeverLosesTheOnlyCopy() throws {
        let fm = FileManager.default, new = note.appendingPathExtension("new"), later = E.d19.adding(days: 30)!
        let starts: [(String, () throws -> Void)] = [
            ("staged only", { try fm.moveItem(at: self.note, to: new) }),
            ("staged, and a folder", {
                try fm.moveItem(at: self.note, to: new)
                try fm.createDirectory(at: self.note.appendingPathComponent("in-it"), withIntermediateDirectories: true)
            }),
            ("staged, and damage", {
                try fm.moveItem(at: self.note, to: new)
                try Data("{}".utf8).write(to: self.note)
            }),
            ("a note", {}),
        ]
        func whole(_ url: URL) -> RingDay? { HealthKept.peek(url)?.through }
        for (name, start) in starts {
            for failing in 1...8 {
                for url in [note!, new] { try? fm.removeItem(at: url) }
                try HealthKept(through: E.d18).write(note)
                try start()
                var calls = 0, seen = true
                let done = (try? HealthKept(through: later).write(note, flush: { _ in
                    calls += 1
                    // The new text is only written once the earlier one has the note's name.
                    seen = seen && (whole(self.note) != nil || whole(new) == E.d18)
                    return calls != failing
                })) != nil
                XCTAssertEqual(done, calls < failing, name)
                XCTAssertTrue(seen, "\(name) \(failing)")
                XCTAssertGreaterThanOrEqual(try HealthKept.load(note, today: E.d18.adding(days: -9)!).through!.iso, E.d18.iso, name)
                XCTAssertNotNil(whole(note), name)
                if done { XCTAssertEqual(whole(note), later) }
            }
        }
        // Only the staged file is there, and it is read: it gets the note's name as it is.
        for url in [note!, new] { try? fm.removeItem(at: url) }
        try HealthKept(through: E.d18).write(note)
        try fm.moveItem(at: note, to: new)
        XCTAssertEqual(try HealthKept.load(note, today: later).through, E.d18)
        XCTAssertFalse(fm.fileExists(atPath: new.path))
    }

    /// A note that may not be on the disk is a failure, at each of the times it waits for the disk.
    func test_D8_aNoteThatMayNotBeOnTheDiskIsAFailure() throws {
        for failing in 1...2 {
            var calls = 0
            XCTAssertThrowsError(try HealthKept(through: E.d18).write(note, flush: { _ in calls += 1; return calls != failing }))
            XCTAssertEqual(calls, failing)
        }
        // A full flush that failed is not made good by a plain one, unless the disk has no full one.
        for (code, works) in [(EIO, false), (ENOSPC, false), (ENOTSUP, true)] {
            var plain = 0
            let done = DiskFlush.flush(0, full: { _ in errno = code; return -1 }, plain: { _ in plain += 1; return 0 })
            XCTAssertEqual(done, works)
            XCTAssertEqual(plain, works ? 1 : 0)
        }
        XCTAssertFalse(DiskFlush.flush(0, full: { _ in errno = ENOTSUP; return -1 }, plain: { _ in -1 }))
    }

    private var old: HealthSample {
        HealthSample(syncID: "roshiring.steps.2026-08-01T08:00", kind: .steps, day: RingDay(iso: "2026-08-01")!,
                     start: 1, end: 901, steps: 10, version: 1)
    }

    /// Only the known identifiers could be deleted: no try calls the kind gone before a delete by source has worked, also
    /// not one after a restart or with a new ledger.
    func test_D8_aRemovalByIdentifiersIsNeverTheEndOfIt() async throws {
        for way in [FakeHealthWriter.BySource.findsNothing, .fails] {
            writer = FakeHealthWriter()
            ledger = try HealthLedger.inMemory()
            high = MemoryHighWater(writer: writer)
            _ = await run()
            writer.seed([old])
            writer.bySource = way
            for turn in 0..<3 {
                let result = await removeAll()
                XCTAssertFalse(result.failed)
                XCTAssertEqual(result.gone, [])
                XCTAssertEqual(result.byIDOnly.union(result.foundNone), E.both)
                if turn == 0 { XCTAssertEqual(result.byIDOnly, E.both) }
                XCTAssertEqual(writer.samples, [old])
                ledger = try HealthLedger.inMemory()
            }
            writer.bySource = .works
            let whole = await removeAll()
            XCTAssertEqual(whole.gone, [.steps])
            XCTAssertTrue(writer.stored.isEmpty)
        }
    }

    /// Sending turned on again after such a removal: everything still wanted is back.
    func test_D8_afterARemovalByIdentifiersSendingWritesEverythingAgain() async throws {
        _ = await run()
        writer.bySource = .findsNothing
        let result = await removeAll()
        XCTAssertEqual(result.byIDOnly, E.both)
        XCTAssertFalse(try ledger.isEmpty())
        XCTAssertEqual(try marked().count, try ledgerRows().count)
        _ = await run(E.base, kept: try decided(installed: E.d17))
        XCTAssertEqual(E.content(writer.samples), E.content(E.wanted(E.base).samples))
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
        XCTAssertEqual(try marked().count, try ledgerRows().count)
    }
}
