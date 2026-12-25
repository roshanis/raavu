// RingKitTests: a locked phone backup (#128) is brought back with the key that locked it and with no
// other, and a plain copy from before locking still comes back. Synthetic rows in temporary files only.
// The sealer here is a stand-in (not encryption) so this runs on Linux; AES-GCM is tested on the Mac.
import Foundation
import XCTest
import RingKit
@testable import RingStore

/// XOR with the key and a 16-byte check over key, additional data and bytes: enough to tell a wrong key
/// or a changed byte, as AES-GCM does.
private struct StandInSealer: BackupSealer {
    private func check(_ key: Data, _ aad: Data, _ body: Data) -> Data {
        var acc = [UInt8](repeating: 0, count: 16)
        for (i, b) in (key + aad + body).enumerated() { acc[i % 16] = acc[i % 16] &* 31 &+ b &+ UInt8(i & 0xFF) }
        return Data(acc)
    }

    private func mix(_ data: Data, _ key: Data) -> Data {
        Data(data.enumerated().map { $0.element ^ key[key.startIndex + $0.offset % key.count] })
    }

    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        let body = mix(plain, key)
        return body + check(key, aad, body)
    }

    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        let body = Data(sealed.dropLast(16))
        guard sealed.count >= 16, Data(sealed.suffix(16)) == check(key, aad, body) else { throw BackupLockError.damaged }
        return mix(body, key)
    }
}

final class LockedBackupRestoreTests: XCTestCase {
    private var dir: URL!
    private let now = WallMinute(iso: "2026-11-19T09:00")!
    private let key = Data((0..<32).map { UInt8(($0 * 7 + 3) & 0xFF) })
    private let otherKey = Data((0..<32).map { UInt8(($0 * 11 + 5) & 0xFF) })

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringkit-locked-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    /// A phone with a few made-up heart rate readings and its locked copy.
    private func lockedCopy() throws -> (plain: PhoneBackupCopy, locked: PhoneBackupCopy) {
        let phone = try RingHistory(path: path("ring.db"))
        let day = try XCTUnwrap(RingDay(iso: "2026-11-18"))
        try phone.database.upsertSeries(kind: "hr", rows: (0..<12).map {
            SeriesPoint(ts: day.midnight.adding(minutes: 30 * $0)!, value: Double(55 + $0 % 5))
        })
        let plain = try phone.writeBackup(toPath: path(PhoneBackupName(day: day).fileName))
        return (plain, try BackupLock.lockCopy(plain, key: key, sealer: StandInSealer()))
    }

    private func heartRates(_ history: RingHistory) throws -> Int {
        try XCTUnwrap(history.database.connection.scalar("SELECT COUNT(*) FROM samples WHERE kind = 'hr'")?.int)
    }

    func testTheLockedCopyHidesTheDatabase() throws {
        let (plain, locked) = try lockedCopy()
        let bytes = try Data(contentsOf: URL(fileURLWithPath: locked.path))
        XCTAssertTrue(BackupLock.isLocked(bytes))
        XCTAssertNil(bytes.range(of: Data("SQLite format 3".utf8)))
        XCTAssertEqual(locked.bytes, Int64(bytes.count))
        XCTAssertEqual(locked.bytes, plain.bytes + Int64(BackupLockHeader.size) + 16)
        XCTAssertNotEqual(locked.sha256, plain.sha256)
    }

    func testTheZippedCopyIsWhatGetsLocked() throws {
        let (plain, locked) = try lockedCopy()
        let zipped = try Data(contentsOf: URL(fileURLWithPath: plain.path))
        XCTAssertEqual(Array(zipped.prefix(2)), [0x1F, 0x8B])       // gzip first, then the lock
        XCTAssertNotEqual(plain.contentSHA256, plain.sha256)
        XCTAssertEqual(locked.contentSHA256, plain.contentSHA256)   // so an unchanged database is seen as unchanged
    }

    func testRestoreWorksWithTheKey() throws {
        let (_, locked) = try lockedCopy()
        let fresh = try RingHistory(path: path("new-phone.db"))
        let report = try fresh.importPhoneBackup(atPath: locked.path, keys: [otherKey, key], sealer: StandInSealer(), now: now)
        XCTAssertEqual(report.sourceName, "ring-phone-2026-11-18.db.gz.locked")
        XCTAssertEqual(try heartRates(fresh), 12)
    }

