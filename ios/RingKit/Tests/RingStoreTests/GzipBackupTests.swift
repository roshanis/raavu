// RingStoreTests: PR 903 gzip backup compression, verification, unchanged skipping and transparent restore
// of both ".db.gz" and legacy ".db" backups. Synthetic rows in temporary files only.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class GzipBackupTests: XCTestCase {
    private var dir: URL!
    private let now = WallMinute(iso: "2026-11-19T09:00")!

    override func setUpWithError() throws {
        dir = try ImportFixtures.tempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    func testGzipBackupShrinksAndVerifiesDeterministically() throws {
        let db = try BackupSnapshotTests.makePhoneDatabase(at: path("ring.db"))
        let plain = try db.writeBackup(toPath: path("ring-phone-2026-11-19.db"))
        let gz1 = try db.writeBackup(toPath: path("ring-phone-2026-11-19.db.gz"))
        let gz2 = try db.writeBackup(toPath: path("ring-phone-2026-11-20.db.gz"))

        XCTAssertTrue(BackupGzip.isGzipFile(atPath: gz1.path))
        XCTAssertFalse(BackupGzip.isGzipFile(atPath: plain.path))
        XCTAssertLessThan(gz1.bytes, plain.bytes)
        XCTAssertEqual(gz1.contentSHA256, plain.sha256)
        XCTAssertEqual(gz1.contentSHA256, gz2.contentSHA256)
        XCTAssertEqual(gz1.sha256, gz2.sha256)
        XCTAssertEqual(try BackupGzip.verify(gzipAtPath: gz1.path), plain.sha256)
        // Temporary sqlite staging file is cleaned up.
        XCTAssertFalse(FileManager.default.fileExists(atPath: gz1.path + ".sqlite.tmp"))
    }

    func testImportRestoresGzipAndLegacyIdentically() throws {
        let src = try BackupSnapshotTests.makePhoneDatabase(at: path("ring.db"))
        let plain = try src.writeBackup(toPath: path("ring-2026-11-19.db"))
        let gz = try src.writeBackup(toPath: path("ring-2026-11-19.db.gz"))

        let fromPlain = try RingDatabase.inMemory()
        let rPlain = try fromPlain.importHistory(fromBackupAt: plain.path, now: now)
        let fromGz = try RingDatabase.inMemory()
        let rGz = try fromGz.importHistory(fromBackupAt: gz.path, now: now)

        XCTAssertFalse(rGz.alreadyImported)
        XCTAssertEqual(rGz.sourceName, "ring-2026-11-19.db.gz")
        XCTAssertEqual(rGz.sha256, gz.sha256)
        XCTAssertEqual(rGz.tables, rPlain.tables)
        XCTAssertEqual(rGz.missingTables, rPlain.missingTables)

        // Importing the same .db.gz a second time hits the ledger and writes nothing.
        let again = try fromGz.importHistory(fromBackupAt: gz.path, now: now)
        XCTAssertTrue(again.alreadyImported)
        XCTAssertEqual(again.rowsAdded, 0)
        // Original .db.gz is untouched.
        XCTAssertEqual(try RingSHA256.hex(fileAtPath: gz.path), gz.sha256)
    }

    func testCorruptOrFakeGzipBackupIsRefusedWithZeroWrites() throws {
        let src = try BackupSnapshotTests.makePhoneDatabase(at: path("ring.db"))
        let gz = try src.writeBackup(toPath: path("ring-2026-11-19.db.gz"))
        var damaged = try Data(contentsOf: URL(fileURLWithPath: gz.path))
        // Corrupt a payload byte near the end.
        damaged[damaged.count - 5] ^= 0xFF
        let corruptPath = path("ring-2026-11-19-corrupt.db.gz")
        try damaged.write(to: URL(fileURLWithPath: corruptPath))

        let target = try RingDatabase.inMemory()
        XCTAssertThrowsError(try target.importHistory(fromBackupAt: corruptPath, now: now)) { error in
            guard case HistoryImportError.damaged = error else { return XCTFail("\(error)") }
        }
        // Truncated gzip is also refused.
        let truncatedPath = path("ring-2026-11-19-trunc.db.gz")
        try damaged.prefix(20).write(to: URL(fileURLWithPath: truncatedPath))
        XCTAssertThrowsError(try target.importHistory(fromBackupAt: truncatedPath, now: now)) { error in
            guard case HistoryImportError.damaged = error else { return XCTFail("\(error)") }
        }
        // Plain non-gzip file with .gz suffix is refused as notSQLite.
        let fakePath = path("ring-2026-11-19-fake.db.gz")
        try Data("not a gzip file".utf8).write(to: URL(fileURLWithPath: fakePath))
        XCTAssertThrowsError(try target.importHistory(fromBackupAt: fakePath, now: now)) { error in
            XCTAssertEqual(error as? HistoryImportError, .notSQLite)
        }
        XCTAssertEqual(try target.historyImports(), [])
    }

    func testPhoneBackupNamesRecognizeBothGzipAndLegacyAndPreferGzip() throws {
        XCTAssertFalse(MacBackupName.matches("ring-phone-2026-11-19.db.gz"))
        XCTAssertNil(PhoneBackupName("ring-2026-11-19.db.gz"))
        // Mac .db.gz is recognized as a Mac folder by PhoneBackupFolder.
        XCTAssertEqual(PhoneBackupFolder.verdict(names: ["ring-2026-11-19.db.gz"], marker: .absent, owner: "me"),
                       .macFolder)
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [".ring-2026-11-19.db.gz.icloud"], marker: .absent, owner: "me"),
                       .macFolder)

        let phoneNames = ["ring-phone-2026-11-18.db", "ring-phone-2026-11-19.db", "ring-phone-2026-11-19.db.gz"]
        let newestPhone = try XCTUnwrap(PhoneBackupName.newest(in: phoneNames))
        XCTAssertEqual(newestPhone.listedName, "ring-phone-2026-11-19.db.gz")
        XCTAssertTrue(newestPhone.isCompressed)
    }

    func testSaveSkipsWhenUnchangedAndWritesWhenChangedOrMissing() throws {
        let folderURL = dir.appendingPathComponent("Chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let folder = DirectoryFolder(folderURL)
        let db = try BackupSnapshotTests.makePhoneDatabase(at: path("ring.db"))
        let snap1 = try db.writeBackup(toPath: path("s1.db.gz"))

        // First backup writes marker and Day 1 file.
        let day1 = RingDay(iso: "2026-11-18")!
        let saved1 = try PhoneBackupSave.save(snap1, day: day1, into: folder, owner: "me",
                                              written: [], newFolder: "f1").get()
        XCTAssertFalse(saved1.skippedUnchanged)
        XCTAssertEqual(saved1.written.contentSHA256, snap1.contentSHA256)
        let changesAfterDay1 = folder.changes.count

        // Same day, unchanged DB: skips with zero writes!
        let snap1Again = try db.writeBackup(toPath: path("s1b.db.gz"))
        let saved1Again = try PhoneBackupSave.save(snap1Again, day: day1, into: folder, owner: "me",
                                                   written: [saved1.written], newFolder: "unused").get()
        XCTAssertTrue(saved1Again.skippedUnchanged)
        XCTAssertEqual(saved1Again.written, saved1.written)
        XCTAssertEqual(folder.changes.count, changesAfterDay1)

        // Next day, still unchanged DB: skips writing a duplicate Day 2 file!
        let day2 = RingDay(iso: "2026-11-19")!
        let saved2Unchanged = try PhoneBackupSave.save(snap1Again, day: day2, into: folder, owner: "me",
                                                       written: [saved1.written], newFolder: "unused").get()
        XCTAssertTrue(saved2Unchanged.skippedUnchanged)
        XCTAssertEqual(saved2Unchanged.written.day, "2026-11-18")
        XCTAssertEqual(folder.changes.count, changesAfterDay1)

        // If the previous file was removed from the folder, do NOT skip: write a fresh copy!
        try FileManager.default.removeItem(at: folderURL.appendingPathComponent("ring-phone-2026-11-18.db.gz"))
        let saved2Restored = try PhoneBackupSave.save(snap1Again, day: day2, into: folder, owner: "me",
                                                      written: [saved1.written], newFolder: "unused").get()
        XCTAssertFalse(saved2Restored.skippedUnchanged)
        XCTAssertEqual(saved2Restored.written.day, "2026-11-19")

        // When data changes, writes a new copy on the next day.
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-20T08:00")!, value: 64)])
        let snap3 = try db.writeBackup(toPath: path("s3.db.gz"))
        XCTAssertNotEqual(snap3.contentSHA256, snap1.contentSHA256)
        let day3 = RingDay(iso: "2026-11-20")!
        let saved3 = try PhoneBackupSave.save(snap3, day: day3, into: folder, owner: "me",
                                              written: [saved1.written, saved2Restored.written],
                                              newFolder: "unused").get()
        XCTAssertFalse(saved3.skippedUnchanged)
        XCTAssertEqual(saved3.written.day, "2026-11-20")
    }
}
