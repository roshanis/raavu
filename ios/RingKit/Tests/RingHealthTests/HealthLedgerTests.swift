// RingHealthTests: the ledger. Its table, a group marked and a group recorded in one transaction each, rows by
// kind and window, the empty and only-marks checks, the identifiers, removing, a file kept across opens, and
// values that only travel bound.
// Source of truth: HealthLedger's documented rules (HealthLedger.swift). Synthetic rows only.
import Foundation
import XCTest
@testable import RingHealth
import RingStore
import RingTime

final class HealthLedgerTests: XCTestCase {
    private func sample(_ id: String, _ kind: HealthKind = .steps, day: String = "2026-11-18", start: Int64 = 1_000,
                        value: Int = 10, version: Int64 = 7) -> HealthSample {
        HealthSample(syncID: id, kind: kind, day: H.day(day), start: start, end: start + 900,
                     steps: kind == .steps ? value : nil, sleep: kind == .sleep ? HealthSleepValue(rawValue: value) : nil,
                     version: version)
    }

    private func commit(_ ledger: HealthLedger, _ writes: [HealthSample], deletes: [String] = []) throws {
        try ledger.commit(HealthGroupPlan(group: HealthGroup(kind: .steps, day: E.d18), writes: writes, deletes: deletes))
    }

    private func all(_ ledger: HealthLedger) throws -> [HealthLedgerRow] {
        try ledger.rows(kinds: E.both, window: E.everything)
    }

    func testCommitIsOneTransaction() throws {
        let ledger = try HealthLedger.inMemory()
        try commit(ledger, [sample("roshiring.steps.2026-11-18T08:00")])
        // A write that fails after another write and before the deletes: nothing of the plan is recorded.
        try ledger.connection.executeScript("""
            CREATE TRIGGER test_fail_insert BEFORE INSERT ON health_samples
            WHEN NEW.sync_id = 'roshiring.steps.2026-11-18T09:45' BEGIN SELECT RAISE(ABORT, 'test'); END;
            """)
        XCTAssertThrowsError(try commit(ledger, [sample("roshiring.steps.2026-11-18T09:30"),
                                                 sample("roshiring.steps.2026-11-18T09:45")],
                                        deletes: ["roshiring.steps.2026-11-18T08:00"]))
        XCTAssertEqual(try ledger.allSyncIDs(), ["roshiring.steps.2026-11-18T08:00"])
        XCTAssertFalse(ledger.connection.inTransaction)
        // A delete that fails after the writes: the writes are not recorded either.
        try ledger.connection.executeScript("""
            CREATE TRIGGER test_fail_delete BEFORE DELETE ON health_samples
            WHEN OLD.sync_id = 'roshiring.steps.2026-11-18T08:00' BEGIN SELECT RAISE(ABORT, 'test'); END;
            """)
        XCTAssertThrowsError(try commit(ledger, [sample("roshiring.steps.2026-11-18T09:30")],
                                        deletes: ["roshiring.steps.2026-11-18T08:00"]))
        XCTAssertEqual(try ledger.allSyncIDs(), ["roshiring.steps.2026-11-18T08:00"])
        try ledger.connection.executeScript("DROP TRIGGER test_fail_insert; DROP TRIGGER test_fail_delete;")
        // A plan that succeeds: its writes are recorded with their versions, its deletes are gone, and a write
        // over a row replaces it.
        try commit(ledger, [sample("roshiring.steps.2026-11-18T09:30", version: 11),
                            sample("roshiring.steps.2026-11-18T09:45", value: 12, version: 11)],
                   deletes: ["roshiring.steps.2026-11-18T08:00", "roshiring.steps.2026-11-18T23:45"])
        try commit(ledger, [sample("roshiring.steps.2026-11-18T09:45", value: 13, version: 12)])
        XCTAssertEqual(try all(ledger), [
            HealthLedgerRow(syncID: "roshiring.steps.2026-11-18T09:30", kind: .steps, day: E.d18, start: 1_000, end: 1_900,
                            value: 10, version: 11),
            HealthLedgerRow(syncID: "roshiring.steps.2026-11-18T09:45", kind: .steps, day: E.d18, start: 1_000, end: 1_900,
                            value: 13, version: 12),
        ])
    }