    /// The app's own files come back with a locked backup, also when its ring data is already here. A backup imported as
    /// the Mac's brings none.
    func testTheAppsFilesComeBackWithTheBackup() throws {
        let phone = try RingHistory(path: path("ring.db"))
        let day = try XCTUnwrap(RingDay(iso: "2026-11-18"))
        try phone.database.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: day.midnight, value: 55)])
        let files = ["day-tags.json": Data("tags".utf8), "experiments.json": Data("experiments".utf8)]
        let plain = try phone.writeBackup(toPath: path(PhoneBackupName(day: day).fileName), files: files)
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: StandInSealer())
        XCTAssertNil(try Data(contentsOf: URL(fileURLWithPath: locked.path)).range(of: Data("experiments.json".utf8)))
        let fresh = try RingHistory(path: path("new-phone.db"))
        let first = try fresh.importPhoneBackup(atPath: locked.path, keys: [key], sealer: StandInSealer(), now: now)
        XCTAssertEqual(first.files, files)
        XCTAssertFalse(first.alreadyImported)
        let again = try fresh.importPhoneBackup(atPath: locked.path, keys: [key], sealer: StandInSealer(), now: now)
        XCTAssertTrue(again.alreadyImported)
        XCTAssertEqual(again.files, files)
        XCTAssertEqual(try fresh.database.connection.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name = 'app_files'")?.int, 0)
        XCTAssertEqual(try fresh.importMacBackup(atPath: plain.path, now: now).files, [:])
        XCTAssertThrowsError(try fresh.importPhoneBackup(atPath: locked.path, keys: [otherKey], sealer: StandInSealer(), now: now))
    }

    func testALockedZippedBackupFromANewerVersionIsRefusedEvenWhenListed() throws {
        let phone = try RingHistory(path: path("newer.db"))
        let day = try XCTUnwrap(RingDay(iso: "2026-11-18"))
        try phone.database.upsertSeries(kind: "hr", rows: (0..<3).map {
            SeriesPoint(ts: day.midnight.adding(minutes: 30 * $0)!, value: 60)
        })
        // A backup as a newer version would write it: this version won't write one, so its own backup is
        // unzipped, given the next format number and zipped again.
        let current = try phone.writeBackup(toPath: path("current.db.gz"))
        let unzipped = path("unzipped.db")
        try BackupGzip.decompress(from: current.path, to: unzipped)
        try SQLiteConnection(path: unzipped).execute(SQL(trusted: "PRAGMA user_version = \(RingSchema.formatVersion + 1)"))
        let zipped = path("ring-phone-2026-11-18.db.gz")
        try BackupGzip.compress(from: unzipped, to: zipped)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: zipped)[.size] as? NSNumber).int64Value
        let plain = PhoneBackupCopy(path: zipped, bytes: size, sha256: try RingSHA256.hex(fileAtPath: zipped))
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: StandInSealer())
        let fresh = try RingHistory(path: path("fresh-newer.db"))
        // Even with the backup already in the ledger (under the digest the import hashes, the unlocked
        // copy's, and the locked file's too), the format is checked first.
        try fresh.database.connection.executeScript(RingSchema.phoneImportsTable)
        try fresh.database.connection.execute("""
            INSERT INTO phone_imports (sha256, imported_at, kind, source_name, counts) VALUES (?,?,?,?,?)
            """, [.text(locked.sha256), .text("2026-11-18T09:00"), .text("phone-backup"), .text("x"), .text("{}")])
        try fresh.database.connection.execute("""
            INSERT INTO phone_imports (sha256, imported_at, kind, source_name, counts) VALUES (?,?,?,?,?)
            """, [.text(plain.sha256), .text("2026-11-18T09:00"), .text("phone-backup"), .text("x"), .text("{}")])
        XCTAssertThrowsError(try fresh.importPhoneBackup(atPath: locked.path, keys: [key], sealer: StandInSealer(),
                                                         now: now)) {
            XCTAssertEqual($0 as? HistoryImportError,
                           .newerFormat(found: RingSchema.formatVersion + 1, supported: RingSchema.formatVersion))
        }
        XCTAssertEqual(try heartRates(fresh), 0)
    }

    func testRestoreFailsWithoutTheKey() throws {
        let (_, locked) = try lockedCopy()
        let fresh = try RingHistory(path: path("new-phone.db"))
        for keys in [[otherKey], []] {
            XCTAssertThrowsError(try fresh.importPhoneBackup(atPath: locked.path, keys: keys, sealer: StandInSealer(),
                                                             now: now)) {
                XCTAssertEqual($0 as? BackupLockError, .wrongKey)
            }
        }
        XCTAssertEqual(try heartRates(fresh), 0)
    }

    func testADamagedLockedCopyImportsNothing() throws {
        let (_, locked) = try lockedCopy()
        var bytes = try Data(contentsOf: URL(fileURLWithPath: locked.path))
        bytes[bytes.count / 2] ^= 0x40
        try bytes.write(to: URL(fileURLWithPath: locked.path))
        let fresh = try RingHistory(path: path("new-phone.db"))
        XCTAssertThrowsError(try fresh.importPhoneBackup(atPath: locked.path, keys: [key], sealer: StandInSealer(), now: now)) {
            XCTAssertEqual($0 as? BackupLockError, .damaged)
        }
        XCTAssertEqual(try heartRates(fresh), 0)
    }

    func testAPlainCopyFromBeforeLockingStillComesBack() throws {
        let (plain, _) = try lockedCopy()
        let fresh = try RingHistory(path: path("new-phone.db"))
        _ = try fresh.importPhoneBackup(atPath: plain.path, keys: [], sealer: StandInSealer(), now: now)
        XCTAssertEqual(try heartRates(fresh), 12)
    }

    func testNoRestoreFileIsLeftBehind() throws {
        let (_, locked) = try lockedCopy()
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("phone-restore-") })
        _ = try RingHistory(path: path("new-phone.db"))
            .importPhoneBackup(atPath: locked.path, keys: [key], sealer: StandInSealer(), now: now)
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("phone-restore-") })
        XCTAssertEqual(after, before)
    }
}
