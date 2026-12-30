// RingStoreTests: hand-made edge cases of the history import (files that must be refused, a failed
// import that writes nothing, the read-only open) and the backup-name helper. Synthetic values only.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class HistoryImportEdgeTests: XCTestCase {
    private var dir: URL!
    private let now = WallMinute(iso: "2026-11-16T07:30")!

    override func setUpWithError() throws {
        dir = try ImportFixtures.tempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    /// A small ring database made with RingStore's own schema (store.py's), with a few rows.
    private func makeRingFile(_ name: String, rows: Int = 20) throws -> String {
        let p = path(name)
        let db = try RingDatabase(path: p)
        let t0 = try XCTUnwrap(WallMinute(iso: "2026-01-01T00:00"))
        try db.upsertSeries(kind: "hr", rows: (0..<rows).map {
            SeriesPoint(ts: t0.adding(minutes: 30 * $0)!, value: Double(50 + $0))
        })
        try db.addRaw(syncedAt: t0, label: "steps:0", packets: [[0x43, 0xFF]])
        return p
    }

    /// Imports `file` into a new phone database and checks that the refusal wrote nothing anywhere.
    private func assertRefused(_ file: String, _ expected: HistoryImportError,
                               file sourceFile: StaticString = #filePath, line: UInt = #line) throws {
        let phone = try RingDatabase(path: path("phone-\(UUID().uuidString).db"))
        var before: Data?
        if FileManager.default.fileExists(atPath: file) { before = try ImportFixtures.bytes(file) }
        let listing = try ImportFixtures.listing(dir)
        XCTAssertThrowsError(try phone.importHistory(fromBackupAt: file, now: now), file: sourceFile, line: line) { error in
            XCTAssertEqual(error as? HistoryImportError, expected, file: sourceFile, line: line)
        }
        if let before {
            XCTAssertEqual(try ImportFixtures.bytes(file), before, "the file was changed", file: sourceFile, line: line)
        }
        XCTAssertEqual(try ImportFixtures.listing(dir), listing, file: sourceFile, line: line)
        XCTAssertEqual(try phone.historyImports(), [], file: sourceFile, line: line)
        XCTAssertEqual(try phone.connection.scalar("SELECT COUNT(*) FROM samples")?.int, 0, file: sourceFile, line: line)
        XCTAssertEqual(try phone.connection.scalar("SELECT COUNT(*) FROM raw_packets")?.int, 0, file: sourceFile, line: line)
        XCTAssertEqual(try phone.connection.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name='phone_imports'")?.int, 0,
                       file: sourceFile, line: line)
    }

    private let requiredTables = ["samples", "sleep_sessions", "sleep_stages", "raw_packets", "sync_runs"]

    // MARK: - Refused files

    func testEmptyFileIsNotARingDatabase() throws {
        let p = path("ring-2026-11-15.db")
        XCTAssertTrue(FileManager.default.createFile(atPath: p, contents: Data()))
        try assertRefused(p, .notRingDatabase(missing: requiredTables))
    }

    func testTextFileIsNotSQLite() throws {
        let p = path("ring-2026-11-15.db")
        try Data(String(repeating: "not a database\n", count: 100).utf8).write(to: URL(fileURLWithPath: p))
        try assertRefused(p, .notSQLite)
    }

    func testShortBinaryFileIsNotSQLite() throws {
        let p = path("ring-2026-11-15.db")
        try Data([0x53, 0x51, 0x4C, 0x69, 0x74, 0x65]).write(to: URL(fileURLWithPath: p))
        try assertRefused(p, .notSQLite)
    }

    func testMissingFileCannotBeRead() throws {
        let phone = try RingDatabase.inMemory()
        XCTAssertThrowsError(try phone.importHistory(fromBackupAt: path("no-such-file.db"), now: now)) { error in
            guard case .cannotRead = error as? HistoryImportError else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("no-such-file.db")))
    }

    func testDamagedPageIsRefused() throws {
        let p = try makeRingFile("ring-2026-11-15.db", rows: 600)
        var data = try ImportFixtures.bytes(p)
        let pageSize = Int(data[16]) << 8 | Int(data[17])
        XCTAssertGreaterThan(data.count, 3 * pageSize)
        data.replaceSubrange(pageSize..<(pageSize + 64), with: [UInt8](repeating: 0x55, count: 64))  // page 2's header
        try data.write(to: URL(fileURLWithPath: p))
        let phone = try RingDatabase.inMemory()
        XCTAssertThrowsError(try phone.importHistory(fromBackupAt: p, now: now)) { error in
            guard case .damaged = error as? HistoryImportError else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try phone.historyImports(), [])
    }

    func testIntegrityCheckFailureIsRefused() throws {
        // One timestamp corrupted out of B-tree key order: the file opens, but
        // PRAGMA integrity_check reports the out-of-order row.
        let p = try makeRingFile("ring-2026-11-15.db")
        var data = try ImportFixtures.bytes(p)
        let needle = Data("2026-01-01T03:30".utf8)
        let found = try XCTUnwrap(data.range(of: needle))
        data[found.lowerBound] = UInt8(ascii: "9")
        try data.write(to: URL(fileURLWithPath: p))
        let before = try ImportFixtures.bytes(p)
        let phone = try RingDatabase.inMemory()
        XCTAssertThrowsError(try phone.importHistory(fromBackupAt: p, now: now)) { error in
            guard case .damaged(let why) = error as? HistoryImportError else { return XCTFail("\(error)") }
            XCTAssertNotEqual(why, "ok")
        }
        XCTAssertEqual(try ImportFixtures.bytes(p), before)
        XCTAssertEqual(try phone.historyImports(), [])
    }

    func testOtherSQLiteDatabaseIsNotARingDatabase() throws {
        let p = path("ring-2026-11-15.db")
        do {
            let db = try SQLiteConnection(path: p)
            try db.execute("CREATE TABLE notes (x TEXT)")
            try db.execute("INSERT INTO notes VALUES ('hello')")
        }
        try assertRefused(p, .notRingDatabase(missing: requiredTables))
    }

    /// A file whose `samples` is a view over another table (same columns) is refused: each table the import
    /// reads must be a real table in the file.
    func testViewInPlaceOfARequiredTableIsRefused() throws {
        let p = path("ring-2026-11-15.db")
        do {
            let db = try SQLiteConnection(path: p)
            try db.executeScript("""
                CREATE TABLE hidden (kind TEXT, ts TEXT, value REAL);
                CREATE VIEW samples AS SELECT kind, ts, value FROM hidden;
                CREATE TABLE sleep_sessions (start TEXT PRIMARY KEY, end TEXT, wake_day TEXT);
                CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER);
                CREATE TABLE raw_packets (id INTEGER PRIMARY KEY, synced_at TEXT, label TEXT, hex TEXT);
                CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
                INSERT INTO hidden VALUES ('hr', '2026-11-15T01:00', 55);
                """)
        }
        try assertRefused(p, .notRingDatabase(missing: ["samples"]))
    }

    /// A view in place of an optional table is refused too, not taken as an older backup without it.
    func testViewInPlaceOfAnOptionalTableIsRefused() throws {
        let p = path("ring-2026-11-15.db")
        do {
            let db = try SQLiteConnection(path: p)
            try db.executeScript("""
                CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
                CREATE TABLE sleep_sessions (start TEXT PRIMARY KEY, end TEXT, wake_day TEXT);
                CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER);
                CREATE TABLE raw_packets (id INTEGER PRIMARY KEY, synced_at TEXT, label TEXT, hex TEXT);
                CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
                CREATE VIEW link_log AS SELECT ts, 1 AS linked FROM samples;
                """)
        }
        try assertRefused(p, .notRingDatabase(missing: ["link_log"]))
    }

    /// A normal ring file still imports with the view check in place, and the read-only connection does
    /// not trust the file's schema.
    func testNormalFileImportsAndSchemaIsNotTrusted() throws {
        let p = try makeRingFile("ring-2026-11-15.db", rows: 5)
        let src = try SQLiteConnection.openReadOnly(path: p)
        XCTAssertEqual(try src.scalar("PRAGMA trusted_schema")?.int, 0)
        let phone = try RingDatabase.inMemory()
        let report = try phone.importHistory(fromBackupAt: p, now: now)
        XCTAssertFalse(report.alreadyImported)
        XCTAssertEqual(report.tables["samples"]?.added, 5)
    }

    func testMissingColumnIsNotARingDatabase() throws {
        let p = path("ring-2026-11-15.db")
        do {
            let db = try SQLiteConnection(path: p)
            try db.executeScript("""
                CREATE TABLE samples (kind TEXT, ts TEXT, PRIMARY KEY (kind, ts));
                CREATE TABLE sleep_sessions (start TEXT PRIMARY KEY, end TEXT, wake_day TEXT);
                CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER);
                CREATE TABLE raw_packets (id INTEGER PRIMARY KEY, synced_at TEXT, label TEXT, hex TEXT);
                CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
                CREATE TABLE link_log (ts TEXT PRIMARY KEY);
                """)
        }
        try assertRefused(p, .notRingDatabase(missing: ["samples.value", "link_log.linked"]))
    }

    func testOwnDatabaseIsRefused() throws {
        let p = try makeRingFile("phone.db")
        let phone = try RingDatabase(path: p)
        let before = try phone.connection.scalar("SELECT COUNT(*) FROM samples")?.int
        XCTAssertThrowsError(try phone.importHistory(fromBackupAt: p, now: now)) { error in
            XCTAssertEqual(error as? HistoryImportError, .sameDatabase)
        }
        XCTAssertThrowsError(try phone.importHistory(fromBackupAt: dir.path + "/./phone.db", now: now)) { error in
            XCTAssertEqual(error as? HistoryImportError, .sameDatabase)
        }
        XCTAssertEqual(try phone.connection.scalar("SELECT COUNT(*) FROM samples")?.int, before)
        XCTAssertEqual(try phone.historyImports(), [])
    }

    // MARK: - All or nothing

    func testAFailedImportWritesNothing() throws {
        // A backup whose morning_notes lacks the CHECK on source holds a row the phone's table refuses.
        // The rows copied before it, and the ledger, are rolled back with it.
        let p = path("ring-2026-11-15.db")
        do {
            let db = try SQLiteConnection(path: p)
            try db.executeScript("""
                CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
                CREATE TABLE sleep_sessions (start TEXT PRIMARY KEY, end TEXT, wake_day TEXT);
                CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER, PRIMARY KEY (session, ts));
                CREATE TABLE raw_packets (id INTEGER PRIMARY KEY, synced_at TEXT, label TEXT, hex TEXT, batch INTEGER);
                CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT, status TEXT);
                CREATE TABLE morning_notes (day TEXT PRIMARY KEY, created_at TEXT, facts TEXT, note_values TEXT,
                  plain TEXT, fixed TEXT, source TEXT, ai_text TEXT, reason TEXT, sent TEXT, sent_instructions TEXT,
                  sent_at TEXT);
                INSERT INTO samples VALUES ('hr', '2026-11-15T01:00', 55);
                INSERT INTO raw_packets VALUES (1, '2026-11-15T08:00', 'steps:0', '43 ff', 1);
                INSERT INTO morning_notes VALUES ('2026-11-15', '2026-11-15T08:00', '{}', '{}', 'x', '', 'other',
                  NULL, 'off', NULL, NULL, NULL);
                """)
        }
        let phone = try RingDatabase.inMemory()
        XCTAssertThrowsError(try phone.importHistory(fromBackupAt: p, now: now)) { error in
            XCTAssertTrue(error is SQLiteError, "\(error)")
        }
        XCTAssertEqual(try phone.connection.scalar("SELECT COUNT(*) FROM samples")?.int, 0)
        XCTAssertEqual(try phone.connection.scalar("SELECT COUNT(*) FROM raw_packets")?.int, 0)
        XCTAssertEqual(try phone.historyImports(), [])
        XCTAssertFalse(phone.connection.inTransaction)
        XCTAssertFalse(phone.deletesBlocked)
        XCTAssertEqual(try phone.connection.query("SELECT name FROM sqlite_temp_master"), [])
    }

    // MARK: - Keys and batches

    func testRawBatchesGroupLikeTheReparse() {
        let rows: [[SQLValue]] = [
            [.text("t1"), .text("steps:0"), .text("43 01"), .null],
            [.text("t1"), .text("steps:0"), .text("43 02"), .null],     // same legacy run
            [.text("t1"), .text("steps:0"), .text("43 03"), .integer(1)],
            [.text("t1"), .text("steps:0"), .text("43 03"), .integer(2)],  // the same reply again: its own batch
            [.text("t1"), .text("hr:x"), .text("15 ff"), .null],
            [.text("t1"), .text("steps:0"), .text("43 04"), .null],     // a new legacy run after another label
        ]
        let groups = RawBatch.groups(rows)
        XCTAssertEqual(groups.map(\.hexes.count), [2, 1, 1, 1, 1])
        XCTAssertEqual(groups[1], groups[2])
    }

    func testRowsWithoutAKeyAreSkippedAndRawIdsAreLocal() throws {
        let p = path("ring-2026-11-15.db")
        do {
            // A legacy (pre-WITHOUT ROWID) backup can hold a NULL in a primary key column; import skips it.
            let src = try SQLiteConnection(path: p)
            try src.executeScript("""
                CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
                CREATE TABLE sleep_sessions (start TEXT PRIMARY KEY, end TEXT, wake_day TEXT);
                CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER, PRIMARY KEY (session, ts));
                CREATE TABLE raw_packets (id INTEGER PRIMARY KEY, synced_at TEXT, label TEXT, hex TEXT, batch INTEGER);
                CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT, status TEXT);
                """)
            try src.execute("INSERT INTO samples VALUES ('hr', NULL, 60)")
            try src.execute("INSERT INTO raw_packets (id, synced_at, label, hex, batch) VALUES (500, 't', 'steps:0', '43 ff', 9)")
        }
        let phone = try RingDatabase.inMemory()
        try phone.addRaw(syncedAt: now, label: "steps:0", packets: [[0x43, 0x01]])
        let report = try phone.importHistory(fromBackupAt: p, now: now)
        XCTAssertEqual(report.tables["samples"], ImportCounts(source: 1, skipped: 1))
        XCTAssertEqual(report.tables["raw_packets"], ImportCounts(source: 1, added: 1))
        XCTAssertEqual(try phone.rawPackets().map(\.id), [1, 2])          // never the backup's id
        XCTAssertEqual(try phone.rawPackets().map(\.batch), [1, 2])       // a new local batch number
        XCTAssertEqual(report.rowsAdded, 1)
        XCTAssertEqual(try phone.historyImports().map(\.sourceName), ["ring-2026-11-15.db"])
    }

    // MARK: - The read-only open

    func testReadOnlyOpenNeverWrites() throws {
        let folder = dir.appendingPathComponent("Colmi Ring Backups #1 ?%", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let p = folder.appendingPathComponent("ring-2026-11-15.db").path
        do { _ = try RingDatabase(path: p) }
        let before = try ImportFixtures.bytes(p)
        let db = try SQLiteConnection.openReadOnly(path: p)
        XCTAssertTrue(db.isReadOnly)
        XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM samples")?.int, 0)
        XCTAssertThrowsError(try db.execute("INSERT INTO samples VALUES ('hr', '2026-11-15T01:00', 1)"))
        XCTAssertThrowsError(try db.execute("CREATE TABLE x (y)"))
        XCTAssertEqual(try ImportFixtures.bytes(p), before)
        XCTAssertEqual(try ImportFixtures.listing(folder), ["ring-2026-11-15.db"])
        XCTAssertThrowsError(try SQLiteConnection.openReadOnly(path: folder.appendingPathComponent("missing.db").path))
        XCTAssertEqual(try ImportFixtures.listing(folder), ["ring-2026-11-15.db"])
        XCTAssertEqual(SQLiteConnection.uriEscaped("/a b/c#d?e%f-g_h.i~j"), "/a%20b/c%23d%3Fe%25f-g_h.i~j")
        XCTAssertFalse(try SQLiteConnection(path: ":memory:").isReadOnly)
        XCTAssertNil(try SQLiteConnection(path: ":memory:").filePath)
    }

    // MARK: - The names of the Mac's backups (backup_db.sh)

    func testOnlyTheMacsBackupsMatch() {
        for name in ["ring-2026-11-15.db", "ring-2026-11-15.db.gz", ".ring-2026-11-16.db.icloud", ".ring-2026-11-16.db.gz.icloud",
                     "ring-2027-01-01.db"] {
            XCTAssertTrue(MacBackupName.matches(name), name)
        }
        for name in ["today.json", ".today.json.4242.tmp", "ring.db", "notes.txt", ".ring-2026-11-16.db.tmp",
                     ".ring-2026-11-16.db.4242.tmp", ".ring-2026-11-16.db.tmp.icloud", ".ring-2026-11-20.db.gz.4242.tmp",
                     "ring-before-handover-2026-11-20.db", "ring-2026-02-30.db", "ring-2026-02-30.db.gz", "RING-2026-11-18.db",
                     "ring-2026-11-19.DB", "ring-2026-11-19.db ", "ring-2026-1-19.db", "ring-20261119.db",
                     "x/ring-2026-11-21.db", "ring-2026-11-21.db.icloud", "ring-2026-11-22.db-journal", "", ".icloud"] {
            XCTAssertFalse(MacBackupName.matches(name), name)
        }
    }
}
