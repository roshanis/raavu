// RingStoreTests: the snapshot of a phone backup, a copy made through SQLite's own backup on the
// database's own connection. Synthetic rows in temporary files only.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class BackupSnapshotTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try ImportFixtures.tempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    /// A phone database with rows in every table, the phone-only import ledger included.
    static func makePhoneDatabase(at path: String) throws -> RingDatabase {
        let db = try RingDatabase(path: path)
        let t0 = try XCTUnwrap(WallMinute(iso: "2026-11-17T22:00"))
        try db.upsertSeries(kind: "hr", rows: (0..<40).map { SeriesPoint(ts: t0.adding(minutes: 30 * $0)!, value: Double(55 + $0 % 7)) })
        try db.upsertSeries(kind: "spo2", rows: (0..<8).map { SeriesPoint(ts: t0.adding(minutes: 60 * $0)!, value: 97) })
        let start = try XCTUnwrap(WallMinute(iso: "2026-11-17T23:10"))
        try db.upsertSleep([SleepSession(start: start, end: try XCTUnwrap(WallMinute(iso: "2026-11-18T06:40")), stages: [
            SleepStage(start: start, stage: "light", minutes: 200),
            SleepStage(start: nil, stage: "deep", minutes: 130),
            SleepStage(start: nil, stage: "rem", minutes: 120),
        ])])
        // A reading and a night sent again with other values: the first copies go to past_samples and past_sleep.
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t0, value: 60)])
        try db.upsertSleep([SleepSession(start: start, end: try XCTUnwrap(WallMinute(iso: "2026-11-18T06:50")), stages: [
            SleepStage(start: start, stage: "light", minutes: 460),
        ])])
        try db.addRaw(syncedAt: try XCTUnwrap(WallMinute(iso: "2026-11-18T07:45")), label: "steps:0",
                      packets: [[0x43, 0x01, 0x02], [0x43, 0xFF]])
        try db.recordRun(ts: try XCTUnwrap(WallMinute(iso: "2026-11-18T07:45")), status: "ok", battery: 81, notesJSON: "{}")
        try db.addBattery(ts: try XCTUnwrap(WallMinute(iso: "2026-11-18T07:45")), percent: 81, charging: false, source: "sync")
        try db.connection.execute("INSERT INTO link_log (ts, linked, hid_devices) VALUES (?,?,?)",
                                  [.text("2026-11-18T07:45"), .integer(1), .integer(0)])
        try db.connection.execute("""
            INSERT INTO morning_notes (day, created_at, facts, note_values, plain, fixed, source, reason) \
            VALUES (?,?,?,?,?,?,?,?)
            """, [.text("2026-11-18"), .text("2026-11-18T07:46"), .text("{}"), .text("{}"), .text("A plain note."),
                  .text(""), .text("plain"), .text("ok")])
        try db.connection.executeScript(RingSchema.phoneImportsTable)
        try db.connection.execute("""
            INSERT INTO phone_imports (sha256, imported_at, kind, source_name, counts) VALUES (?,?,?,?,?)
            """, [.text(String(repeating: "ab", count: 32)), .text("2026-11-16T07:30"), .text("mac-backup"),
                  .text("ring-2026-11-16.db"), .text("{}")])
        return db
    }

    /// Every table's rows, in rowid (or primary-key for WITHOUT ROWID) order, by table name.
    private func dump(_ connection: SQLiteConnection) throws -> [String: [[SQLValue]]] {
        var out: [String: [[SQLValue]]] = [:]
        let tables = try connection.query("SELECT name, sql FROM sqlite_master WHERE type='table' ORDER BY name")
        for row in tables {
            guard let table = row[0].string else { continue }
            let withoutRowid = (row[1].string ?? "").uppercased().contains("WITHOUT ROWID")
            let order = withoutRowid ? "1, 2" : "rowid"
            out[table] = try connection.query(SQL(trusted: "SELECT * FROM \(table) ORDER BY \(order)"))
        }
        return out
    }

    private func sha(_ path: String) throws -> String { try RingSHA256.hex(fileAtPath: path) }

    // MARK: - The copy

    func testSnapshotCopiesEveryTableExactly() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let copy = try db.writeBackup(toPath: path("ring-phone-2026-11-18.db"))
        XCTAssertEqual(copy.path, path("ring-phone-2026-11-18.db"))
        let source = try dump(db.connection)
        XCTAssertNotNil(source["phone_imports"])
        XCTAssertNotNil(source["morning_notes"])
        XCTAssertGreaterThanOrEqual(source.count, 9)
        for (table, rows) in source where table != "sqlite_sequence" {
            XCTAssertFalse(rows.isEmpty, table)
        }
        XCTAssertEqual(try dump(try SQLiteConnection.openReadOnly(path: copy.path)), source)
        // The schema text is copied too, character for character.
        let schema: SQL = "SELECT type, name, sql FROM sqlite_master ORDER BY type, name"
        XCTAssertEqual(try SQLiteConnection.openReadOnly(path: copy.path).query(schema), try db.connection.query(schema))
    }

    func testSnapshotOfAnInMemoryDatabase() throws {
        let db = try RingDatabase.inMemory()
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: try XCTUnwrap(WallMinute(iso: "2026-11-18T01:00")), value: 52)])
        let copy = try db.writeBackup(toPath: path("ring-phone-2026-11-18.db"))
        XCTAssertEqual(try SQLiteConnection.openReadOnly(path: copy.path).scalar("SELECT value FROM samples")?.double, 52)
    }

    func testSnapshotPassesIntegrityAndTheImportCheck() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let copy = try db.writeBackup(toPath: path("ring-phone-2026-11-18.db"))
        let opened = try SQLiteConnection.openReadOnly(path: copy.path)
        XCTAssertEqual(try opened.scalar("PRAGMA integrity_check")?.string, "ok")
        XCTAssertNoThrow(try HistoryImport.checkSource(opened))
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? NSNumber)
        XCTAssertEqual(copy.bytes, size.int64Value)
        XCTAssertEqual(copy.sha256, try sha(copy.path))
        XCTAssertEqual(copy.sha256.count, 64)
    }

    func testSnapshotLeavesTheSourceUnchanged() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let rowsBefore = try dump(db.connection)
        let before = try sha(path("ring.db"))
        _ = try db.writeBackup(toPath: path("ring-phone-2026-11-18.db"))
        XCTAssertEqual(try sha(path("ring.db")), before)
        XCTAssertEqual(try dump(db.connection), rowsBefore)
        XCTAssertFalse(db.deletesBlocked)
        XCTAssertFalse(db.connection.inTransaction)
    }

    func testSnapshotIsOneFile() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        _ = try db.writeBackup(toPath: path("ring-phone-2026-11-18.db"))
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(after.subtracting(before), ["ring-phone-2026-11-18.db"])
        for suffix in ["-journal", "-wal", "-shm"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: path("ring-phone-2026-11-18.db" + suffix)), suffix)
        }
    }

    // MARK: - The app's own files

    private let entries = ["day-tags.json": Data(#"{"days":{"2026-11-18":["alcohol"]}}"#.utf8), "empty.json": Data(),
                           "experiments.json": Data([0, 255, 1, 0, 10])]

    func testTheFilesGoWithTheCopyAndNeverIntoTheDatabase() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let rows = try dump(db.connection), before = try sha(path("ring.db"))
        for name in ["ring-phone-2026-11-18.db", "ring-phone-2026-11-19.db.gz"] {
            let copy = try db.writeBackup(toPath: path(name), files: entries)
            var plain = copy.path
            if name.hasSuffix(".gz") {
                plain = path("unzipped.db")
                try BackupGzip.decompress(from: copy.path, to: plain)
            }
            XCTAssertEqual(try sha(plain), copy.contentSHA256)
            let opened = try SQLiteConnection.openReadOnly(path: plain)
            XCTAssertEqual(try BackupFiles.read(opened), entries)
            XCTAssertEqual(try opened.scalar("PRAGMA integrity_check")?.string, "ok")
            XCTAssertNoThrow(try HistoryImport.checkSource(opened))
            // Every ring table is as it was.
            var copied = try dump(opened)
            XCTAssertNotNil(copied.removeValue(forKey: "app_files"))
            XCTAssertEqual(copied, rows)
        }
        XCTAssertEqual(try sha(path("ring.db")), before)
        XCTAssertEqual(try dump(db.connection), rows)
        for left in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
            XCTAssertFalse(left.hasSuffix("-journal") || left.hasSuffix("-wal") || left.hasSuffix("-shm") || left.hasSuffix(".tmp"), left)
        }
    }

    /// The same database with the same files is the same backup (it is not saved twice), and a changed file makes another.
    func testAChangedFileMakesAnotherBackup() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        var changed = entries
        changed["day-tags.json"] = Data(#"{"days":{"2026-11-18":["travel"]}}"#.utf8)
        let shas = try [entries, entries, changed, [:], [:]].enumerated().map {
            try db.writeBackup(toPath: path("copy-\($0.offset).db.gz"), files: $0.element).contentSHA256
        }
        XCTAssertEqual(shas[0], shas[1])
        XCTAssertEqual(shas[3], shas[4])
        XCTAssertEqual(Set(shas).count, 3)
        // Without files the copy is what earlier versions saved: no table is added.
        try BackupGzip.decompress(from: path("copy-3.db.gz"), to: path("plain.db"))
        let plain = try SQLiteConnection.openReadOnly(path: path("plain.db"))
        XCTAssertEqual(try plain.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name = 'app_files'")?.int, 0)
        XCTAssertEqual(try BackupFiles.read(plain), [:])
    }

    /// Something else under the table's name, or in it, brings nothing back and stops nothing.
    func testAStrangeTableOfFilesIsPassedOver() throws {
        for (n, script) in ["CREATE VIEW app_files AS SELECT 'day-tags.json' AS name, x'00' AS data",
                            "CREATE TABLE app_files (other TEXT)",
                            "CREATE TABLE app_files (name, data); INSERT INTO app_files VALUES (1, x'00'), ('a', 'text'), (NULL, NULL)"].enumerated() {
            let db = try Self.makePhoneDatabase(at: path("ring-\(n).db"))
            let copy = try db.writeBackup(toPath: path("copy-\(n).db"))
            try SQLiteConnection(path: copy.path).executeScript(SQL(trusted: script))
            let opened = try SQLiteConnection.openReadOnly(path: copy.path)
            XCTAssertEqual(try BackupFiles.read(opened), [:], script)
            XCTAssertNoThrow(try HistoryImport.checkSource(opened), script)
        }
    }

    // MARK: - Refusals

    func testSnapshotRefusesAnExistingDestination() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let target = path("ring-phone-2026-11-18.db")
        let foreign = Data("someone else's file".utf8)
        try foreign.write(to: URL(fileURLWithPath: target))
        XCTAssertThrowsError(try db.writeBackup(toPath: target)) { error in
            XCTAssertEqual(error as? PhoneBackupError, .destinationExists)
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)), foreign)
        // Its own file is never a destination either.
        XCTAssertThrowsError(try db.writeBackup(toPath: path("ring.db"))) { error in
            XCTAssertEqual(error as? PhoneBackupError, .destinationExists)
        }
    }

    func testSnapshotRefusesInsideATransaction() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let target = path("ring-phone-2026-11-18.db")
        try db.connection.transaction {
            try db.connection.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', '2026-11-20T12:00', 99)")
            XCTAssertThrowsError(try db.writeBackup(toPath: target)) { error in
                XCTAssertEqual(error as? PhoneBackupError, .insideTransaction)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target))
    }

    /// The store's guard: while a sync session or an import is writing (inside `withNoDeletes`), no copy is
    /// made, even between two of its writes when no transaction is open.
    func testSnapshotRefusesWhileTheStoreIsWriting() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let target = path("ring-phone-2026-11-18.db")
        try db.withNoDeletes {
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: try XCTUnwrap(WallMinute(iso: "2026-11-20T12:00")), value: 70)])
            XCTAssertFalse(db.connection.inTransaction)
            XCTAssertThrowsError(try db.writeBackup(toPath: target)) { error in
                XCTAssertEqual(error as? PhoneBackupError, .storeBusy)
            }
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: try XCTUnwrap(WallMinute(iso: "2026-11-20T12:30")), value: 71)])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target))
        // Once the writing is over, the copy holds both rows of it.
        let copy = try db.writeBackup(toPath: target)
        XCTAssertEqual(try SQLiteConnection.openReadOnly(path: copy.path)
            .scalar("SELECT COUNT(*) FROM samples WHERE ts >= '2026-11-20T00:00'")?.int, 2)
    }

    func testAFailureAfterTheFileExistsLeavesNoFile() throws {
        // A database without one of the ring tables: SQLite's backup succeeds and the file exists, then the
        // import check refuses the copy, and the copy is removed again.
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        try db.connection.execute("DROP TABLE sync_runs")
        let target = path("ring-phone-2026-11-18.db")
        XCTAssertThrowsError(try db.writeBackup(toPath: target)) { error in
            XCTAssertEqual(error as? PhoneBackupError, .copyNotRingDatabase(["sync_runs"]))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target + "-journal"))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["ring.db"])
    }

    func testABackupThatCannotStartLeavesNoFile() throws {
        let db = try Self.makePhoneDatabase(at: path("ring.db"))
        let target = path("no-such-folder/ring-phone-2026-11-18.db")
        XCTAssertThrowsError(try db.writeBackup(toPath: target)) { error in
            guard case .copyFailed = error as? PhoneBackupError else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target))
    }
}