    func testMarkIsOneTransaction() throws {
        let ledger = try HealthLedger.inMemory()
        try commit(ledger, [sample("roshiring.steps.2026-11-18T08:00"), sample("roshiring.steps.2026-11-18T08:15")])
        let plan = HealthGroupPlan(group: HealthGroup(kind: .steps, day: E.d18),
                                   writes: [sample("roshiring.steps.2026-11-18T08:00", start: 2_000, value: 30, version: 9),
                                            sample("roshiring.steps.2026-11-18T09:00", start: 3_000, value: 40, version: 9)],
                                   deletes: ["roshiring.steps.2026-11-18T08:15", "roshiring.steps.2026-11-18T23:45"])
        // Marking a delete fails after the writes were marked: nothing is marked.
        try ledger.connection.executeScript("""
            CREATE TRIGGER test_fail_update BEFORE UPDATE ON health_samples BEGIN SELECT RAISE(ABORT, 'test'); END;
            """)
        XCTAssertThrowsError(try ledger.mark(plan))
        XCTAssertEqual(try all(ledger).map(\.value), [10, 10])
        XCTAssertFalse(ledger.connection.inTransaction)
        try ledger.connection.executeScript("DROP TRIGGER test_fail_update;")
        // Each write gets a row with its start, end and version and the mark value; each delete with a row gets
        // the mark value and keeps the rest; a delete with no row gets none. A delete trigger does not fire.
        try ledger.connection.executeScript("""
            CREATE TRIGGER test_fail_delete BEFORE DELETE ON health_samples BEGIN SELECT RAISE(ABORT, 'test'); END;
            """)
        try ledger.mark(plan)
        try ledger.connection.executeScript("DROP TRIGGER test_fail_delete;")
        let m = HealthLedger.markValue
        XCTAssertEqual(m, -1)
        XCTAssertEqual(try all(ledger), [
            HealthLedgerRow(syncID: "roshiring.steps.2026-11-18T08:00", kind: .steps, day: E.d18, start: 2_000, end: 2_900,
                            value: m, version: 9),
            HealthLedgerRow(syncID: "roshiring.steps.2026-11-18T08:15", kind: .steps, day: E.d18, start: 1_000, end: 1_900,
                            value: m, version: 7),
            HealthLedgerRow(syncID: "roshiring.steps.2026-11-18T09:00", kind: .steps, day: E.d18, start: 3_000, end: 3_900,
                            value: m, version: 9),
        ])
        // The commit replaces the marks of the writes and removes the deleted rows.
        try ledger.commit(plan)
        XCTAssertEqual(try all(ledger).map(\.syncID), ["roshiring.steps.2026-11-18T08:00", "roshiring.steps.2026-11-18T09:00"])
        XCTAssertEqual(try all(ledger).map(\.value), [30, 40])
        // Identifiers travel bound here too.
        let odd = "roshiring.steps.'); DELETE FROM health_samples; --"
        try ledger.mark(HealthGroupPlan(group: HealthGroup(kind: .steps, day: E.d18), writes: [sample(odd)],
                                        deletes: ["roshiring.steps.2026-11-18T08:00"]))
        XCTAssertEqual(try all(ledger).map(\.syncID), [odd, "roshiring.steps.2026-11-18T08:00",
                                                       "roshiring.steps.2026-11-18T09:00"].sorted())
        XCTAssertEqual(try all(ledger).map(\.value), [m, m, 40])
    }

    func testRowsByWindow() throws {
        let ledger = try HealthLedger.inMemory()
        let big: Int64 = 1_800_000_000_123
        for day in ["2026-10-20", "2026-10-21", "2026-11-19", "2026-11-20"] {
            try commit(ledger, [sample("roshiring.steps.\(day)T08:00", day: day, start: big, value: 65_535, version: big),
                                sample("roshiring.sleep.\(day).s000", .sleep, day: day, value: 4),
                                sample("roshiring.sleep.\(day).bed", .sleep, day: day, value: 0)])
        }
        let window = H.day("2026-10-21")...H.day("2026-11-19")
        let rows = try ledger.rows(kinds: E.both, window: window)
        // Only the days in the window, by day, steps before sleep, then by identifier.
        XCTAssertEqual(rows.map(\.syncID), ["roshiring.steps.2026-10-21T08:00", "roshiring.sleep.2026-10-21.bed",
                                            "roshiring.sleep.2026-10-21.s000", "roshiring.steps.2026-11-19T08:00",
                                            "roshiring.sleep.2026-11-19.bed", "roshiring.sleep.2026-11-19.s000"])
        XCTAssertEqual(rows[0], HealthLedgerRow(syncID: "roshiring.steps.2026-10-21T08:00", kind: .steps,
                                                day: H.day("2026-10-21"), start: big, end: big + 900, value: 65_535,
                                                version: big))
        XCTAssertEqual(rows[2].value, 4)
        XCTAssertEqual(try ledger.rows(kinds: [.sleep], window: window).map(\.kind), [.sleep, .sleep, .sleep, .sleep])
        XCTAssertEqual(try ledger.rows(kinds: [.steps], window: window).count, 2)
        XCTAssertEqual(try ledger.rows(kinds: [], window: window), [])
        XCTAssertEqual(try ledger.rows(kinds: E.both, window: H.day("2026-11-20")...H.day("2026-11-20")).count, 3)
    }

