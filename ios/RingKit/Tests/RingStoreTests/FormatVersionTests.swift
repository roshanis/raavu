// RingStoreTests: the database format number (PRAGMA user_version, `RingSchema.formatVersion`).
// A new or older file is brought to the current format; a file from a newer version of the app is refused,
// opened directly or imported as a backup, before anything is written, and every row the newer version
// committed stays. Synthetic values only.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class FormatVersionTests: XCTestCase {
    private var dir: URL!
    private let now = WallMinute(iso: "2026-12-20T07:30")!

    override func setUpWithError() throws {
        dir = try ImportFixtures.tempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    private func format(of path: String) throws -> Int {
        let db = try SQLiteConnection(path: path)
        return try RingSchema.storedFormat(db)
    }

    private func setFormat(_ value: Int, at path: String) throws {
        let db = try SQLiteConnection(path: path)
        try db.execute(SQL(trusted: "PRAGMA user_version = \(value)"))
    }

    /// A ring database with a few heart-rate readings.
    private func makeRingFile(_ name: String) throws -> String {
        let p = path(name)
        let db = try RingDatabase(path: p)
        let t0 = try XCTUnwrap(WallMinute(iso: "2026-01-01T00:00"))
        try db.upsertSeries(kind: "hr", rows: (0..<5).map {
            SeriesPoint(ts: t0.adding(minutes: 30 * $0)!, value: Double(55 + $0))
        })
        return p
    }

    func testTheConcurrentReaderRefusesANewerFile() throws {
        let p = try makeRingFile("reader.db")
        let writer = try RingDatabase(path: p)
        try writer.enableWAL()
        XCTAssertNoThrow(try RingDatabase.openConcurrentReader(path: p))
        try setFormat(RingSchema.formatVersion + 1, at: p)
        XCTAssertThrowsError(try RingDatabase.openConcurrentReader(path: p)) { error in
            guard case RingSchemaError.newerFormat(let found, _) = error else {
                return XCTFail("expected newerFormat, got \(error)")
            }
            XCTAssertEqual(found, RingSchema.formatVersion + 1)
        }
    }

    func testTheFormatIsOne() {
        XCTAssertEqual(RingSchema.formatVersion, 1)
    }

    func testANewDatabaseIsNumbered() throws {
        let memory = try RingDatabase.inMemory()
        XCTAssertEqual(try RingSchema.storedFormat(memory.connection), RingSchema.formatVersion)
        let p = try makeRingFile("new.db")
        XCTAssertEqual(try format(of: p), RingSchema.formatVersion)
    }

    func testAnUnnumberedFileIsNumberedAndKeepsItsReadings() throws {
        let p = try makeRingFile("old.db")
        try setFormat(0, at: p)
        XCTAssertEqual(try format(of: p), 0)
        let reopened = try RingDatabase(path: p)
        XCTAssertEqual(try RingSchema.storedFormat(reopened.connection), RingSchema.formatVersion)
        XCTAssertEqual(try reopened.connection.scalar("SELECT COUNT(*) FROM samples WHERE kind = 'hr'")?.int, 5)
    }

    func testTheOldestTableShapesAreMigratedAndNumbered() throws {
        let p = path("oldest.db")
        do {
            let db = try SQLiteConnection(path: p)
            try db.executeScript("""
                CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
                CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER);
                CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
                INSERT INTO samples VALUES ('hr', '2026-01-01T00:00', 60);
                """)
        }
        let db = try RingDatabase(path: p)
        XCTAssertEqual(try RingSchema.storedFormat(db.connection), RingSchema.formatVersion)
        XCTAssertEqual(try db.connection.scalar("SELECT value FROM samples WHERE kind = 'hr'")?.double, 60)
    }

    func testReopeningKeepsTheFormat() throws {
        let p = try makeRingFile("again.db")
        _ = try RingDatabase(path: p)
        _ = try RingDatabase(path: p)
        XCTAssertEqual(try format(of: p), RingSchema.formatVersion)
    }

    func testAFileFromANewerVersionIsRefusedAndLeftAsItIs() throws {
        let p = try makeRingFile("newer.db")
        try setFormat(RingSchema.formatVersion + 1, at: p)
        let before = try ImportFixtures.bytes(p)
        XCTAssertThrowsError(try RingDatabase(path: p)) { error in
            XCTAssertEqual(error as? RingSchemaError,
                           .newerFormat(found: RingSchema.formatVersion + 1, supported: RingSchema.formatVersion))
            XCTAssertTrue(String(describing: error).contains("Nothing was changed"))
        }
        XCTAssertEqual(try ImportFixtures.bytes(p), before)
        XCTAssertEqual(try format(of: p), RingSchema.formatVersion + 1)
    }

    /// The format, the heart-rate values and the integrity check, read by a fresh connection.
    private func contents(of path: String) throws -> (Int, [Double], String) {
        let db = try SQLiteConnection(path: path)
        let values = try db.query("SELECT value FROM samples WHERE kind = 'hr' ORDER BY ts").compactMap { $0[0].double }
        return (try RingSchema.storedFormat(db), values, try db.scalar("PRAGMA integrity_check")?.string ?? "")
    }

    func testANewerFileWithCommittedWALFramesIsRefusedAndKeepsThem() throws {
        // A newer version committed its format number and a row to the -wal file and stopped before a
        // checkpoint (the copy is taken while the writer is still open). Whether SQLite folds the -wal into
        // the file when the refusing connection closes or not, every committed row stays.
        let live = try makeRingFile("live.db")
        let writer = try SQLiteConnection(path: live)
        try writer.execute("PRAGMA journal_mode = WAL")
        try writer.execute("PRAGMA wal_autocheckpoint = 0")
        try writer.execute(SQL(trusted: "PRAGMA user_version = \(RingSchema.formatVersion + 1)"))
        try writer.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', '2026-01-02T00:00', 61)")
        let copy = path("copy.db")
        try FileManager.default.copyItem(atPath: live, toPath: copy)
        try FileManager.default.copyItem(atPath: live + "-wal", toPath: copy + "-wal")
        XCTAssertGreaterThan(try ImportFixtures.bytes(copy + "-wal").count, 0)
        XCTAssertThrowsError(try RingDatabase(path: copy)) { error in
            XCTAssertEqual(error as? RingSchemaError,
                           .newerFormat(found: RingSchema.formatVersion + 1, supported: RingSchema.formatVersion))
        }
        let (found, values, check) = try contents(of: copy)
        XCTAssertEqual(found, RingSchema.formatVersion + 1)
        XCTAssertEqual(values, [55, 56, 57, 58, 59, 61])
        XCTAssertEqual(check, "ok")
        _ = writer
    }

    func testARefusalLetsGoOfEveryLock() throws {
        // Codex: a refusing open must not keep a transaction open. Right after it, another connection takes the
        // exclusive lock, and in WAL mode a full checkpoint, without waiting.
        for mode in ["DELETE", "WAL"] {
            let p = try makeRingFile("locks-\(mode).db")
            do {
                let raw = try SQLiteConnection(path: p)
                try raw.execute(SQL(trusted: "PRAGMA journal_mode = \(mode)"))
                try raw.execute(SQL(trusted: "PRAGMA user_version = \(RingSchema.formatVersion + 1)"))
            }
            XCTAssertThrowsError(try RingDatabase(path: p))
            let other = try SQLiteConnection(path: p)
            try other.setBusyTimeout(milliseconds: 0)
            if mode == "WAL" { XCTAssertNoThrow(try other.checkpointWAL(), mode) }
            XCTAssertNoThrow(try other.execute("BEGIN EXCLUSIVE"), mode)
            try? other.execute("ROLLBACK")
        }
    }

    /// A DELETE-mode file whose writer stopped mid-transaction after dirty pages spilled to the main file:
    /// the copy has a hot rollback journal, so its first read needs recovery. Committed format: `format`.
    private func hotJournalCopy(format: Int, name: String) throws -> String {
        let live = try makeRingFile("\(name)-live.db")
        let writer = try SQLiteConnection(path: live)
        try writer.execute("PRAGMA journal_mode = DELETE")
        try writer.execute(SQL(trusted: "PRAGMA user_version = \(format)"))
        // Antigravity: on Apple's SQLite many small rows never spilled, so the journal wasn't hot. Larger
        // rows and cache_spill force dirty pages into the main file before the commit.
        try writer.execute("PRAGMA cache_size = 1")
        try writer.execute("PRAGMA cache_spill = 1")
        try writer.execute("BEGIN IMMEDIATE")
        let filler = String(repeating: "x", count: 200)
        for i in 0..<500 {
            try writer.execute(SQL(trusted: "INSERT INTO samples (kind, ts, value) VALUES ('hr', '2026-02-01T\(i)\(filler)', 61)"))
        }
        // A hot journal starts with SQLite's journal header; a journal of zeros is not hot.
        let header = try ImportFixtures.bytes(live + "-journal").prefix(8)
        XCTAssertEqual(Array(header), [0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7], "the journal is not hot")
        let copy = path("\(name).db")
        try FileManager.default.copyItem(atPath: live, toPath: copy)
        try FileManager.default.copyItem(atPath: live + "-journal", toPath: copy + "-journal")
        try writer.execute("ROLLBACK")
        return copy
    }

    func testAFileThatNeedsRecoveryStillOpens() throws {
        let copy = try hotJournalCopy(format: RingSchema.formatVersion, name: "hot-current")
        let db = try RingDatabase(path: copy)
        XCTAssertEqual(try RingSchema.storedFormat(db.connection), RingSchema.formatVersion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy + "-journal"))  // recovered as usual
    }

    func testANewerFileThatNeedsRecoveryIsRefusedAndKeepsWhatTheNewerVersionCommitted() throws {
        // SQLite rolls back the newer version's half-done write (as the newer version would on its next open);
        // what it committed, the format and the readings, stays.
        let copy = try hotJournalCopy(format: RingSchema.formatVersion + 1, name: "hot-newer")
        XCTAssertThrowsError(try RingDatabase(path: copy)) { error in
            XCTAssertTrue(error is RingSchemaError, "\(error)")
        }
        let (found, values, check) = try contents(of: copy)
        XCTAssertEqual(found, RingSchema.formatVersion + 1)
        XCTAssertEqual(values, [55, 56, 57, 58, 59])
        XCTAssertEqual(check, "ok")
    }

    func testTwoOpensAtOnceBothSucceed() throws {
        let file = try makeRingFile("together.db")
        try SQLiteConnection(path: file).execute("PRAGMA journal_mode = DELETE")
        let failures = Failures()
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            for _ in 0..<5 {
                do { _ = try RingDatabase(path: file) } catch { failures.add("\(error)") }
            }
        }
        XCTAssertEqual(failures.all, [])
    }

    func testCheckFormatAcceptsCurrentAndOlder() throws {
        let db = try SQLiteConnection(path: ":memory:")
        for value in [0, RingSchema.formatVersion] {
            try db.execute(SQL(trusted: "PRAGMA user_version = \(value)"))
            XCTAssertNoThrow(try RingSchema.checkFormat(db))
        }
        try db.execute(SQL(trusted: "PRAGMA user_version = 99"))
        XCTAssertThrowsError(try RingSchema.checkFormat(db))
    }

    func testABackupFromANewerVersionIsNotImportedAndNothingChanges() throws {
        let backup = try makeRingFile("ring-2026-12-19.db")
        try setFormat(RingSchema.formatVersion + 1, at: backup)
        let backupBefore = try ImportFixtures.bytes(backup)
        let phonePath = path("phone.db")
        let phone = try RingDatabase(path: phonePath)
        let phoneRowsBefore = try phone.connection.scalar("SELECT COUNT(*) FROM samples")?.int
        XCTAssertThrowsError(try phone.importHistory(fromBackupAt: backup, now: now)) { error in
            XCTAssertEqual(error as? HistoryImportError,
                           .newerFormat(found: RingSchema.formatVersion + 1, supported: RingSchema.formatVersion))
        }
        XCTAssertEqual(try ImportFixtures.bytes(backup), backupBefore)
        XCTAssertEqual(try phone.connection.scalar("SELECT COUNT(*) FROM samples")?.int, phoneRowsBefore)
        XCTAssertEqual(try phone.historyImports().count, 0)
    }

    func testAnUnnumberedBackupStillImports() throws {
        let backup = try makeRingFile("ring-2026-12-18.db")
        try setFormat(0, at: backup)
        let phone = try RingDatabase(path: path("phone2.db"))
        let report = try phone.importHistory(fromBackupAt: backup, now: now)
        XCTAssertEqual(report.tables["samples"]?.added, 5)
    }
}

/// Errors collected from several threads.
private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ text: String) { lock.lock(); list.append(text); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
}