    func testRemoveAll() throws {
        let ledger = try HealthLedger.inMemory()
        try commit(ledger, [sample("roshiring.steps.2026-11-18T08:00"), sample("roshiring.sleep.2026-11-18.bed", .sleep, value: 0)])
        try ledger.removeAll(of: .sleep)
        XCTAssertEqual(try ledger.allSyncIDs(), ["roshiring.steps.2026-11-18T08:00"])
        try commit(ledger, [sample("roshiring.sleep.2026-11-18.bed", .sleep, value: 0)])
        try ledger.removeAll()
        XCTAssertTrue(try ledger.isEmpty())
        XCTAssertEqual(try ledger.allSyncIDs(), [])
        XCTAssertEqual(try all(ledger), [])
    }

    func testIsEmpty() throws {
        let ledger = try HealthLedger.inMemory()
        XCTAssertTrue(try ledger.isEmpty())
        try commit(ledger, [sample("roshiring.sleep.2026-11-18.bed", .sleep, value: 0)])
        XCTAssertFalse(try ledger.isEmpty())
        try commit(ledger, [], deletes: ["roshiring.sleep.2026-11-18.bed"])
        XCTAssertTrue(try ledger.isEmpty())
        // A row outside any window still counts.
        try commit(ledger, [sample("roshiring.steps.2001-01-01T08:00", day: "2001-01-01")])
        XCTAssertFalse(try ledger.isEmpty())
    }

    // MARK: - Decisions

    func testTableIsAsGiven() throws {
        let ledger = try HealthLedger.inMemory()
        let columns = try ledger.connection.query("PRAGMA table_info(health_samples)")
        XCTAssertEqual(columns.map { $0[1].string ?? "" }, ["sync_id", "kind", "day", "start_s", "end_s", "value", "version"])
        XCTAssertEqual(columns.map { $0[2].string ?? "" }, ["TEXT", "TEXT", "TEXT", "INTEGER", "INTEGER", "INTEGER", "INTEGER"])
        XCTAssertEqual(columns.map { $0[3].int ?? -1 }, [0, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(columns.map { $0[5].int ?? -1 }, [1, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(try ledger.connection.query("SELECT name FROM sqlite_master WHERE type = 'table'").map { $0[0].string ?? "" },
                       ["health_samples"])
        // The kind check holds.
        XCTAssertThrowsError(try ledger.connection.execute(
            "INSERT INTO health_samples (sync_id, kind, day, start_s, end_s, value, version) VALUES (?, ?, ?, ?, ?, ?, ?)",
            [.text("x"), .text("heart"), .text("2026-11-18"), .integer(1), .integer(2), .integer(3), .integer(4)]))
        // Opening again keeps the table as it is.
        try ledger.connection.executeScript(HealthLedger.schema)
    }

    func testFileLedgerKeepsRowsAcrossOpens() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ringhealth-ledger-test.db").path
        try? FileManager.default.removeItem(atPath: path)
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let ledger = try HealthLedger(path: path)
            try commit(ledger, [sample("roshiring.steps.2026-11-18T08:00", version: 99)])
        }
        let again = try HealthLedger(path: path)
        XCTAssertEqual(try all(again).map(\.version), [99])
        XCTAssertEqual(again.connection.filePath.map { URL(fileURLWithPath: $0).lastPathComponent }, "ringhealth-ledger-test.db")
    }

    func testValuesTravelBound() throws {
        let ledger = try HealthLedger.inMemory()
        let odd = "roshiring.steps.'); DELETE FROM health_samples; --"
        try commit(ledger, [sample("roshiring.steps.2026-11-18T08:00"), sample(odd)])
        XCTAssertEqual(try ledger.allSyncIDs(), [odd, "roshiring.steps.2026-11-18T08:00"].sorted())
        try commit(ledger, [], deletes: [odd])
        XCTAssertEqual(try ledger.allSyncIDs(), ["roshiring.steps.2026-11-18T08:00"])
    }

    func testAllSyncIDsByKind() throws {
        let ledger = try HealthLedger.inMemory()
        try commit(ledger, [sample("roshiring.steps.2026-11-18T08:15"), sample("roshiring.steps.2026-11-18T08:00"),
                            sample("roshiring.sleep.2026-11-18.bed", .sleep, value: 0)])
        XCTAssertEqual(try ledger.allSyncIDs(), ["roshiring.sleep.2026-11-18.bed", "roshiring.steps.2026-11-18T08:00",
                                                 "roshiring.steps.2026-11-18T08:15"])
        XCTAssertEqual(try ledger.allSyncIDs(kind: .steps), ["roshiring.steps.2026-11-18T08:00", "roshiring.steps.2026-11-18T08:15"])
        XCTAssertEqual(try ledger.allSyncIDs(kind: .sleep), ["roshiring.sleep.2026-11-18.bed"])
    }
}
