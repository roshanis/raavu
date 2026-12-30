import Foundation
import RingDiaryCore
import RingKit
import RingStore
import RingSync
import RingTime
import XCTest
@testable import RaavuEngine
@testable import RaavuEngineJNI

final class BackupAndDeleteBridgeTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("raavu-4b-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        AndroidSyncRuntime.resetForTests()
    }

    override func tearDown() async throws {
        AndroidSyncRuntime.resetForTests()
        await MainActor.run {
            AndroidDeleteAllRuntime.resetForTests()
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    /// Local-directory `AndroidVerifiedReplaceFolderAccess` implementation mirroring
    /// `SafBackupFolderBridge`'s visible set-aside staging, Point B verification, and no-overwrite semantics.
    private final class TestFolderAccess: AndroidVerifiedReplaceFolderAccess {
        let dir: URL
        var forceBadDigestOnNextTemp = false
        var tamperTargetBeforeReplace: String?
        var mutateNextRenameTo: String?
        var replaceRenamedTargetWithForeignFile: (target: String, bytes: Data)?
        var failNextRenameToWithForeignFile: (target: String, bytes: Data)?
        var mutateNextReplaceTarget: String?
        var stopAfterStagingOldCopy = false
        var stopBeforeDeletingSetAsideOldCopy = false
        var blockRollbackWithForeignFileOnNextReplace = false
        private var expectedNewDigest: String?
        private var expectedNewBytes: Int64 = -1
        private var setAsideNames: [String] = []
        private struct FileKey: Equatable {
            let dev: UInt64
            let ino: UInt64
        }
        private var ownedFileKeys: [String: FileKey] = [:]
        private var lastRenamedTargetName: String?
        private var lastRenamedFileKey: FileKey?

        private func fileKey(at u: URL) -> FileKey? {
            var st = stat()
            guard stat(u.path, &st) == 0 else { return nil }
            return FileKey(dev: UInt64(st.st_dev), ino: UInt64(st.st_ino))
        }

        init(_ dir: URL) throws {
            self.dir = dir
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        private func url(_ name: String) -> URL { dir.appendingPathComponent(name, isDirectory: false) }

        func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
            expectedNewDigest = digest
            expectedNewBytes = bytes
            self.setAsideNames = setAsideNames
        }

        func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
            let src = url(name)
            guard FileManager.default.fileExists(atPath: src.path) else {
                throw AndroidBackupFolderError.failed("source_missing")
            }
            let sz = try size(of: name)
            guard sz <= maxBytes else {
                throw AndroidBackupFolderError.failed("too_large")
            }
            let dst = URL(fileURLWithPath: destPath)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: src, to: dst)
        }

        func list() throws -> [ListedBackup] {
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            return names.map { name in
                let path = url(name).path
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue,
                      let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                      let sz = attrs[.size] as? NSNumber else {
                    return ListedBackup(name: name, bytes: nil)
                }
                return ListedBackup(name: name, bytes: sz.int64Value)
            }
        }

        func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead {
            guard listed.contains(PhoneBackupFolder.markerName) else { return .absent }
            guard let data = try? Data(contentsOf: url(PhoneBackupFolder.markerName)) else { return .notDownloaded }
            return .bytes(data)
        }

        func create(_ name: String, contents: Data) throws {
            let target = url(name)
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw AndroidBackupFolderError.failed("exists")
            }
            try contents.write(to: target, options: .withoutOverwriting)
            if let key = fileKey(at: target) { ownedFileKeys[name] = key }
        }

        func copy(localFile path: String, to name: String) throws {
            let target = url(name)
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw AndroidBackupFolderError.failed("exists")
            }
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: target)
            if let key = fileKey(at: target) { ownedFileKeys[name] = key }
        }

        func rename(_ from: String, to: String) throws {
            lastRenamedTargetName = nil
            lastRenamedFileKey = nil
            let src = url(from)
            let dst = url(to)
            if let foreign = failNextRenameToWithForeignFile, foreign.target == to {
                failNextRenameToWithForeignFile = nil
                try foreign.bytes.write(to: dst, options: .atomic)
                throw AndroidBackupFolderError.failed("destination_exists")
            }
            guard !FileManager.default.fileExists(atPath: dst.path) else {
                throw AndroidBackupFolderError.failed("exists")
            }
            let ownedKey = ownedFileKeys[from]
            if let ownedKey, fileKey(at: src) != ownedKey {
                throw AndroidBackupFolderError.failed("source_handle_mismatch")
            }
            try FileManager.default.moveItem(at: src, to: dst)
            ownedFileKeys.removeValue(forKey: from)
            let movedKey = fileKey(at: dst)
            if ownedKey != nil {
                lastRenamedTargetName = to
                lastRenamedFileKey = movedKey ?? ownedKey
            }
            if let mut = mutateNextRenameTo, mut == to {
                mutateNextRenameTo = nil
                var bytes = try Data(contentsOf: dst)
                if !bytes.isEmpty { bytes[bytes.count - 1] ^= 0x5A }
                // Mutate in place (preserving inode/handle) to simulate provider corrupting our renamed file.
                let fh = try FileHandle(forUpdating: dst)
                try fh.truncate(atOffset: 0)
                try fh.write(contentsOf: bytes)
                try fh.close()
            } else if let foreign = replaceRenamedTargetWithForeignFile, foreign.target == to {
                replaceRenamedTargetWithForeignFile = nil
                // Create the foreign file BEFORE removing dst so Linux tmpfs/ext4 cannot reuse dst's inode.
                let foreignTmp = url(".foreign-origin-\(UUID().uuidString)")
                try foreign.bytes.write(to: foreignTmp, options: .withoutOverwriting)
                try FileManager.default.removeItem(at: dst)
                try FileManager.default.moveItem(at: foreignTmp, to: dst)
            }
        }

        func moveOwnRenamedAside(_ name: String) throws {
            guard lastRenamedTargetName == name, let wantKey = lastRenamedFileKey else {
                throw AndroidBackupFolderError.failed("not_own_renamed")
            }
            lastRenamedTargetName = nil
            lastRenamedFileKey = nil
            let target = url(name)
            guard FileManager.default.fileExists(atPath: target.path),
                  fileKey(at: target) == wantKey else {
                throw AndroidBackupFolderError.failed("foreign_file")
            }
            let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            guard let abortedName = (1...99)
                .map({ ".\(name).aborted-\($0).tmp" })
                .first(where: { !existing.contains($0) }) else {
                throw AndroidBackupFolderError.failed("no_aborted_name")
            }
            try FileManager.default.moveItem(at: target, to: url(abortedName))
            ownedFileKeys.removeValue(forKey: name)
        }

        func replace(_ name: String, with from: String, expecting digest: String) throws {
            let dst = url(name)
            let src = url(from)
            if let tamper = tamperTargetBeforeReplace, tamper == name {
                tamperTargetBeforeReplace = nil
                try Data("tampered-in-between".utf8).write(to: dst, options: .atomic)
            }
            guard try PhoneBackupSave.fileDigest(at: dst) == digest else {
                throw PhoneBackupFileChanged()
            }
            if let wantNewDigest = expectedNewDigest, expectedNewBytes > 0 {
                let srcSize = try size(of: from)
                let srcDigest = try PhoneBackupSave.fileDigest(at: src)
                guard srcSize == expectedNewBytes, srcDigest == wantNewDigest else {
                    throw AndroidBackupFolderError.failed("new_file_mismatch")
                }
            }
            let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            guard let setAsideName = setAsideNames.first(where: { !existing.contains($0) && !existing.contains(".\($0).icloud") }) else {
                throw AndroidBackupFolderError.failed("no_set_aside_name")
            }
            let setAsideURL = url(setAsideName)
            try FileManager.default.moveItem(at: dst, to: setAsideURL)
            if stopAfterStagingOldCopy {
                stopAfterStagingOldCopy = false
                // Simulate app stopping right after moving old copy to its visible set-aside name.
                throw AndroidBackupFolderError.failed("kept_as:\(setAsideName)")
            }
            if blockRollbackWithForeignFileOnNextReplace {
                blockRollbackWithForeignFileOnNextReplace = false
                try Data("foreign-file-appeared".utf8).write(to: dst, options: .atomic)
                // Foreign file blocks swap AND rollback -> leave old copy visibly at setAsideName.
                throw AndroidBackupFolderError.failed("kept_as:\(setAsideName)")
            }
            do {
                try FileManager.default.moveItem(at: src, to: dst)
                if let mut = mutateNextReplaceTarget, mut == name {
                    mutateNextReplaceTarget = nil
                    var bytes = try Data(contentsOf: dst)
                    if !bytes.isEmpty { bytes[bytes.count - 1] ^= 0x3C }
                    try bytes.write(to: dst, options: .atomic)
                }
                if let wantNewDigest = expectedNewDigest, expectedNewBytes > 0 {
                    let liveSize = try size(of: name)
                    let liveDigest = try PhoneBackupSave.fileDigest(at: dst)
                    guard liveSize == expectedNewBytes, liveDigest == wantNewDigest else {
                        try? FileManager.default.removeItem(at: dst)
                        try? FileManager.default.moveItem(at: setAsideURL, to: dst)
                        throw AndroidBackupFolderError.failed("final_verify_failed")
                    }
                }
            } catch {
                if !FileManager.default.fileExists(atPath: dst.path),
                   FileManager.default.fileExists(atPath: setAsideURL.path) {
                    try? FileManager.default.moveItem(at: setAsideURL, to: dst)
                }
                throw error
            }
            if stopBeforeDeletingSetAsideOldCopy {
                stopBeforeDeletingSetAsideOldCopy = false
                // Simulate app stopping after verifying new copy at targetName, before deleting set-aside old copy.
                throw AndroidBackupFolderError.failed("simulated_stop_before_delete")
            }
            if (try? PhoneBackupSave.fileDigest(at: setAsideURL)) == digest {
                try? FileManager.default.removeItem(at: setAsideURL)
            }
        }

        func size(of name: String) throws -> Int64 {
            let attrs = try FileManager.default.attributesOfItem(atPath: url(name).path)
            guard let sz = attrs[.size] as? NSNumber else { throw AndroidBackupFolderError.failed("size") }
            return sz.int64Value
        }

        func digest(of name: String) throws -> String {
            if forceBadDigestOnNextTemp && name.hasSuffix(".tmp") {
                forceBadDigestOnNextTemp = false
                return String(repeating: "0", count: 64)
            }
            return try PhoneBackupSave.fileDigest(at: url(name))
        }
    }

    private func makeTestSealer() -> any BackupSealer {
        #if canImport(CryptoKit)
        return AESGCMBackupSealer()
        #else
        // Authenticated reversible test sealer for Linux/Android swift-test hosts (real Android
        // builds use JCA AES-256-GCM via BackupCrypto.kt, verified against NIST vectors).
        return CallbackBackupSealer(
            seal: { plain, key, aad in
                var nonce = [UInt8](repeating: 0, count: 12)
                for i in 0..<12 { nonce[i] = UInt8.random(in: 0...255) }
                let k = [UInt8](key)
                let p = [UInt8](plain)
                var cipher = [UInt8](repeating: 0, count: p.count)
                for i in 0..<p.count {
                    cipher[i] = p[i] ^ k[i % k.count] ^ nonce[i % 12]
                }
                let tag = Self.simpleMac(key: key, aad: aad, nonce: Data(nonce), cipher: Data(cipher))
                return Data(nonce) + Data(cipher) + tag
            },
            open: { sealed, key, aad in
                guard sealed.count >= 28 else { throw BackupLockError.damaged }
                let nonce = sealed.prefix(12)
                let tag = sealed.suffix(16)
                let cipher = sealed.dropFirst(12).dropLast(16)
                let expected = Self.simpleMac(key: key, aad: aad, nonce: Data(nonce), cipher: Data(cipher))
                guard expected == Data(tag) else { throw BackupLockError.damaged }
                let k = [UInt8](key)
                let n = [UInt8](nonce)
                let c = [UInt8](cipher)
                var plain = [UInt8](repeating: 0, count: c.count)
                for i in 0..<c.count {
                    plain[i] = c[i] ^ k[i % k.count] ^ n[i % 12]
                }
                return Data(plain)
            }
        )
        #endif
    }

    private static func simpleMac(key: Data, aad: Data, nonce: Data, cipher: Data) -> Data {
        var acc = [UInt8](repeating: 0x5A, count: 16)
        for (idx, b) in (key + aad + nonce + cipher).enumerated() {
            acc[idx % 16] = acc[idx % 16] &+ b &+ UInt8(idx & 0xFF)
            acc[(idx + 5) % 16] ^= b
        }
        return Data(acc)
    }

    private final class DummyRadio: AndroidRadioTransport {
        func queryState() -> RadioStateSnapshot {
            RadioStateSnapshot(
                bluetoothSupported: true, bluetoothOn: true,
                scanPermissionGranted: true, connectPermissionGranted: true,
                phoneBindingTag: "test-binding-4b", phoneIdentityError: nil, heldDevices: []
            )
        }
        func startScan(scanID: Int64) -> String? { nil }
        func stopScan(scanID: Int64) {}
        func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? { nil }
        func discover(connGen: Int64, timeoutMs: Int64) -> String? { nil }
        func write(connGen: Int64, opID: Int64, characteristicUUID: String, writeKind: WriteKind, bytes: [UInt8], timeoutMs: Int64) -> String? { nil }
        func disconnect(connGen: Int64) {}
    }

    private func seedDB(at path: String, throughDay: String = "2026-11-16") throws {
        #if DEBUG
        let url = URL(fileURLWithPath: path)
        if url.lastPathComponent.hasPrefix("sample-") && url.lastPathComponent.hasSuffix(".db") {
            let res = SampleDatabase.seed(atPath: path, throughDay: throughDay)
            XCTAssertTrue(res.ok, "Failed to seed sample DB: \(String(describing: res.error))")
        } else {
            let tmpSample = url.deletingLastPathComponent()
                .appendingPathComponent("sample-seed-\(UUID().uuidString).db")
            defer {
                for suffix in ["", "-wal", "-shm", "-journal"] {
                    try? FileManager.default.removeItem(atPath: tmpSample.path + suffix)
                }
            }
            let res = SampleDatabase.seed(atPath: tmpSample.path, throughDay: throughDay)
            XCTAssertTrue(res.ok, "Failed to seed sample DB: \(String(describing: res.error))")
            try FileManager.default.moveItem(at: tmpSample, to: url)
        }
        #else
        let db = try RingDatabase(path: path)
        let ts = WallMinute(iso: "\(throughDay)T08:00")!
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: ts, value: 62)])
        #endif
    }

    private func fixedDate(_ iso: String) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)!
    }

    // MARK: - 1. Folder selection rules

    func testCheckBackupFolderAcceptsEmptyRefusesMacAndOtherOwnerAndKeepsTodayTaken() throws {
        let storage = tempDir.appendingPathComponent("storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath)

        // Mac folder (today.json) -> refused, folder NOT kept.
        let macFolder = try TestFolderAccess(tempDir.appendingPathComponent("mac-folder", isDirectory: true))
        try macFolder.create("today.json", contents: Data("{}".utf8))
        let macRes = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/mac", folderName: "MacBackups",
            timeZoneID: "America/Chicago", now: fixedDate("2026-11-16T15:00:00Z"),
            folderAccess: macFolder
        )
        XCTAssertEqual(macRes.data?.accepted, false)
        XCTAssertEqual(macRes.data?.problemCode, "mac_folder")
        XCTAssertFalse(AndroidBackupStore.read(storageDir: storage.path).hasFolder)

        // Other owner's folder -> refused, folder NOT kept.
        let otherFolder = try TestFolderAccess(tempDir.appendingPathComponent("other-folder", isDirectory: true))
        try otherFolder.create(
            PhoneBackupFolder.markerName,
            contents: PhoneBackupFolder.markerData(owner: "different-install", folder: "f1")
        )
        let otherRes = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/other", folderName: "OtherBackups",
            timeZoneID: "America/Chicago", now: fixedDate("2026-11-16T15:00:00Z"),
            folderAccess: otherFolder
        )
        XCTAssertEqual(otherRes.data?.accepted, false)
        XCTAssertEqual(otherRes.data?.problemCode, "other_owner")
        XCTAssertFalse(AndroidBackupStore.read(storageDir: storage.path).hasFolder)

        // Empty folder -> accepted and persisted.
        let cleanFolder = try TestFolderAccess(tempDir.appendingPathComponent("clean-folder", isDirectory: true))
        let okRes = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/clean", folderName: "Raavu Backups",
            timeZoneID: "America/Chicago", now: fixedDate("2026-11-16T15:00:00Z"),
            folderAccess: cleanFolder
        )
        XCTAssertEqual(okRes.data?.accepted, true)
        XCTAssertEqual(okRes.data?.readyForBackup, true)
        XCTAssertEqual(okRes.data?.hasRingData, true)
        XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).folderName, "Raavu Backups")

        // Stop backups forgets folder URI/name while preserving owner.
        let ownerBefore = AndroidBackupStore.read(storageDir: storage.path).owner
        let stopped = AndroidBackupRuntime.stopBackups(storageDir: storage.path)
        XCTAssertEqual(stopped.data?.stopped, true)
        XCTAssertFalse(AndroidBackupStore.read(storageDir: storage.path).hasFolder)
        XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).owner, ownerBefore)
    }

    // MARK: - 2. Password-locked backup (key kind 2), D3 read-back, unchanged skip & set-aside

    func testRunBackupWritesKeyKind2VerifiesD3SkipsUnchangedAndSetsAsideTamperedOwnCopy() throws {
        let storage = tempDir.appendingPathComponent("backup-run", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath)

        let folder = try TestFolderAccess(tempDir.appendingPathComponent("folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data((0..<32).map { UInt8(($0 * 7 + 13) & 0xFF) })
        let salt = Data((0..<16).map { UInt8(($0 * 11 + 3) & 0xFF) })
        let now = fixedDate("2026-11-16T15:30:00Z")

        let sel = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/folder", folderName: "Raavu Backups",
            timeZoneID: "America/Chicago", now: now, folderAccess: folder
        )
        XCTAssertEqual(sel.data?.accepted, true)

        // D3: Corrupt read-back digest on temp file must fail cleanly without creating today's file.
        folder.forceBadDigestOnNextTemp = true
        let failedD3 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: false, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(failedD3.data?.saved, false)
        XCTAssertEqual(failedD3.data?.problemCode, "not_saved")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path))

        // Real backup succeeds, writes key kind 2 header with salt & rounds, and cleans temp dir (D5).
        let run1 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(run1.data?.saved, true)
        XCTAssertEqual(run1.data?.skippedUnchanged, false)
        XCTAssertEqual(run1.data?.lastBackupText, "Today 09:30")

        let backupFileURL = folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz")
        let lockedBytes = try Data(contentsOf: backupFileURL)
        let header = try BackupLockHeader.read(lockedBytes)
        XCTAssertEqual(header.kind, .password)
        XCTAssertEqual(header.salt, salt)
        XCTAssertEqual(header.rounds, 600_000)
        XCTAssertEqual(header.keyID, BackupLock.keyID(key))

        // Second run with unchanged DB skips writing a duplicate copy.
        let run2 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now.addingTimeInterval(60),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(run2.data?.saved, true)
        XCTAssertEqual(run2.data?.skippedUnchanged, true)

        // Add one reading to DB, then tamper the existing file right during replace -> must set aside!
        let db = try RingDatabase(path: dbPath)
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:05")!, value: 74)])
        folder.tamperTargetBeforeReplace = "ring-phone-2026-11-16.db.gz"
        let run3 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now.addingTimeInterval(120),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(run3.data?.saved, true)
        XCTAssertEqual(run3.data?.setAsideName, "ring-phone-2026-11-16.set-aside-1.db.gz")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent("ring-phone-2026-11-16.set-aside-1.db.gz").path))
    }

    // MARK: - 3. Inspect & Restore (wrong password, damaged, iPhone kind 1, newer version, rounds cap, new phone)

    func testInspectAndRestoreHandlesEveryErrorCaseAndNewPhoneHasNoRing() throws {
        let srcDir = tempDir.appendingPathComponent("src-phone", isDirectory: true)
        let dstDir = tempDir.appendingPathComponent("new-phone", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        let srcDB = srcDir.appendingPathComponent("ring.db").path
        let dstDB = dstDir.appendingPathComponent("ring.db").path
        try seedDB(at: srcDB)

        let folder = try TestFolderAccess(tempDir.appendingPathComponent("shared-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data((0..<32).map { UInt8(($0 * 5 + 19) & 0xFF) })
        let wrongKey = Data((0..<32).map { UInt8(($0 * 5 + 20) & 0xFF) })
        let salt = Data((0..<16).map { UInt8(($0 * 3 + 9) & 0xFF) })
        let now = fixedDate("2026-11-16T16:00:00Z")

        _ = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: srcDir.path, dbPath: srcDB,
            folderUri: "content://test/shared", folderName: "Backups",
            timeZoneID: "America/Chicago", now: now, folderAccess: folder
        )
        let backed = AndroidBackupRuntime.runBackup(
            storageDir: srcDir.path, dbPath: srcDB,
            timeZoneID: "America/Chicago", use24HourClock: false, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(backed.data?.saved, true)
        let backupPath = folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path

        // Inspect valid password backup.
        let inspected = AndroidBackupRuntime.inspectBackupFile(atPath: backupPath)
        XCTAssertEqual(inspected.data?.status, "password_locked")
        XCTAssertEqual(inspected.data?.rounds, 600_000)
        XCTAssertEqual(inspected.data?.saltBase64, salt.base64EncodedString())

        // Wrong password -> wrongPassword == true, destination DB untouched.
        let wrongRes = AndroidBackupRuntime.restoreBackup(
            storageDir: dstDir.path, dbPath: dstDB, sourcePath: backupPath,
            timeZoneID: "America/Chicago", keyBytes: wrongKey, now: now, sealer: sealer
        )
        XCTAssertEqual(wrongRes.data?.restored, false)
        XCTAssertEqual(wrongRes.data?.wrongPassword, true)
        XCTAssertEqual(wrongRes.data?.errorCode, "wrong_password")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dstDB))

        // Tampered ciphertext with right password -> damaged, destination DB untouched.
        let tamperedPath = tempDir.appendingPathComponent("tampered.db.gz").path
        var tampered = try Data(contentsOf: URL(fileURLWithPath: backupPath))
        tampered[tampered.count - 1] ^= 0xFF
        try tampered.write(to: URL(fileURLWithPath: tamperedPath))
        let damagedRes = AndroidBackupRuntime.restoreBackup(
            storageDir: dstDir.path, dbPath: dstDB, sourcePath: tamperedPath,
            timeZoneID: "America/Chicago", keyBytes: key, now: now, sealer: sealer
        )
        XCTAssertEqual(damagedRes.data?.restored, false)
        XCTAssertEqual(damagedRes.data?.errorCode, "damaged")
        XCTAssertEqual(damagedRes.data?.title, AndroidWording.restoreDamaged)

        // iPhone key-kind-1 backup -> explicit iPhone message.
        let iphonePath = tempDir.appendingPathComponent("iphone-kind1.db.gz").path
        let iphoneLocked = try BackupLock.lock(Data("payload".utf8), key: key, kind: .appKey, sealer: sealer)
        try iphoneLocked.write(to: URL(fileURLWithPath: iphonePath))
        let iphoneInspect = AndroidBackupRuntime.inspectBackupFile(atPath: iphonePath)
        XCTAssertEqual(iphoneInspect.data?.status, "iphone_key_locked")
        XCTAssertEqual(iphoneInspect.data?.message, AndroidWording.restoreIPhoneKeyLocked)

        // Newer version header -> newer_version.
        let newerPath = tempDir.appendingPathComponent("newer.db.gz").path
        var newerBytes = iphoneLocked
        newerBytes[4] = 99
        try newerBytes.write(to: URL(fileURLWithPath: newerPath))
        XCTAssertEqual(AndroidBackupRuntime.inspectBackupFile(atPath: newerPath).data?.status, "newer_version")

        // Out-of-bounds rounds (0 and 5_000_001) -> rejected immediately as damaged!
        for badRounds: UInt32 in [0, 5_000_001] {
            let badPath = tempDir.appendingPathComponent("bad-rounds-\(badRounds).db.gz").path
            let badHeader = BackupLockHeader(kind: .password, keyID: BackupLock.keyID(key), salt: salt, rounds: badRounds).bytes
            try (badHeader + Data(repeating: 1, count: 40)).write(to: URL(fileURLWithPath: badPath))
            XCTAssertEqual(AndroidBackupRuntime.inspectBackupFile(atPath: badPath).data?.status, "damaged")
        }

        // Non-backup plain text file -> not_a_backup.
        let textPath = tempDir.appendingPathComponent("notes.txt").path
        try Data("hello world".utf8).write(to: URL(fileURLWithPath: textPath))
        let notBackup = AndroidBackupRuntime.restoreBackup(
            storageDir: dstDir.path, dbPath: dstDB, sourcePath: textPath,
            timeZoneID: "America/Chicago", keyBytes: nil, now: now, sealer: nil
        )
        XCTAssertEqual(notBackup.data?.restored, false)
        XCTAssertEqual(notBackup.data?.errorCode, "not_a_backup")
        XCTAssertEqual(notBackup.data?.title, AndroidWording.restoreNotABackup)

        // Valid restore onto a fresh new-phone controller -> adds readings, hasData == true, hasRing == false!
        let tz = TimeZone(identifier: "America/Chicago")!
        let dstController = try AndroidSyncController(
            storageDir: dstDir.path, dbPath: dstDB, timeZone: tz, radio: DummyRadio()
        )
        XCTAssertFalse(dstController.statusSnapshot().hasData)
        XCTAssertFalse(dstController.statusSnapshot().hasRing)

        let okRestore = AndroidBackupRuntime.restoreBackup(
            storageDir: dstDir.path, dbPath: dstDB, sourcePath: backupPath,
            timeZoneID: "America/Chicago", keyBytes: key, now: now, sealer: sealer,
            liveController: dstController
        )
        XCTAssertEqual(okRestore.data?.restored, true)
        XCTAssertEqual(okRestore.data?.alreadyImported, false)
        XCTAssertGreaterThan(okRestore.data?.rowsAdded ?? 0, 0)
        XCTAssertTrue(dstController.statusSnapshot().hasData)
        XCTAssertFalse(dstController.statusSnapshot().hasRing, "Restoring a backup must NOT restore a saved ring")

        // Second restore of same file -> alreadyImported == true, nothing added.
        let secondRestore = AndroidBackupRuntime.restoreBackup(
            storageDir: dstDir.path, dbPath: dstDB, sourcePath: backupPath,
            timeZoneID: "America/Chicago", keyBytes: key, now: now, sealer: sealer,
            liveController: dstController
        )
        XCTAssertEqual(secondRestore.data?.restored, true)
        XCTAssertEqual(secondRestore.data?.alreadyImported, true)
        XCTAssertEqual(secondRestore.data?.title, "That backup is already here. Nothing new to add.")
    }

    // MARK: - 4. Delete all my data (D8) with shared DeleteAllFlow, DataGate & step-by-step restarts

    @MainActor
    func testDeleteAllFlowHonorsConfirmationFailureRestartAndPreservesBackupFiles() async throws {
        let storage = tempDir.appendingPathComponent("delete-phone", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath)
        _ = try AndroidSettingsStore.update(storageDir: storage.path) { $0.privacyMode = true }
        let backupFolder = try TestFolderAccess(tempDir.appendingPathComponent("external-backups", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data((0..<32).map { UInt8(($0 * 9 + 1) & 0xFF) })
        let salt = Data((0..<16).map { UInt8(($0 * 4 + 2) & 0xFF) })
        _ = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/ext", folderName: "ExtBackups",
            timeZoneID: "America/Chicago", now: fixedDate("2026-11-16T15:00:00Z"),
            folderAccess: backupFolder
        )
        let savedBackup = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: false, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: fixedDate("2026-11-16T15:00:00Z"),
            folderAccess: backupFolder, sealer: sealer
        )
        XCTAssertEqual(savedBackup.data?.saved, true)
        try Data("{\"schema\":1}".utf8).write(to: storage.appendingPathComponent("raavu-backup-key.json"))
        try Data("{\"schema\":1}".utf8).write(to: storage.appendingPathComponent(SleepTimes.fileName))
        try Data("{\"schema\":1}".utf8).write(to: storage.appendingPathComponent("score-revisions.json"))
        let leftoverTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("phone-backup-delete-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: leftoverTemp, withIntermediateDirectories: true)

        // Configure live sync controller so `closeData()` closes active SQLite handles cleanly.
        _ = AndroidSyncRuntime.configure(
            storageDir: storage.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            radio: DummyRadio(), onStateChanged: nil
        )

        // 1. Cancelled screen lock deletes nothing.
        let cancelled = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path, dbPath: dbPath, action: "start",
            callbacks: DeleteAllPlatformCallbacks(confirmDeviceLockOutcome: { .cancelled }, erasePlatformData: { true })
        )
        XCTAssertEqual(cancelled.data?.state, "none")
        XCTAssertEqual(cancelled.data?.message, AndroidWording.deleteAllNotConfirmed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbPath))

        // 1b. Unavailable screen-lock prompt deletes nothing and reports a distinct message from cancel.
        let unavailable = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path, dbPath: dbPath, action: "start",
            callbacks: DeleteAllPlatformCallbacks(confirmDeviceLockOutcome: { .unavailable }, erasePlatformData: { true })
        )
        XCTAssertEqual(unavailable.data?.state, "none")
        XCTAssertEqual(unavailable.data?.message, AndroidWording.deleteAllPromptUnavailable)
        XCTAssertNotEqual(unavailable.data?.message, AndroidWording.deleteAllNotConfirmed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbPath))

        // 2. Confirmed, but platform keystore deletion fails -> `.failed`, mark stays on disk!
        let failed = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path, dbPath: dbPath, action: "start",
            callbacks: DeleteAllPlatformCallbacks(confirmDeviceLock: { true }, erasePlatformData: { false })
        )
        XCTAssertEqual(failed.data?.state, "failed")
        XCTAssertEqual(failed.data?.hidesApp, true)
        XCTAssertEqual(DeleteAllMark(DeleteAllMark.eraseName, in: storage).presence, .present)
        // DataGate must block opening DB or saving settings while mark is active.
        XCTAssertThrowsError(try AndroidSettingsStore.update(storageDir: storage.path) { $0.compactDashboard = true })
        XCTAssertEqual(TodayPageBuilder.build(
            storageDir: storage.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: 1_794_841_200, momentNowUnixSeconds: 1_794_841_200,
            use24HourClock: false, useImperialUnits: false, alwaysOpen: false
        ).error?.code, "deleting")

        // 3. Retry succeeds in same process -> transitions to `close_raavu` (mark stays until restart!).
        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            var value = false
            func set() { lock.withLock { value = true } }
            func get() -> Bool { lock.withLock { value } }
        }
        let platformErased = FlagBox()
        let closed = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path, dbPath: dbPath, action: "retry",
            callbacks: DeleteAllPlatformCallbacks(confirmDeviceLock: { true }, erasePlatformData: {
                platformErased.set()
                return true
            })
        )
        XCTAssertTrue(platformErased.get())
        XCTAssertEqual(closed.data?.state, "close_raavu")
        XCTAssertEqual(closed.data?.hidesApp, true)
        XCTAssertEqual(DeleteAllMark(DeleteAllMark.eraseName, in: storage).presence, .present)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.appendingPathComponent("raavu-settings.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.appendingPathComponent("raavu-privacy-on").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.appendingPathComponent("raavu-backups.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.appendingPathComponent("raavu-backup-key.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.appendingPathComponent(SleepTimes.fileName).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.appendingPathComponent("score-revisions.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftoverTemp.path))

        // 4. Simulate fresh process restart: `statusAsync` and synchronous `statusJSON` see mark -> `finishing`, block data!
        AndroidDeleteAllRuntime.resetForTests()
        let onRestartJSON = AndroidDeleteAllRuntime.statusJSON(storageDir: storage.path, dbPath: dbPath)
        let onRestartDecoded = try JSONDecoder().decode(
            EngineEnvelope<DeleteAllStatusPayload>.self,
            from: Data(onRestartJSON.utf8)
        )
        XCTAssertEqual(onRestartDecoded.data?.state, "finishing")
        let onRestart = AndroidDeleteAllRuntime.statusAsync(storageDir: storage.path, dbPath: dbPath)
        XCTAssertEqual(onRestart.data?.state, "finishing")
        XCTAssertEqual(onRestart.data?.hidesApp, true)
        XCTAssertThrowsError(try AndroidRingStore(dbPath: dbPath))

        // 5. Restarted process runs `retry` -> clears mark and resumes cleanly (`state == "none"`).
        let finished = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path, dbPath: dbPath, action: "retry",
            callbacks: DeleteAllPlatformCallbacks(confirmDeviceLock: { false }, erasePlatformData: { true })
        )
        XCTAssertEqual(finished.data?.state, "none")
        XCTAssertEqual(finished.data?.blocksWork, false)
        XCTAssertEqual(DeleteAllMark(DeleteAllMark.eraseName, in: storage).presence, .absent)

        // 6. Backup files in the user's chosen folder are untouched and STILL restore with the password!
        let backupFile = backupFolder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupFile))
        let restoredAfterDelete = AndroidBackupRuntime.restoreBackup(
            storageDir: storage.path, dbPath: dbPath, sourcePath: backupFile,
            timeZoneID: "America/Chicago", keyBytes: key, now: fixedDate("2026-11-16T18:00:00Z"),
            sealer: sealer
        )
        XCTAssertEqual(restoredAfterDelete.data?.restored, true)
        XCTAssertGreaterThan(restoredAfterDelete.data?.rowsAdded ?? 0, 0)
    }

    // MARK: - 5. Wording & JNI exception safety for Part 4b

    func testPart4bPayloadsContainZeroForbiddenAppleOrLeftOutWording() throws {
        let storage = tempDir.appendingPathComponent("wording-4b", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let settingsJSON = AndroidSyncRuntime.settingsSnapshotJSON(
            storageDir: storage.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, localeID: "en-US",
            timeZoneID: "America/Chicago"
        )
        let forbidden = [
            "iPhone", "iOS", "iCloud", "Face ID", "Touch ID", "Files app", "Control Center",
            "Apple Health", "Apple Watch", "TestFlight", "widget", "tags", "check-ins",
            "dreams", "experiments", "starling", "butterfl", "sparkle",
        ]
        for word in forbidden {
            XCTAssertFalse(settingsJSON.localizedCaseInsensitiveContains(word), "Settings snapshot leaked '\(word)'")
        }
        // Check all backup problem texts and delete-all payloads too.
        for p in PhoneBackupWording.Problem.allCases {
            let line = AndroidWording.backupProblem(p)
            for word in ["iPhone", "iOS", "iCloud", "Face ID", "Touch ID", "Files app", "Control Center", "Apple Health"] {
                XCTAssertFalse(line.localizedCaseInsensitiveContains(word), "Backup problem \(p) leaked '\(word)'")
            }
        }
        for state in [
            DeleteAllState.none, .unknown, .working, .finishing, .erasing, .closeRaavu,
            .failed([.ringData, .temporaryCopies, .settings, .mark]),
        ] {
            let payload = AndroidDeleteAllRuntime.payload(for: state, message: DeleteAllWording.couldNotStart)
            let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
            for word in ["iPhone", "iOS", "iCloud", "Face ID", "Touch ID", "Files app", "Control Center", "Apple Health"] {
                XCTAssertFalse(json.localizedCaseInsensitiveContains(word), "DeleteAll state \(state) leaked '\(word)'")
            }
        }
        // Feature tour page 4 now includes shared "backups".
        XCTAssertTrue(AndroidFeatureTour.all.contains { $0.id == "backups" })
    }

    func testPart4bJNIHandlersShortCircuitOnPendingException() {
        var dispatchCalled = false
        let throwingEnv = JNIBridgeEnv(
            exceptionCheck: { true },
            getStringLength: { _ in 0 },
            getStringChars: { _ in nil },
            releaseStringChars: { _, _ in },
            newString: { _, _ in nil }
        )
        XCTAssertNil(JNIBridgeCore.handleStopBackups(env: throwingEnv, storageDir: nil, dispatch: { _ in dispatchCalled = true; return "{}" }))
        XCTAssertNil(JNIBridgeCore.handleInspectBackupFile(env: throwingEnv, path: nil, dispatch: { _ in dispatchCalled = true; return "{}" }))
        XCTAssertNil(JNIBridgeCore.handleDeleteAllStatus(env: throwingEnv, storageDir: nil, dbPath: nil, dispatch: { _, _, _ in dispatchCalled = true; return "{}" }))
        XCTAssertFalse(dispatchCalled)
    }

    func testAddOnlyRestorePreservesPreExistingRowsAndEraseStepsFireInOrder() async throws {
        // D2 add-only restore: destination DB has an extra day that must remain intact after restore.
        let srcDir = tempDir.appendingPathComponent("add-only-src", isDirectory: true)
        let dstDir = tempDir.appendingPathComponent("add-only-dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        let srcDB = srcDir.appendingPathComponent("ring.db").path
        let dstDB = dstDir.appendingPathComponent("ring.db").path
        try seedDB(at: srcDB, throughDay: "2026-11-16")

        let existingDB = try RingDatabase(path: dstDB)
        let extraTS = WallMinute(iso: "2026-11-18T09:15")!
        try existingDB.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: extraTS, value: 88)])

        let folder = try TestFolderAccess(tempDir.appendingPathComponent("add-only-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data((0..<32).map { UInt8(($0 + 42) & 0xFF) })
        let salt = Data((0..<16).map { UInt8(($0 + 7) & 0xFF) })
        let now = fixedDate("2026-11-16T15:00:00Z")
        _ = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: srcDir.path, dbPath: srcDB, folderUri: "content://test/add", folderName: "Add",
            timeZoneID: "America/Chicago", now: now, folderAccess: folder
        )
        let backed = AndroidBackupRuntime.runBackup(
            storageDir: srcDir.path, dbPath: srcDB, timeZoneID: "America/Chicago",
            use24HourClock: false, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(backed.data?.saved, true)
        let backupFile = folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path

        let restored = AndroidBackupRuntime.restoreBackup(
            storageDir: dstDir.path, dbPath: dstDB, sourcePath: backupFile,
            timeZoneID: "America/Chicago", keyBytes: key, now: now, sealer: sealer
        )
        XCTAssertEqual(restored.data?.restored, true)
        let kept = try existingDB.series(kind: "hr", start: WallMinute(iso: "2026-11-18T09:00")!, end: WallMinute(iso: "2026-11-18T10:00")!)
        XCTAssertEqual(kept.first?.value, 88, "Pre-existing rows must never be deleted or overwritten by Restore")

        // Verify all 4 Delete All erase step hooks fire in strict order.
        #if DEBUG
        final class StepsBox: @unchecked Sendable {
            private let lock = NSLock()
            var steps: [String] = []
            func append(_ s: String) { lock.withLock { steps.append(s) } }
            func all() -> [String] { lock.withLock { steps } }
        }
        let box = StepsBox()
        AndroidDeleteAllRuntime.debugOnEraseStep = { box.append($0) }
        defer { AndroidDeleteAllRuntime.debugOnEraseStep = nil }
        let res = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: dstDir.path, dbPath: dstDB, action: "start",
            callbacks: DeleteAllPlatformCallbacks(confirmDeviceLock: { true }, erasePlatformData: { true })
        )
        XCTAssertEqual(res.data?.state, "close_raavu")
        XCTAssertEqual(box.all(), ["mark_set", "ring_data_deleted", "settings_deleted", "platform_deleted"])
        #endif
    }

    // MARK: - 7. Point 5: Damaged and newer-version raavu-backups.json are never silently reset or overwritten

    func testDamagedAndNewerBackupConfigFileSurfacesProblemWithoutOverwritingOrInventingOwner() throws {
        let storage = tempDir.appendingPathComponent("cfg-problem", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("cfg-problem-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x33, count: 32)
        let salt = Data(repeating: 0x44, count: 16)
        let now = fixedDate("2026-11-16T15:00:00Z")
        let cfgURL = AndroidBackupStore.fileURL(in: storage.path)

        // 1. Newer schema version (schema 99): never overwritten, surfaces problem everywhere.
        let newerBytes = Data(#"{"kind":"raavu-android-backups","schema":99,"owner":"future-owner","folderUri":"content://future"}"#.utf8)
        try newerBytes.write(to: cfgURL)
        XCTAssertEqual(AndroidBackupStore.readState(storageDir: storage.path), .newerVersion)
        XCTAssertThrowsError(try AndroidBackupStore.update(storageDir: storage.path) { $0.folderName = "Nope" }) { err in
            XCTAssertEqual(err as? AndroidBackupConfigError, .newerVersion)
        }
        let newerSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: storage.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false
        ).data)
        XCTAssertEqual(newerSnap.backups.configProblemCode, "config_newer_version")
        XCTAssertEqual(newerSnap.backups.configProblemMessage, AndroidWording.backupConfigNewerVersion)
        XCTAssertFalse(newerSnap.backups.hasFolder)
        XCTAssertFalse(newerSnap.backups.canBackUp)

        let checkNewer = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath, folderUri: "content://test/new", folderName: "New",
            timeZoneID: "America/Chicago", now: now, folderAccess: folder
        )
        XCTAssertEqual(checkNewer.data?.accepted, false)
        XCTAssertEqual(checkNewer.data?.problemCode, "config_newer_version")
        let runNewer = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            use24HourClock: false, localeID: "en-US", keyBytes: key, saltBytes: salt, rounds: 600_000,
            now: now, folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runNewer.data?.saved, false)
        XCTAssertEqual(runNewer.data?.problemCode, "config_newer_version")
        let stopNewer = AndroidBackupRuntime.stopBackups(storageDir: storage.path)
        XCTAssertEqual(stopNewer.data?.stopped, false)
        XCTAssertEqual(stopNewer.data?.message, AndroidWording.backupConfigNewerVersion)
        XCTAssertEqual(try Data(contentsOf: cfgURL), newerBytes, "Newer raavu-backups.json must NEVER be overwritten")

        // 2. Damaged JSON: never silently treated as "no backups yet" with a new owner!
        let damagedBytes = Data("{not valid json".utf8)
        try damagedBytes.write(to: cfgURL)
        XCTAssertEqual(AndroidBackupStore.readState(storageDir: storage.path), .damaged)
        XCTAssertThrowsError(try AndroidBackupStore.update(storageDir: storage.path) { $0.folderName = "Nope" }) { err in
            XCTAssertEqual(err as? AndroidBackupConfigError, .damaged)
        }
        let damagedSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: storage.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false
        ).data)
        XCTAssertEqual(damagedSnap.backups.configProblemCode, "config_damaged")
        XCTAssertEqual(damagedSnap.backups.configProblemMessage, AndroidWording.backupConfigUnreadable)
        XCTAssertFalse(damagedSnap.backups.hasFolder)
        let runDamaged = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            use24HourClock: false, localeID: "en-US", keyBytes: key, saltBytes: salt, rounds: 600_000,
            now: now, folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runDamaged.data?.saved, false)
        XCTAssertEqual(runDamaged.data?.problemCode, "config_damaged")
        XCTAssertEqual(try Data(contentsOf: cfgURL), damagedBytes, "Damaged raavu-backups.json must not be silently replaced")

        // 3. Unreadable (directory in place of file).
        try FileManager.default.removeItem(at: cfgURL)
        try FileManager.default.createDirectory(at: cfgURL, withIntermediateDirectories: true)
        XCTAssertEqual(AndroidBackupStore.readState(storageDir: storage.path), .unreadable)
        let unreadableSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: storage.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false
        ).data)
        XCTAssertEqual(unreadableSnap.backups.configProblemCode, "config_unreadable")
        XCTAssertEqual(unreadableSnap.backups.configProblemMessage, AndroidWording.backupConfigUnreadable)
    }

    // MARK: - 8. Point 7: Out-of-space & disk errors during locking are never reported as key problems

    func testRunBackupDistinguishesOutOfSpaceAndDiskErrorsFromKeyProblems() throws {
        let storage = tempDir.appendingPathComponent("disk-errors", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("disk-errors-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x55, count: 32)
        let salt = Data(repeating: 0x66, count: 16)
        let now = fixedDate("2026-11-16T15:00:00Z")

        let sel = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath, folderUri: "content://test/disk", folderName: "Disk",
            timeZoneID: "America/Chicago", now: now, folderAccess: folder
        )
        XCTAssertEqual(sel.data?.accepted, true)

        // 1. Out of space writing the locked temp copy -> "no_space_phone" with phone free-space sentence (NOT "no_key").
        let tempEnospc = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            use24HourClock: false, localeID: "en-US", keyBytes: key, saltBytes: salt, rounds: 600_000,
            now: now, folderAccess: folder, sealer: sealer,
            writeLockedFile: { _, _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }
        )
        XCTAssertEqual(tempEnospc.data?.saved, false)
        XCTAssertEqual(tempEnospc.data?.problemCode, "no_space_phone")
        XCTAssertEqual(tempEnospc.data?.problemMessage, AndroidWording.backupNoSpaceOnPhone)

        // 2. Non-space disk I/O error writing locked temp copy -> "not_saved" (NOT "no_key").
        let tempEio = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            use24HourClock: false, localeID: "en-US", keyBytes: key, saltBytes: salt, rounds: 600_000,
            now: now, folderAccess: folder, sealer: sealer,
            writeLockedFile: { _, _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) }
        )
        XCTAssertEqual(tempEio.data?.saved, false)
        XCTAssertEqual(tempEio.data?.problemCode, "not_saved")
        XCTAssertEqual(tempEio.data?.problemMessage, AndroidWording.backupProblem(.notSaved))

        // 3. Out of space copying into the chosen folder -> "no_space_folder" naming folder's storage.
        let noSpaceFolder = AndroidBackupFolderBridge(
            list: { try folder.list() },
            readMarker: { folder.readMarker(listed: $0) },
            create: { try folder.create($0, contents: $1) },
            copy: { _, _ in throw AndroidBackupFolderError.noSpace },
            rename: { try folder.rename($0, to: $1) },
            replace: { try folder.replace($0, with: $1, expecting: $2) },
            size: { try folder.size(of: $0) },
            digest: { try folder.digest(of: $0) }
        )
        let folderEnospc = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            use24HourClock: false, localeID: "en-US", keyBytes: key, saltBytes: salt, rounds: 600_000,
            now: now, folderAccess: noSpaceFolder, sealer: sealer
        )
        XCTAssertEqual(folderEnospc.data?.saved, false)
        XCTAssertEqual(folderEnospc.data?.problemCode, "no_space_folder")
        XCTAssertEqual(folderEnospc.data?.problemMessage, AndroidWording.backupNoSpaceInFolder)

        // 4. Genuine sealer failure during locking still reports "no_key".
        let failingSealer = CallbackBackupSealer(
            seal: { _, _, _ in throw BackupLockError.damaged },
            open: { _, _, _ in throw BackupLockError.damaged }
        )
        let keyFail = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            use24HourClock: false, localeID: "en-US", keyBytes: key, saltBytes: salt, rounds: 600_000,
            now: now, folderAccess: folder, sealer: failingSealer
        )
        XCTAssertEqual(keyFail.data?.saved, false)
        XCTAssertEqual(keyFail.data?.problemCode, "no_key")
        XCTAssertEqual(keyFail.data?.problemMessage, AndroidWording.backupProblem(.noKey))
    }

    // MARK: - 9. Point 8: databaseBytesSync() reads file size via stat() without waiting on AndroidRingStore

    func testDatabaseBytesSyncReadsFileSizeDirectlyWithoutOpeningOrWaitingOnRingStore() throws {
        let storage = tempDir.appendingPathComponent("db-bytes-stat", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbURL = storage.appendingPathComponent("ring.db")
        let walURL = storage.appendingPathComponent("ring.db-wal")
        // Write non-SQLite bytes BEFORE init so opening AndroidRingStore fails (ringStore stays nil),
        // then recreate -wal after init and prove databaseBytesSync() reads exact stat() sizes directly
        // without opening or waiting on AndroidRingStore (previously returned 0 when ringStore == nil
        // and blocked on the actor via DispatchSemaphore when ringStore was open).
        try Data(repeating: 0xAA, count: 12_345).write(to: dbURL)
        let controller = try AndroidSyncController(
            storageDir: storage.path,
            dbPath: dbURL.path,
            timeZone: TimeZone(identifier: "America/Chicago")!,
            radio: DummyRadio(),
            onStateChanged: nil
        )
        try Data(repeating: 0xBB, count: 6_789).write(to: walURL)
        XCTAssertEqual(AndroidRingStore.databaseBytes(atPath: dbURL.path), 12_345 + 6_789)
        XCTAssertEqual(controller.databaseBytesSync(), 12_345 + 6_789)
    }

    // MARK: - 10. Point 9: Locked backups above Android's 32 MiB memory limit are refused cleanly

    func testInspectAndRestoreRefuseOversizedLockedBackupWithPlainSentenceWithoutReadingWholeFile() throws {
        let storage = tempDir.appendingPathComponent("oversized-locked", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let bigFile = tempDir.appendingPathComponent("ring-phone-2026-11-16-oversized.db.gz")

        // Write a valid RRBK key-kind-2 file, then extend sparsely to 32 MiB + 4096 bytes.
        let key = Data(repeating: 0x33, count: 32)
        let salt = Data(repeating: 0x22, count: 16)
        let lockedSmall = try BackupLock.lock(
            Data("synthetic-small-payload".utf8),
            key: key,
            kind: .password,
            salt: salt,
            rounds: 600_000,
            sealer: makeTestSealer()
        )
        try lockedSmall.write(to: bigFile)
        let handle = try FileHandle(forWritingTo: bigFile)
        try handle.truncate(atOffset: UInt64(AndroidBackupStore.maxLockedBackupBytes + 4096))
        try handle.close()

        let inspected = AndroidBackupRuntime.inspectBackupFile(atPath: bigFile.path)
        XCTAssertEqual(inspected.ok, true)
        XCTAssertEqual(inspected.data?.status, "too_large")
        XCTAssertEqual(inspected.data?.message, AndroidWording.restoreLockedTooLarge)

        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            var called = false
            func mark() { lock.withLock { called = true } }
            func wasCalled() -> Bool { lock.withLock { called } }
        }
        let sealerCalled = FlagBox()
        let neverCalledSealer = CallbackBackupSealer(
            seal: { _, _, _ in sealerCalled.mark(); throw BackupLockError.damaged },
            open: { _, _, _ in sealerCalled.mark(); throw BackupLockError.damaged }
        )
        let restored = AndroidBackupRuntime.restoreBackup(
            storageDir: storage.path, dbPath: dbPath, sourcePath: bigFile.path,
            timeZoneID: "America/Chicago", keyBytes: Data(repeating: 0x33, count: 32),
            now: fixedDate("2026-11-16T15:00:00Z"), sealer: neverCalledSealer
        )
        XCTAssertEqual(restored.data?.restored, false)
        XCTAssertEqual(restored.data?.errorCode, "too_large")
        XCTAssertEqual(restored.data?.title, AndroidWording.restoreLockedTooLarge)
        XCTAssertFalse(sealerCalled.wasCalled(), "Oversized locked backup must be refused before invoking sealer")
    }

    // MARK: - 11. Round 1 Point 1: New password & next day never skip unchanged backup

    func testPoint1NewPasswordAndNextDayNeverSkipUnchangedBackup() throws {
        let storage = tempDir.appendingPathComponent("r1-point1", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")

        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r1-point1-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key1 = Data((0..<32).map { UInt8(($0 * 5 + 1) & 0xFF) })
        let salt1 = Data((0..<16).map { UInt8(($0 * 3 + 7) & 0xFF) })
        let key2 = Data((0..<32).map { UInt8(($0 * 9 + 19) & 0xFF) })
        let salt2 = Data((0..<16).map { UInt8(($0 * 13 + 29) & 0xFF) })
        let nov16 = fixedDate("2026-11-16T15:30:00Z")

        let sel = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/p1", folderName: "Backups",
            timeZoneID: "America/Chicago", now: nov16, folderAccess: folder
        )
        XCTAssertEqual(sel.data?.accepted, true)

        // First backup on Nov 16 with password 1.
        let run1 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: nov16,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(run1.data?.saved, true)
        XCTAssertEqual(run1.data?.skippedUnchanged, false)

        // Switch to password 2 on the SAME day with NO new readings -> MUST rewrite with key 2!
        let runNewPassword = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: nov16.addingTimeInterval(60),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runNewPassword.data?.saved, true)
        XCTAssertEqual(runNewPassword.data?.skippedUnchanged, false, "New password must never skip writing a new locked copy")
        let oldPasswordSetAside = try XCTUnwrap(
            runNewPassword.data?.setAsideName,
            "Round 2 A1/C2: same-day copy locked with the old password must be set aside and keep its old password"
        )

        let nov16Path = folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path
        let nov16OldPath = folder.dir.appendingPathComponent(oldPasswordSetAside).path
        let restoreStorage = tempDir.appendingPathComponent("r1-point1-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreStorage, withIntermediateDirectories: true)
        let restoreDB = restoreStorage.appendingPathComponent("ring.db").path

        // Today's new copy: old password fails with wrong_password; new password restores cleanly.
        let withOldKey = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreStorage.path, dbPath: restoreDB, sourcePath: nov16Path,
            timeZoneID: "America/Chicago", keyBytes: key1, now: nov16.addingTimeInterval(120),
            sealer: sealer
        )
        XCTAssertEqual(withOldKey.data?.restored, false)
        XCTAssertEqual(withOldKey.data?.wrongPassword, true)

        let withNewKey = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreStorage.path, dbPath: restoreDB, sourcePath: nov16Path,
            timeZoneID: "America/Chicago", keyBytes: key2, now: nov16.addingTimeInterval(120),
            sealer: sealer
        )
        XCTAssertEqual(withNewKey.data?.restored, true)
        XCTAssertGreaterThan(withNewKey.data?.rowsAdded ?? 0, 0)

        // Set-aside old copy still opens cleanly with the old password!
        let restoreOldStorage = tempDir.appendingPathComponent("r1-point1-restore-old", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreOldStorage, withIntermediateDirectories: true)
        let oldCopyWithOldKey = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreOldStorage.path, dbPath: restoreOldStorage.appendingPathComponent("ring.db").path,
            sourcePath: nov16OldPath, timeZoneID: "America/Chicago", keyBytes: key1,
            now: nov16.addingTimeInterval(120), sealer: sealer
        )
        XCTAssertEqual(oldCopyWithOldKey.data?.restored, true)

        // Next day (Nov 17) with SAME password 2 and NO new readings -> MUST write Nov 17's own file ("one file per day")!
        let nov17 = fixedDate("2026-11-17T15:30:00Z")
        let runNextDay = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: nov17,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runNextDay.data?.saved, true)
        XCTAssertEqual(runNextDay.data?.skippedUnchanged, false, "Next day must create its own dated copy")
        let nov17Path = folder.dir.appendingPathComponent("ring-phone-2026-11-17.db.gz").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: nov17Path))

        // Same day (Nov 17) + same password 2 + unchanged readings -> MAY skip.
        let runSameDayAgain = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: nov17.addingTimeInterval(60),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runSameDayAgain.data?.saved, true)
        XCTAssertEqual(runSameDayAgain.data?.skippedUnchanged, true)

        // Password creation wording states that older days' copies stay as they are and keep their old password.
        let createBody = AndroidWording.backupPasswordCreateBody.lowercased()
        XCTAssertTrue(
            createBody.contains("older") && createBody.contains("old password"),
            "Expected backupPasswordCreateBody to note older copies keep their old password, got: \(AndroidWording.backupPasswordCreateBody)"
        )
    }

    // MARK: - 12. Round 1 Point 2: Empty database never replaces a good copy (even when phoneHasData is true)

    func testPoint2EmptyDatabaseWithRememberedPhoneHasDataNeverReplacesCopy() throws {
        let storage = tempDir.appendingPathComponent("r1-point2-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r1-point2-empty-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x41, count: 32)
        let salt = Data(repeating: 0x42, count: 16)
        let t1 = fixedDate("2026-11-16T15:30:00Z")
        let t2 = fixedDate("2026-11-16T15:31:00Z")

        // 1. Seed one reading, mark phoneHasData = true in state store, and back up.
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 64)])
        }
        let stateStore = try AndroidStateStore(storageDir: storage.path)
        _ = try stateStore.update { $0.phoneHasData = true }

        let controller1 = try AndroidSyncController(
            storageDir: storage.path, dbPath: dbPath,
            timeZone: TimeZone(identifier: "America/Chicago")!, radio: DummyRadio(), onStateChanged: nil
        )
        let sel = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/p2", folderName: "Backups",
            timeZoneID: "America/Chicago", now: t1, folderAccess: folder, liveController: controller1
        )
        XCTAssertEqual(sel.data?.accepted, true)
        let run1 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
            folderAccess: folder, sealer: sealer, liveController: controller1
        )
        XCTAssertEqual(run1.data?.saved, true)
        XCTAssertEqual(run1.data?.lastBackupText, "Today 09:30")

        let backupURL = folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz")
        let originalBackupBytes = try Data(contentsOf: backupURL)

        // 2. Simulate a lost/zero-byte ring.db while raavu-sync-state.json still remembers phoneHasData = true.
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        FileManager.default.createFile(atPath: dbPath, contents: Data())

        let controller2 = try AndroidSyncController(
            storageDir: storage.path, dbPath: dbPath,
            timeZone: TimeZone(identifier: "America/Chicago")!, radio: DummyRadio(), onStateChanged: nil
        )
        let snap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: storage.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: true, phoneUseImperial: false, localeID: "en-US",
            timeZoneID: "America/Chicago", now: t2, liveController: controller2
        ).data)
        XCTAssertFalse(snap.backups.hasRingData, "Backups UI must judge actual ring.db readings, not remembered phoneHasData")

        // 3. Running backup on the same day MUST refuse, write nothing, and preserve Last backup & good copy.
        let runEmpty = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer, liveController: controller2
        )
        XCTAssertEqual(runEmpty.data?.saved, false)
        XCTAssertEqual(runEmpty.data?.replacedOwnCopy, false)
        XCTAssertEqual(runEmpty.data?.problemCode, "no_data")
        XCTAssertEqual(runEmpty.data?.problemMessage, AndroidWording.backupProblem(.noData))
        XCTAssertEqual(runEmpty.data?.lastBackupText, "Today 09:30")
        XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t1)
        XCTAssertEqual(try Data(contentsOf: backupURL), originalBackupBytes, "Good copy must stay byte-for-byte untouched")

        // Verify the untouched copy still restores the original reading.
        let restoreDir = tempDir.appendingPathComponent("r1-point2-empty-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreDir, withIntermediateDirectories: true)
        let restored = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreDir.path, dbPath: restoreDir.appendingPathComponent("ring.db").path,
            sourcePath: backupURL.path, timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
        )
        XCTAssertEqual(restored.data?.restored, true)
        XCTAssertGreaterThan(restored.data?.rowsAdded ?? 0, 0)
    }

    // MARK: - 13. Round 1 Point 2 Addition (8200171535): Fewer readings sets old copy aside so both restore

    func testPoint2FewerReadingsOnSameDaySetsOldCopyAsideSoBothRestore() throws {
        let storage = tempDir.appendingPathComponent("r1-point2-fewer", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")

        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r1-point2-fewer-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x51, count: 32)
        let salt = Data(repeating: 0x52, count: 16)
        let t1 = fixedDate("2026-11-16T15:30:00Z")
        let t2 = fixedDate("2026-11-16T15:40:00Z")

        let sel = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/p2fewer", folderName: "Backups",
            timeZoneID: "America/Chicago", now: t1, folderAccess: folder
        )
        XCTAssertEqual(sel.data?.accepted, true)

        // 1. Full copy saved on Nov 16.
        let runFull = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runFull.data?.saved, true)
        let fullCount = try RingDatabase(path: dbPath).connection.scalar(
            "SELECT (SELECT COUNT(*) FROM samples) + (SELECT COUNT(*) FROM sleep_sessions)"
        )?.int ?? 0
        XCTAssertGreaterThan(fullCount, 5)

        // 2. Database lost; a ring sync brings back only a few readings (strictly fewer than the full copy).
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        do {
            let smallDB = try RingDatabase(path: dbPath)
            try smallDB.upsertSeries(kind: "hr", rows: [
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 62),
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:05")!, value: 65),
            ])
        }

        // 3. Back up again on the SAME day -> must set the full copy aside under a free restorable name!
        let runSmall = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runSmall.data?.saved, true)
        XCTAssertEqual(runSmall.data?.replacedOwnCopy, false, "Smaller snapshot must never replace today's larger copy")
        let setAsideName = try XCTUnwrap(runSmall.data?.setAsideName, "Earlier larger copy must be set aside")
        XCTAssertEqual(runSmall.data?.statusMessage, AndroidWording.backupSetAsideMessage(setAsideName: setAsideName))
        let setAsideURL = folder.dir.appendingPathComponent(setAsideName)
        let todayURL = folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz")
        XCTAssertTrue(FileManager.default.fileExists(atPath: setAsideURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: todayURL.path))

        // Both files must restore cleanly: set-aside restores full history, today's restores the 2 readings.
        let restoreFullDir = tempDir.appendingPathComponent("r1-point2-restore-full", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreFullDir, withIntermediateDirectories: true)
        let restoredFull = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreFullDir.path, dbPath: restoreFullDir.appendingPathComponent("ring.db").path,
            sourcePath: setAsideURL.path, timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
        )
        XCTAssertEqual(restoredFull.data?.restored, true)
        let restoredFullCount = try RingDatabase(path: restoreFullDir.appendingPathComponent("ring.db").path).connection.scalar(
            "SELECT (SELECT COUNT(*) FROM samples) + (SELECT COUNT(*) FROM sleep_sessions)"
        )?.int ?? 0
        XCTAssertEqual(restoredFullCount, fullCount)

        let restoreSmallDir = tempDir.appendingPathComponent("r1-point2-restore-small", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreSmallDir, withIntermediateDirectories: true)
        let restoredSmall = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreSmallDir.path, dbPath: restoreSmallDir.appendingPathComponent("ring.db").path,
            sourcePath: todayURL.path, timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
        )
        XCTAssertEqual(restoredSmall.data?.restored, true)
        let restoredSmallCount = try RingDatabase(path: restoreSmallDir.appendingPathComponent("ring.db").path).connection.scalar(
            "SELECT (SELECT COUNT(*) FROM samples) + (SELECT COUNT(*) FROM sleep_sessions)"
        )?.int ?? 0
        XCTAssertEqual(restoredSmallCount, 2)

        // 4. When today's existing copy cannot be read back for A1 content verification (e.g. a
        //    bridge without copyToLocalFile), Raavu must ALSO set today's copy aside rather than replacing it.
        let dbAdd = try RingDatabase(path: dbPath)
        try dbAdd.upsertSeries(kind: "hr", rows: [
            SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:10")!, value: 68),
        ])
        let unreadableBridge = AndroidBackupFolderBridge(
            list: { try folder.list() },
            readMarker: { folder.readMarker(listed: $0) },
            create: { try folder.create($0, contents: $1) },
            copy: { try folder.copy(localFile: $0, to: $1) },
            rename: { try folder.rename($0, to: $1) },
            replace: { try folder.replace($0, with: $1, expecting: $2) },
            size: { try folder.size(of: $0) },
            digest: { try folder.digest(of: $0) }
        )
        let runUnreadableOld = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2.addingTimeInterval(60),
            folderAccess: unreadableBridge, sealer: sealer
        )
        XCTAssertEqual(runUnreadableOld.data?.saved, true)
        XCTAssertEqual(runUnreadableOld.data?.replacedOwnCopy, false, "Unreadable earlier copy must be set aside instead of replaced")
        let setAside2 = try XCTUnwrap(runUnreadableOld.data?.setAsideName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent(setAside2).path))
    }

    // MARK: - 14. Round 1 Point 3a: Verify locked temp against in-memory bytes

    func testPoint3aSameLengthCorruptLockedTempFileNeverReplacesGoodCopy() throws {
        let storage = tempDir.appendingPathComponent("r1-point3a", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")

        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r1-point3a-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x61, count: 32)
        let salt = Data(repeating: 0x62, count: 16)
        let t1 = fixedDate("2026-11-16T15:30:00Z")
        let t2 = fixedDate("2026-11-16T15:35:00Z")

        let sel = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storage.path, dbPath: dbPath,
            folderUri: "content://test/p3a", folderName: "Backups",
            timeZoneID: "America/Chicago", now: t1, folderAccess: folder
        )
        XCTAssertEqual(sel.data?.accepted, true)

        // 1. Good initial backup.
        let run1 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(run1.data?.saved, true)
        let backupURL = folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz")
        let goodBytes = try Data(contentsOf: backupURL)

        // 2. Add a reading and inject a same-length 1-byte corruption when writing the locked temp file.
        let db = try RingDatabase(path: dbPath)
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:15")!, value: 71)])

        let runCorrupt = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer,
            writeLockedFile: { data, url in
                var corrupted = data
                corrupted[corrupted.count / 2] ^= 0xFF
                try corrupted.write(to: url, options: .atomic)
            }
        )
        XCTAssertEqual(runCorrupt.data?.saved, false, "Same-length corrupted locked temp file must be rejected against sealed bytes in memory")
        XCTAssertEqual(runCorrupt.data?.problemCode, "not_saved")
        XCTAssertEqual(try Data(contentsOf: backupURL), goodBytes, "Today's good copy must stay untouched")

        // Verify the good copy still restores cleanly.
        let restoreDir = tempDir.appendingPathComponent("r1-point3a-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreDir, withIntermediateDirectories: true)
        let restored = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreDir.path, dbPath: restoreDir.appendingPathComponent("ring.db").path,
            sourcePath: backupURL.path, timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
        )
        XCTAssertEqual(restored.data?.restored, true)
    }

    // MARK: - 15. Round 1 Point 4: Nothing comes back after "Your data is deleted" (D8)

    func testPoint4PausedTodayReloadAcrossDeletionNeverRecreatesScoreRevisionsOrDatabase() async throws {
        let storage = tempDir.appendingPathComponent("r1-point4-today", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let controller = try AndroidSyncController(
            storageDir: storage.path, dbPath: dbPath,
            timeZone: TimeZone(identifier: "America/Chicago")!, radio: DummyRadio(), onStateChanged: nil
        )

        let pausedAfterRead = DispatchSemaphore(value: 0)
        let allowResume = DispatchSemaphore(value: 0)
        let reloadFinished = DispatchSemaphore(value: 0)
        let nowUnix = Int64(fixedDate("2026-11-16T15:30:00Z").timeIntervalSince1970)

        DispatchQueue.global(qos: .userInitiated).async {
            _ = TodayPageBuilder.build(
                storageDir: storage.path,
                dbPath: dbPath,
                dayISO: "2026-11-16",
                timeZoneID: "America/Chicago",
                nowUnixSeconds: nowUnix,
                momentNowUnixSeconds: nowUnix,
                heldNeedMinutes: nil,
                use24HourClock: true,
                useImperialUnits: false,
                alwaysOpen: false,
                localeID: "en-US",
                isSampleData: false,
                installedBuild: "42",
                liveController: controller,
                afterHistoryRead: { _ in
                    pausedAfterRead.signal()
                    allowResume.wait()
                }
            )
            reloadFinished.signal()
        }

        // Wait until the Today reload has read history and is paused right before resolveScoreRevision.
        XCTAssertEqual(pausedAfterRead.wait(timeout: .now() + 5), .success)

        // Confirm Delete all my data all the way through close_raavu while Today is paused.
        let callbacks = DeleteAllPlatformCallbacks(confirmDeviceLock: { true }, erasePlatformData: { true })
        let del = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path, dbPath: dbPath, action: "start", callbacks: callbacks
        )
        XCTAssertEqual(del.data?.state, "close_raavu")

        // Resume the paused Today reload and wait for it to finish.
        allowResume.signal()
        XCTAssertEqual(reloadFinished.wait(timeout: .now() + 5), .success)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: storage.path)
        XCTAssertEqual(
            Set(remaining),
            Set([DeleteAllMark.eraseName]),
            "Paused Today reload must NEVER recreate score-revisions.json or ring.db after deletion; found: \(remaining)"
        )
    }

    func testPoint4PausedSavesAcrossDeletionNeverRecreateSettingsStateOrBackupFiles() async throws {
        let storage = tempDir.appendingPathComponent("r1-point4-saves", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let stateStore = try AndroidStateStore(storageDir: storage.path)
        _ = try stateStore.update { $0.phoneHasData = true }
        _ = try AndroidSettingsStore.update(storageDir: storage.path) { $0.startedWithRing = true }
        _ = try AndroidBackupStore.update(storageDir: storage.path) { $0.folderName = "Backups" }

        // Pause three in-flight saves AFTER their entry DataGate.check() and BEFORE their writeAtomic!
        let enteredSettings = DispatchSemaphore(value: 0)
        let enteredState = DispatchSemaphore(value: 0)
        let enteredBackup = DispatchSemaphore(value: 0)
        let allowResume = DispatchSemaphore(value: 0)
        let doneGroup = DispatchGroup()

        doneGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? AndroidSettingsStore.update(storageDir: storage.path) { s in
                enteredSettings.signal()
                allowResume.wait()
                s.privacyMode = true
            }
            doneGroup.leave()
        }
        doneGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? stateStore.update { s in
                enteredState.signal()
                allowResume.wait()
                s.phoneHasData = true
            }
            doneGroup.leave()
        }
        doneGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? AndroidBackupStore.update(storageDir: storage.path) { cfg in
                enteredBackup.signal()
                allowResume.wait()
                cfg.folderName = "CameBack"
            }
            doneGroup.leave()
        }

        XCTAssertEqual(enteredSettings.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(enteredState.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(enteredBackup.wait(timeout: .now() + 5), .success)

        // Confirm Delete all my data through close_raavu while all three saves are paused mid-flight.
        let callbacks = DeleteAllPlatformCallbacks(confirmDeviceLock: { true }, erasePlatformData: { true })
        let del = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path, dbPath: dbPath, action: "start", callbacks: callbacks
        )
        XCTAssertEqual(del.data?.state, "close_raavu")

        // Resume all three paused saves.
        for _ in 0..<3 { allowResume.signal() }
        XCTAssertEqual(doneGroup.wait(timeout: .now() + 5), .success)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: storage.path)
        XCTAssertEqual(
            Set(remaining),
            Set([DeleteAllMark.eraseName]),
            "Paused settings/state/backup saves must NEVER recreate files after deletion; found: \(remaining)"
        )
    }

    func testPoint4DirectStandaloneCallsWhileGateShutNeverRecreateDatabaseOrFiles() async throws {
        let storage = tempDir.appendingPathComponent("r1-point4-standalone", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")

        let callbacks = DeleteAllPlatformCallbacks(confirmDeviceLock: { true }, erasePlatformData: { true })
        let del = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path, dbPath: dbPath, action: "start", callbacks: callbacks
        )
        XCTAssertEqual(del.data?.state, "close_raavu")

        // Exercise every standalone reader/writer while DataGate is shut.
        let nowUnix = Int64(fixedDate("2026-11-16T15:30:00Z").timeIntervalSince1970)
        _ = AndroidSettingsBuilder.sleepTimeChoices(
            storageDir: storage.path, dbPath: dbPath, dayISO: "2026-11-16", use24HourClock: true
        )
        _ = AndroidSettingsBuilder.correctSleepTimes(
            storageDir: storage.path, dbPath: dbPath, dayISO: "2026-11-16",
            startISO: "2026-11-15T23:00", endISO: "2026-11-16T07:00",
            resetToRing: false, use24HourClock: true
        )
        _ = AndroidSettingsBuilder.buildSnapshot(
            storageDir: storage.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: true, phoneUseImperial: false, fallbackDBPath: dbPath
        )
        _ = TodayPageBuilder.build(
            storageDir: storage.path, dbPath: dbPath, dayISO: "2026-11-16",
            timeZoneID: "America/Chicago", nowUnixSeconds: nowUnix, momentNowUnixSeconds: nowUnix,
            heldNeedMinutes: nil, use24HourClock: true, useImperialUnits: false, alwaysOpen: false
        )
        _ = TrendsPageBuilder.build(
            storageDir: storage.path, dbPath: dbPath, rangeDays: 7,
            timeZoneID: "America/Chicago", nowUnixSeconds: nowUnix,
            use24HourClock: true, useImperialUnits: false
        )
        _ = RingBatteryBuilder.fetch(
            storageDir: storage.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            nowUnixSeconds: nowUnix, use24HourClock: true
        )
        _ = EngineBridge.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        _ = TodayPageBuilder.toggleCardFold(storageDir: storage.path, cardKey: "night")
        _ = AndroidSyncRuntime.markWeekSeenJSON(storageDir: storage.path, weekEnd: "2026-11-15")

        let remaining = try FileManager.default.contentsOfDirectory(atPath: storage.path)
        XCTAssertEqual(
            Set(remaining),
            Set([DeleteAllMark.eraseName]),
            "Standalone calls while DataGate is shut must NEVER recreate ring.db or any file; found: \(remaining)"
        )
    }

    // MARK: - 16. Round 1 Point 5 & Point 6b: Stale folder URI refused & folder-full vs phone-full wording

    func testPoint5StaleFolderAccessNeverWritesToOldFolderOrAdvancesNewFolderTime() throws {
        let storage = tempDir.appendingPathComponent("r1-point5", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 61)])
        }

        let folderA = try TestFolderAccess(tempDir.appendingPathComponent("r1-point5-A", isDirectory: true))
        let folderB = try TestFolderAccess(tempDir.appendingPathComponent("r1-point5-B", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x81, count: 32)
        let salt = Data(repeating: 0x82, count: 16)
        let t1 = fixedDate("2026-11-16T15:30:00Z")
        let t2 = fixedDate("2026-11-16T15:31:00Z")
        let t3 = fixedDate("2026-11-16T15:32:00Z")

        // 1. Pick A and back up 1 reading.
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: "content://test/folder-a", folderName: "Folder A",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folderA
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
                folderAccess: folderA, sealer: sealer
            ).data?.saved,
            true
        )
        let aFileURL = folderA.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz")
        let aBytesBeforeSwitch = try Data(contentsOf: aFileURL)

        // 2. Switch to B and back up 1 reading to B at 09:31.
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: "content://test/folder-b", folderName: "Folder B",
                timeZoneID: "America/Chicago", now: t2, folderAccess: folderB
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
                folderAccess: folderB, sealer: sealer
            ).data?.saved,
            true
        )
        XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t2)

        // 3. Add a 2nd reading, then mistakenly pass stale folder A's bridge while B is saved -> MUST refuse!
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:05")!, value: 66)])
        }
        let staleRun = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            expectedFolderUri: "content://test/folder-a",
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: folderA, sealer: sealer
        )
        XCTAssertEqual(staleRun.data?.saved, false, "Stale folder A must never receive a backup when folder B is selected")
        XCTAssertEqual(staleRun.data?.problemCode, "folder_changed")
        XCTAssertEqual(try Data(contentsOf: aFileURL), aBytesBeforeSwitch, "Folder A must stay untouched")
        XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t2, "Folder B timestamp must not advance")

        // 4. Also verify even if folder changes from B to A right BEFORE Step 4 write, runBackup refuses!
        let bFileURL = folderB.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz")
        let bBytesBefore = try Data(contentsOf: bFileURL)
        let midFlightSwitch = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            expectedFolderUri: "content://test/folder-b",
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: folderB, sealer: sealer,
            beforeFolderWrite: {
                _ = try? AndroidBackupStore.update(storageDir: storage.path) { cfg in
                    cfg.folderUri = "content://test/folder-c"
                    cfg.folderName = "Folder C"
                }
            }
        )
        XCTAssertEqual(midFlightSwitch.data?.saved, false)
        XCTAssertEqual(midFlightSwitch.data?.problemCode, "folder_changed")
        XCTAssertEqual(try Data(contentsOf: bFileURL), bBytesBefore, "Folder B must stay untouched when selection changed mid-backup")
    }

    func testPoint6bFolderFullAndPhoneFullUseDistinctLocations() throws {
        let storage = tempDir.appendingPathComponent("r1-point6b", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r1-point6b-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x91, count: 32)
        let salt = Data(repeating: 0x92, count: 16)
        let now = fixedDate("2026-11-16T15:00:00Z")

        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: "content://test/p6b", folderName: "USB Drive",
                timeZoneID: "America/Chicago", now: now, folderAccess: folder
            ).data?.accepted,
            true
        )

        // Phone local disk full -> says phone.
        let phoneFull = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: false, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: folder, sealer: sealer,
            writeLockedFile: { _, _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }
        )
        XCTAssertEqual(phoneFull.data?.saved, false)
        XCTAssertEqual(phoneFull.data?.problemCode, "no_space_phone")
        XCTAssertTrue(phoneFull.data?.problemMessage?.lowercased().contains("this phone") == true)

        // External folder / drive full -> says folder's storage, NOT "on this phone"!
        let fullFolder = AndroidBackupFolderBridge(
            list: { try folder.list() },
            readMarker: { folder.readMarker(listed: $0) },
            create: { try folder.create($0, contents: $1) },
            copy: { _, _ in throw AndroidBackupFolderError.noSpace },
            rename: { try folder.rename($0, to: $1) },
            replace: { try folder.replace($0, with: $1, expecting: $2) },
            size: { try folder.size(of: $0) },
            digest: { try folder.digest(of: $0) }
        )
        let folderFull = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: false, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: fullFolder, sealer: sealer
        )
        XCTAssertEqual(folderFull.data?.saved, false)
        XCTAssertEqual(folderFull.data?.problemCode, "no_space_folder")
        let folderMsg = try XCTUnwrap(folderFull.data?.problemMessage?.lowercased())
        XCTAssertTrue(folderMsg.contains("folder"), "Expected folder-full message to name the folder, got: \(folderMsg)")
        XCTAssertFalse(folderMsg.contains("on this phone"), "Folder-full message must not blame this phone: \(folderMsg)")
    }

    // MARK: - 17. Round 1 Points 7, 8, 10, 11a, 11b: Damaged config reset, OOM, removeAtLaunchOnce, cache merge, record-save failure

    func testPoint7ResetDamagedBackupConfigRecoversWithoutTouchingNewerVersionOrExistingCopies() throws {
        let storage = tempDir.appendingPathComponent("r1-point7", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let cfgURL = AndroidBackupStore.fileURL(in: storage.path)

        // 1. Newer version: canResetConfig MUST be false and reset_backup_config MUST refuse!
        let newerBytes = Data(#"{"kind":"raavu-android-backups","schema":99,"owner":"future","state":{}}"#.utf8)
        try newerBytes.write(to: cfgURL)
        let newerSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: storage.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false
        ).data)
        XCTAssertEqual(newerSnap.backups.configProblemCode, "config_newer_version")
        XCTAssertFalse(newerSnap.backups.canResetConfig, "Newer-version backup config must NEVER offer a reset button")
        let refuseNewer = AndroidSettingsBuilder.applyUpdate(
            storageDir: storage.path,
            patchJSON: #"{"action":"reset_backup_config"}"#
        )
        XCTAssertFalse(refuseNewer.ok)
        XCTAssertEqual(refuseNewer.error?.code, "config_newer_version")
        XCTAssertEqual(try Data(contentsOf: cfgURL), newerBytes)

        // 2. Damaged config: canResetConfig MUST be true, and reset_backup_config moves damaged file aside!
        let damagedBytes = Data("{corrupt json".utf8)
        try damagedBytes.write(to: cfgURL)
        let damagedSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: storage.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false
        ).data)
        XCTAssertEqual(damagedSnap.backups.configProblemCode, "config_damaged")
        XCTAssertTrue(damagedSnap.backups.canResetConfig)

        let resetOk = AndroidSettingsBuilder.applyUpdate(
            storageDir: storage.path,
            patchJSON: #"{"action":"reset_backup_config"}"#
        )
        XCTAssertTrue(resetOk.ok)
        XCTAssertNil(resetOk.data?.backups.configProblemCode)
        XCTAssertFalse(resetOk.data?.backups.canResetConfig ?? true)
        XCTAssertFalse(resetOk.data?.backups.hasFolder ?? true)
        let savedDamaged = storage.appendingPathComponent("raavu-backups.json.damaged-1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedDamaged.path))
        XCTAssertEqual(try Data(contentsOf: savedDamaged), damagedBytes)
    }

    func testPoint8SealerOutOfMemorySurfacesPlainOomErrorInBothBackupAndRestore() throws {
        let storage = tempDir.appendingPathComponent("r1-point8", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r1-point8-folder", isDirectory: true))
        let realSealer = makeTestSealer()
        let oomSealer = CallbackBackupSealer(
            seal: { _, _, _ in throw AndroidBackupSealerError.outOfMemory },
            open: { _, _, _ in throw AndroidBackupSealerError.outOfMemory }
        )
        let key = Data(repeating: 0xA1, count: 32)
        let salt = Data(repeating: 0xA2, count: 16)
        let now = fixedDate("2026-11-16T15:00:00Z")

        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: "content://test/p8", folderName: "Backups",
                timeZoneID: "America/Chicago", now: now, folderAccess: folder
            ).data?.accepted,
            true
        )

        // Backup OOM -> "out_of_memory" (NOT "no_key").
        let backupOom = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: false, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: folder, sealer: oomSealer
        )
        XCTAssertEqual(backupOom.data?.saved, false)
        XCTAssertEqual(backupOom.data?.problemCode, "out_of_memory")
        XCTAssertEqual(backupOom.data?.problemMessage, AndroidWording.backupOutOfMemory)

        // Save a real locked backup, then trigger OOM during restore -> "out_of_memory" (NOT "wrong_password" or "damaged").
        let saved = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: false, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: folder, sealer: realSealer
        )
        XCTAssertEqual(saved.data?.saved, true)

        let backupPath = folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path
        let restoreOom = AndroidBackupRuntime.restoreBackup(
            storageDir: storage.path, dbPath: storage.appendingPathComponent("restore.db").path,
            sourcePath: backupPath, timeZoneID: "America/Chicago",
            keyBytes: key, now: now, sealer: oomSealer
        )
        XCTAssertEqual(restoreOom.data?.restored, false)
        XCTAssertEqual(restoreOom.data?.wrongPassword, false)
        XCTAssertEqual(restoreOom.data?.errorCode, "out_of_memory")
        XCTAssertEqual(restoreOom.data?.title, AndroidWording.restoreOutOfMemory)
    }

    func testPoint10RemoveAtLaunchRunsOncePerProcessSoSecondConfigurePreservesActiveRestoreTemp() throws {
        let customTemp = tempDir.appendingPathComponent("r1-point10-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: customTemp, withIntermediateDirectories: true)
        let leftover = customTemp.appendingPathComponent("phone-restore-leftover", isDirectory: true)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)

        #if DEBUG
        AndroidBackupTempCopies.resetLaunchCleanupForTests()
        #endif
        AndroidBackupTempCopies.removeAtLaunchOnce(in: [customTemp])
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path), "First launch cleanup must remove leftover temp copy")

        let activeRestore = customTemp.appendingPathComponent("phone-restore-in-flight", isDirectory: true)
        try FileManager.default.createDirectory(at: activeRestore, withIntermediateDirectories: true)
        AndroidBackupTempCopies.removeAtLaunchOnce(in: [customTemp])
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeRestore.path), "Subsequent calls in the same process must NOT delete an active staged restore folder")
    }

    func testPoint11aDeleteAllMergesLaterCacheDirIntoExistingStartupSession() async throws {
        let storage = tempDir.appendingPathComponent("r1-point11a-storage", isDirectory: true)
        let separateCache = tempDir.appendingPathComponent("r1-point11a-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: separateCache, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let stagedRestore = separateCache.appendingPathComponent("phone-restore-staged-11a", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedRestore, withIntermediateDirectories: true)
        try Data("staged".utf8).write(to: stagedRestore.appendingPathComponent("backup.db.gz"))

        // 1. Startup status creates the session BEFORE cacheDir is supplied.
        let status = await MainActor.run {
            AndroidDeleteAllRuntime.statusAsync(storageDir: storage.path, dbPath: dbPath)
        }
        XCTAssertEqual(status.data?.state, "none")

        // 2. Delete action later supplies `separateCache` -> MUST be merged and cleaned!
        let callbacks = DeleteAllPlatformCallbacks(confirmDeviceLock: { true }, erasePlatformData: { true })
        let del = await AndroidDeleteAllRuntime.performActionAsync(
            storageDir: storage.path,
            dbPath: dbPath,
            action: "start",
            extraTempDirs: [separateCache],
            callbacks: callbacks
        )
        XCTAssertEqual(del.data?.state, "close_raavu")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: stagedRestore.path),
            "Staged restore file in separately supplied cacheDir must be deleted when session was created earlier"
        )
    }

    func testPoint11bOwnershipRecordSaveFailureSurfacesErrorAndTodayTakenDoesNotBlameAnotherPhone() throws {
        let storage = tempDir.appendingPathComponent("r1-point11b", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r1-point11b-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xB1, count: 32)
        let salt = Data(repeating: 0xB2, count: 16)
        let now = fixedDate("2026-11-16T15:30:00Z")

        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: "content://test/p11b", folderName: "Backups",
                timeZoneID: "America/Chicago", now: now, folderAccess: folder
            ).data?.accepted,
            true
        )

        // Corrupt raavu-backups.json right after the backup file lands in the folder so recording fails!
        let cfgURL = AndroidBackupStore.fileURL(in: storage.path)
        let runRes = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now,
            folderAccess: folder, sealer: sealer,
            afterFolderSaveBeforeRecordUpdate: {
                try? Data("{broken".utf8).write(to: cfgURL)
            }
        )
        XCTAssertEqual(runRes.data?.saved, false, "Failed ownership record write must not report silent success")
        XCTAssertEqual(runRes.data?.problemCode, "record_save_failed")
        XCTAssertEqual(runRes.data?.problemMessage, AndroidWording.backupRecordSaveFailed)

        // Verify todayTaken wording describes uncertain ownership accurately without blaming another phone.
        let todayTakenMsg = AndroidWording.backupProblem(.todayTaken).lowercased()
        XCTAssertFalse(todayTakenMsg.contains("another phone"), "todayTaken must not blindly blame another phone: \(todayTakenMsg)")
        XCTAssertTrue(todayTakenMsg.contains("confirm"), "todayTaken should explain ownership couldn't be confirmed: \(todayTakenMsg)")
    }

    // MARK: - 18. Pre-Round-2 (comment 8202011066) Point 1 & Point 3

    func testPreRound2Point1EmptiedFolderSavesWithNewMarkerAndMismatchedNumberAsksToChooseAgain() throws {
        let storage = tempDir.appendingPathComponent("pre-r2-point1", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folderDir = tempDir.appendingPathComponent("pre-r2-point1-folder", isDirectory: true)
        let folder = try TestFolderAccess(folderDir)
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xC1, count: 32)
        let salt = Data(repeating: 0xC2, count: 16)
        let t1 = fixedDate("2026-11-16T15:30:00Z")
        let t2 = fixedDate("2026-11-16T15:35:00Z")
        let t3 = fixedDate("2026-11-16T15:40:00Z")
        let folderUri = "content://test/emptied-folder"

        // 1. Pick folder and save first backup.
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        let first = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(first.data?.saved, true)
        let firstFolderNumber = AndroidBackupStore.read(storageDir: storage.path).selectedFolderNumber
        XCTAssertNotNil(firstFolderNumber)
        let owner = AndroidBackupStore.read(storageDir: storage.path).owner

        // 2. User deletes EVERY file in the backups folder (including the marker) via file manager.
        for name in try FileManager.default.contentsOfDirectory(atPath: folderDir.path) {
            try FileManager.default.removeItem(at: folderDir.appendingPathComponent(name))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folderDir.path).isEmpty)

        // 3. Back up again to the SAME chosen folder URI -> MUST save with a fresh marker & number and restore cleanly!
        let second = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(second.data?.saved, true, "Emptied folder with matching URI must save again, got: \(String(describing: second.data))")
        XCTAssertEqual(second.data?.skippedUnchanged, false)
        let secondFolderNumber = AndroidBackupStore.read(storageDir: storage.path).selectedFolderNumber
        XCTAssertNotNil(secondFolderNumber)
        XCTAssertNotEqual(secondFolderNumber, firstFolderNumber, "Emptied folder must receive a fresh folder number")
        let backupFileURL = folderDir.appendingPathComponent("ring-phone-2026-11-16.db.gz")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupFileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderDir.appendingPathComponent(PhoneBackupFolder.markerName).path))

        // Restore the freshly saved copy into an empty database.
        let restoreStorage = tempDir.appendingPathComponent("pre-r2-point1-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreStorage, withIntermediateDirectories: true)
        let restoreDB = restoreStorage.appendingPathComponent("ring.db").path
        let restored = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreStorage.path,
            dbPath: restoreDB,
            sourcePath: backupFileURL.path,
            timeZoneID: "America/Chicago",
            keyBytes: key,
            sealer: sealer
        )
        XCTAssertEqual(restored.data?.restored, true, "Backup saved after emptying folder must restore cleanly")
        XCTAssertGreaterThan(restored.data?.rowsAdded ?? 0, 0)

        // 4. When a marker with ANOTHER folder number (same owner) is present under the matching URI,
        //    keep refusing and tell the person to choose the folder again (never "Tap Back up now").
        let otherNumberFolder = try TestFolderAccess(tempDir.appendingPathComponent("pre-r2-point1-other-num", isDirectory: true))
        let otherMarker = PhoneBackupFolder.markerData(owner: owner, folder: UUID().uuidString)
        try otherNumberFolder.create(PhoneBackupFolder.markerName, contents: otherMarker)
        let mismatch = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: otherNumberFolder, sealer: sealer
        )
        XCTAssertEqual(mismatch.data?.saved, false)
        XCTAssertEqual(mismatch.data?.problemCode, "folder_changed")
        let msg = (mismatch.data?.problemMessage ?? "").lowercased()
        XCTAssertFalse(msg.contains("back up now"), "Mismatched folder marker must NOT tell the person to tap Back up now again: \(msg)")
        XCTAssertTrue(msg.contains("choose"), "Mismatched folder marker must tell the person to choose the folder again: \(msg)")
    }

    func testPreRound2Point3RestoreConfirmMessageSpecifiesPasswordLocked() {
        let msg = AndroidWording.restoreConfirmMessage
        XCTAssertFalse(
            msg.contains("A locked backup asks for its backup password"),
            "restoreConfirmMessage must not claim every locked backup asks for a password (iPhone key copies do not)"
        )
        XCTAssertTrue(
            msg.lowercased().contains("locked with a password"),
            "restoreConfirmMessage should specify backups locked with a password: \(msg)"
        )
    }

    // MARK: - 19. Round 2 of 5 (comments 8205714731 & 8205292905)

    func testRound2A1RebuiltDatabaseWithMoreOrEqualReadingsSetsOldCopyAsideSoBothRestore() throws {
        let storage = tempDir.appendingPathComponent("r2-a1-rebuilt", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r2-a1-rebuilt-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xD1, count: 32)
        let salt = Data(repeating: 0xD2, count: 16)
        let t1 = fixedDate("2026-11-16T14:30:00Z")
        let t2 = fixedDate("2026-11-16T15:30:00Z")
        let t3 = fixedDate("2026-11-16T16:30:00Z")
        let folderUri = "content://test/r2-a1-rebuilt"

        // 1. 08:00 reading saved on Nov 16.
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 61)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )

        // 2. Database lost; rebuilt DB gets 09:01 and 09:05 (MORE readings than 08:00 alone, but missing 08:00!).
        for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:01")!, value: 72),
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:05")!, value: 75),
            ])
        }
        let runMore = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runMore.data?.saved, true)
        XCTAssertEqual(runMore.data?.replacedOwnCopy, false, "Rebuilt DB missing 08:00 must NOT replace today's copy even with more readings")
        let setAside1 = try XCTUnwrap(runMore.data?.setAsideName, "08:00 copy must be set aside")

        // Restoring both files into one fresh DB yields all three readings (08:00, 09:01, 09:05).
        let mergedDir = tempDir.appendingPathComponent("r2-a1-merged", isDirectory: true)
        try FileManager.default.createDirectory(at: mergedDir, withIntermediateDirectories: true)
        let mergedDB = mergedDir.appendingPathComponent("ring.db").path
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: mergedDir.path, dbPath: mergedDB,
                sourcePath: folder.dir.appendingPathComponent(setAside1).path,
                timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
            ).data?.restored,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: mergedDir.path, dbPath: mergedDB,
                sourcePath: folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path,
                timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
            ).data?.restored,
            true
        )
        let mergedTimestamps = try RingDatabase(path: mergedDB).connection
            .query("SELECT ts FROM samples WHERE kind='hr' ORDER BY ts")
            .compactMap { $0.first?.string }
        XCTAssertEqual(mergedTimestamps, ["2026-11-16T08:00", "2026-11-16T09:01", "2026-11-16T09:05"])

        // 3. Equal-count rebuilt DB (2 different timestamps 10:01 & 10:05 replacing 09:01 & 09:05) -> MUST ALSO set aside!
        for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:01")!, value: 80),
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:05")!, value: 82),
            ])
        }
        let runEqual = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runEqual.data?.saved, true)
        XCTAssertEqual(runEqual.data?.replacedOwnCopy, false, "Equal-count rebuilt DB missing 09:01/09:05 must NOT replace today's copy")
        let setAside2 = try XCTUnwrap(runEqual.data?.setAsideName)
        XCTAssertNotEqual(setAside2, setAside1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent(setAside2).path))
    }

    func testRound2A1AndC2NewPasswordOrOldCopyOomOnSameDaySetsOldCopyAside() throws {
        let storage = tempDir.appendingPathComponent("r2-a1-newpw", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r2-a1-newpw-folder", isDirectory: true))
        let baseSealer = makeTestSealer()
        let key1 = Data(repeating: 0xE1, count: 32)
        let salt1 = Data(repeating: 0xE2, count: 16)
        let key2 = Data(repeating: 0xE3, count: 32)
        let salt2 = Data(repeating: 0xE4, count: 16)
        let t1 = fixedDate("2026-11-16T15:30:00Z")
        let t2 = fixedDate("2026-11-16T15:35:00Z")
        let t3 = fixedDate("2026-11-16T15:40:00Z")
        let folderUri = "content://test/r2-a1-newpw"

        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: baseSealer
            ).data?.saved,
            true
        )

        // New password on the SAME day -> old copy MUST be set aside and open with old key1; new copy opens with key2!
        let runNewPw = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: baseSealer
        )
        XCTAssertEqual(runNewPw.data?.saved, true)
        XCTAssertEqual(runNewPw.data?.replacedOwnCopy, false)
        let oldSetAside = try XCTUnwrap(runNewPw.data?.setAsideName, "Same-day copy under old password must be set aside")

        let rOldDir = tempDir.appendingPathComponent("r2-a1-newpw-rold", isDirectory: true)
        let rNewDir = tempDir.appendingPathComponent("r2-a1-newpw-rnew", isDirectory: true)
        try FileManager.default.createDirectory(at: rOldDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rNewDir, withIntermediateDirectories: true)
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rOldDir.path, dbPath: rOldDir.appendingPathComponent("ring.db").path,
                sourcePath: folder.dir.appendingPathComponent(oldSetAside).path,
                timeZoneID: "America/Chicago", keyBytes: key1, now: t2, sealer: baseSealer
            ).data?.restored,
            true,
            "Set-aside same-day copy must still open with the old password"
        )
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rNewDir.path, dbPath: rNewDir.appendingPathComponent("ring.db").path,
                sourcePath: folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path,
                timeZoneID: "America/Chicago", keyBytes: key2, now: t2, sealer: baseSealer
            ).data?.restored,
            true,
            "New same-day copy must open with the new password"
        )

        // OOM while opening the old copy during a same-day growth backup -> sets old copy aside and saves new copy!
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T11:15")!, value: 77)])
        }
        let oomOnOpenSealer = CallbackBackupSealer(
            seal: { plain, key, aad in try baseSealer.seal(plain, key: key, aad: aad) },
            open: { _, _, _ in throw AndroidBackupSealerError.outOfMemory }
        )
        let runOomOld = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t3,
            folderAccess: folder, sealer: oomOnOpenSealer
        )
        XCTAssertEqual(runOomOld.data?.saved, true, "OOM opening old copy should set old copy aside and save new copy")
        XCTAssertEqual(runOomOld.data?.replacedOwnCopy, false)
        XCTAssertNotNil(runOomOld.data?.setAsideName)
    }

    func testRound2A3MutatedBytesDuringLastRenameRejectedOnAllThreeWays() throws {
        let storage = tempDir.appendingPathComponent("r2-a3-mutate", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r2-a3-mutate-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xF1, count: 32)
        let salt1 = Data(repeating: 0xF2, count: 16)
        let key2 = Data(repeating: 0xF3, count: 32)
        let salt2 = Data(repeating: 0xF4, count: 16)
        let t1 = fixedDate("2026-11-16T15:00:00Z")
        let t2 = fixedDate("2026-11-16T15:10:00Z")
        let t3 = fixedDate("2026-11-16T15:20:00Z")
        let folderUri = "content://test/r2-a3"
        let todayName = "ring-phone-2026-11-16.db.gz"

        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )

        // Way 1: First copy of a day — bytes mutated during final rename -> NEVER saved, nothing recorded,
        // our own bad file is moved aside to a hidden .aborted-N.tmp, and a SECOND backup the same day
        // WITHOUT deleting anything by hand saves and restores cleanly!
        folder.mutateNextRenameTo = todayName
        let way1 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(way1.data?.saved, false, "Way 1 (first copy): mutated final rename must never report saved")
        XCTAssertNil(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt)
        XCTAssertTrue(AndroidBackupStore.read(storageDir: storage.path).state.written.isEmpty)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent(todayName).path),
            "Way 1: our own bad file must be moved aside from today's name so backups don't block until tomorrow"
        )
        let way1Retry = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1.addingTimeInterval(30),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(way1Retry.data?.saved, true, "Way 1: retry backup on the same day must save without manual cleanup")
        let rWay1Dir = tempDir.appendingPathComponent("r2-a3-way1-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: rWay1Dir, withIntermediateDirectories: true)
        let rWay1DB = rWay1Dir.appendingPathComponent("ring.db").path
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rWay1Dir.path, dbPath: rWay1DB,
                sourcePath: folder.dir.appendingPathComponent(todayName).path,
                timeZoneID: "America/Chicago", keyBytes: key1, now: t1.addingTimeInterval(30), sealer: sealer
            ).data?.restored,
            true
        )
        XCTAssertEqual(
            try RingDatabase(path: rWay1DB).connection.scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-16T08:00'")?.double,
            60
        )
        let savedAt1 = AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt

        // Way 2: Set-aside path (new password on same day) — bytes mutated during final rename -> NEVER saved,
        // our own bad file is moved aside, old copy gets today's name BACK and opens with old password,
        // and the next backup with the new password saves cleanly!
        folder.mutateNextRenameTo = todayName
        let way2 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(way2.data?.saved, false, "Way 2 (set-aside): mutated final rename must never report saved")
        XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, savedAt1)
        let setAsideFromWay2 = folder.dir.appendingPathComponent("ring-phone-2026-11-16.set-aside-1.db.gz")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: setAsideFromWay2.path),
            "Way 2: old copy must get today's name back after moving our own bad file aside"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent(todayName).path))
        let rWay2Dir = tempDir.appendingPathComponent("r2-a3-way2-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: rWay2Dir, withIntermediateDirectories: true)
        let rWay2DB = rWay2Dir.appendingPathComponent("ring.db").path
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rWay2Dir.path, dbPath: rWay2DB,
                sourcePath: folder.dir.appendingPathComponent(todayName).path,
                timeZoneID: "America/Chicago", keyBytes: key1, now: t2, sealer: sealer
            ).data?.restored,
            true,
            "Way 2 old copy back under today's name must open cleanly with the old password"
        )
        XCTAssertEqual(
            try RingDatabase(path: rWay2DB).connection.scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-16T08:00'")?.double,
            60
        )
        // Next backup with key2 saves cleanly without manual cleanup (setting old key1 copy aside and writing key2 copy).
        let way2Retry = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2.addingTimeInterval(30),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(way2Retry.data?.saved, true, "Way 2: retry backup on the same day must save cleanly")
        XCTAssertEqual(way2Retry.data?.setAsideName, "ring-phone-2026-11-16.set-aside-1.db.gz")

        // Way 3: Replace path (normal same-day growth) — bytes mutated during swap -> NEVER saved,
        // old copy stays under today's name and restores the exact old reading (08:00 = 60, without 08:15)!
        // Reset folder to clean single good copy for Way 3.
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.dir.path) where name != PhoneBackupFolder.markerName {
            try FileManager.default.removeItem(at: folder.dir.appendingPathComponent(name))
        }
        let way3Base = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(way3Base.data?.saved, true)
        let savedAt2 = AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt

        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:15")!, value: 66)])
        }
        folder.mutateNextReplaceTarget = todayName
        let way3 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t3,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(way3.data?.saved, false, "Way 3 (replace): mutated final swap must never report saved")
        XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, savedAt2)
        let rWay3Dir = tempDir.appendingPathComponent("r2-a3-way3-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: rWay3Dir, withIntermediateDirectories: true)
        let rWay3DB = rWay3Dir.appendingPathComponent("ring.db").path
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rWay3Dir.path, dbPath: rWay3DB,
                sourcePath: folder.dir.appendingPathComponent(todayName).path,
                timeZoneID: "America/Chicago", keyBytes: key1, now: t3, sealer: sealer
            ).data?.restored,
            true,
            "Way 3: old copy under today's name must restore cleanly after swap mutation"
        )
        let rWay3Rows = try RingDatabase(path: rWay3DB).connection
            .query("SELECT ts, value FROM samples WHERE kind='hr' ORDER BY ts")
        XCTAssertEqual(rWay3Rows.count, 1)
        XCTAssertEqual(rWay3Rows.first?[0].string, "2026-11-16T08:00")
        XCTAssertEqual(rWay3Rows.first?[1].double, 60)
    }

    func testPreRound3Point1ForeignFileUnderTodayUntouchedOnWays1And2AndPoint2Wording() throws {
        // Point 2 wording check: backupFailedKeptAs must NOT promise "Tap Back up now to try again".
        let keptMsg = AndroidWording.backupFailedKeptAs("ring-phone-2026-11-16.set-aside-1.db.gz")
        XCTAssertEqual(
            keptMsg,
            "The new backup couldn't be saved. Your earlier backup is still safe as ring-phone-2026-11-16.set-aside-1.db.gz in your backups folder."
        )

        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0x21, count: 32)
        let salt1 = Data(repeating: 0x22, count: 16)
        let key2 = Data(repeating: 0x23, count: 32)
        let salt2 = Data(repeating: 0x24, count: 16)
        let t1 = fixedDate("2026-11-16T15:00:00Z")
        let t2 = fixedDate("2026-11-16T15:10:00Z")
        let todayName = "ring-phone-2026-11-16.db.gz"
        let foreign1 = Data("foreign-file-way1-do-not-touch".utf8)
        let foreign2 = Data("foreign-file-way2-do-not-touch".utf8)

        // Way 1 (first copy): (a) foreign file replaces today's name right after our rename succeeds ->
        // bridge MUST NOT move or delete the foreign file!
        let s1 = tempDir.appendingPathComponent("pre-r3-foreign-w1", isDirectory: true)
        try FileManager.default.createDirectory(at: s1, withIntermediateDirectories: true)
        let db1 = s1.appendingPathComponent("ring.db").path
        try seedDB(at: db1, throughDay: "2026-11-16")
        let f1 = try TestFolderAccess(tempDir.appendingPathComponent("pre-r3-foreign-w1-folder", isDirectory: true))
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: s1.path, dbPath: db1,
                folderUri: "content://test/pre-r3-w1", folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: f1
            ).data?.accepted,
            true
        )
        f1.replaceRenamedTargetWithForeignFile = (todayName, foreign1)
        let rW1 = AndroidBackupRuntime.runBackup(
            storageDir: s1.path, dbPath: db1, expectedFolderUri: "content://test/pre-r3-w1",
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
            folderAccess: f1, sealer: sealer
        )
        XCTAssertEqual(rW1.data?.saved, false)
        XCTAssertEqual(try Data(contentsOf: f1.dir.appendingPathComponent(todayName)), foreign1,
                       "Way 1: foreign file replacing today's name after rename must stay completely untouched")

        // Way 1 (b): rename itself fails because a foreign file appeared under today's name -> untouched!
        let s1b = tempDir.appendingPathComponent("pre-r3-foreign-w1b", isDirectory: true)
        try FileManager.default.createDirectory(at: s1b, withIntermediateDirectories: true)
        let db1b = s1b.appendingPathComponent("ring.db").path
        try seedDB(at: db1b, throughDay: "2026-11-16")
        let f1b = try TestFolderAccess(tempDir.appendingPathComponent("pre-r3-foreign-w1b-folder", isDirectory: true))
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: s1b.path, dbPath: db1b,
                folderUri: "content://test/pre-r3-w1b", folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: f1b
            ).data?.accepted,
            true
        )
        f1b.failNextRenameToWithForeignFile = (todayName, foreign1)
        let rW1b = AndroidBackupRuntime.runBackup(
            storageDir: s1b.path, dbPath: db1b, expectedFolderUri: "content://test/pre-r3-w1b",
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
            folderAccess: f1b, sealer: sealer
        )
        XCTAssertEqual(rW1b.data?.saved, false)
        XCTAssertEqual(try Data(contentsOf: f1b.dir.appendingPathComponent(todayName)), foreign1,
                       "Way 1: foreign file blocking rename must stay completely untouched")

        // Way 2 (set-aside): first save clean copy, then on new-password backup a foreign file appears
        // under today's name (both after-rename and rename-failed cases) -> foreign file stays untouched,
        // old copy stays visibly at set-aside-1, and failure message names set-aside-1 without "Tap Back up now to try again"!
        for (idx, failMode) in [false, true].enumerated() {
            let s2 = tempDir.appendingPathComponent("pre-r3-foreign-w2-\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: s2, withIntermediateDirectories: true)
            let db2 = s2.appendingPathComponent("ring.db").path
            try seedDB(at: db2, throughDay: "2026-11-16")
            let f2 = try TestFolderAccess(tempDir.appendingPathComponent("pre-r3-foreign-w2-folder-\(idx)", isDirectory: true))
            XCTAssertEqual(
                AndroidBackupRuntime.checkAndSelectFolder(
                    storageDir: s2.path, dbPath: db2,
                    folderUri: "content://test/pre-r3-w2-\(idx)", folderName: "Backups",
                    timeZoneID: "America/Chicago", now: t1, folderAccess: f2
                ).data?.accepted,
                true
            )
            XCTAssertEqual(
                AndroidBackupRuntime.runBackup(
                    storageDir: s2.path, dbPath: db2, expectedFolderUri: "content://test/pre-r3-w2-\(idx)",
                    timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                    keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                    folderAccess: f2, sealer: sealer
                ).data?.saved,
                true
            )
            if failMode {
                f2.failNextRenameToWithForeignFile = (todayName, foreign2)
            } else {
                f2.replaceRenamedTargetWithForeignFile = (todayName, foreign2)
            }
            let rW2 = AndroidBackupRuntime.runBackup(
                storageDir: s2.path, dbPath: db2, expectedFolderUri: "content://test/pre-r3-w2-\(idx)",
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: f2, sealer: sealer
            )
            XCTAssertEqual(rW2.data?.saved, false)
            XCTAssertEqual(rW2.data?.setAsideName, "ring-phone-2026-11-16.set-aside-1.db.gz")
            XCTAssertEqual(rW2.data?.problemMessage, keptMsg)
            XCTAssertEqual(try Data(contentsOf: f2.dir.appendingPathComponent(todayName)), foreign2,
                           "Way 2 (failMode=\(failMode)): foreign file under today's name must stay completely untouched")
            XCTAssertTrue(FileManager.default.fileExists(atPath: f2.dir.appendingPathComponent("ring-phone-2026-11-16.set-aside-1.db.gz").path))
        }
    }

    func testRound2C1C3C4WordingAndD1DateReversalNeverSkipsWrongDay() throws {
        // C1: otherOwnerFirst & otherOwnerLater must NOT blame another phone; say ownership can't be confirmed.
        let oFirst = AndroidWording.backupProblem(.otherOwnerFirst).lowercased()
        let oLater = AndroidWording.backupProblem(.otherOwnerLater).lowercased()
        XCTAssertFalse(oFirst.contains("another phone"), "otherOwnerFirst must not blame another phone: \(oFirst)")
        XCTAssertTrue(oFirst.contains("confirm") && oFirst.contains("new folder"), "otherOwnerFirst must explain ownership can't be confirmed and ask for a new folder: \(oFirst)")
        XCTAssertFalse(oLater.contains("another phone"), "otherOwnerLater must not blame another phone: \(oLater)")
        XCTAssertTrue(oLater.contains("confirm"), "otherOwnerLater must explain ownership can't be confirmed: \(oLater)")

        // C3: set-aside note is true on any day (never "Today's earlier backup").
        let note = AndroidWording.backupSetAsideMessage(setAsideName: "ring-phone-2026-11-16.set-aside-1.db.gz")
        XCTAssertEqual(note, "An earlier backup was kept as ring-phone-2026-11-16.set-aside-1.db.gz, and the new copy was saved.")

        // C4: unreadable backup settings wording matches "Start backup settings again" button below it.
        XCTAssertEqual(
            AndroidWording.backupConfigUnreadable,
            "Your backup settings couldn't be read, so Raavu stopped backups. Start backup settings again to choose a folder."
        )

        // D1: Date reversal across time zones (Nov 17 00:05 Chicago old key -> Nov 16 23:10 Denver new key
        //     -> Nov 16 23:15 Denver -> Nov 17 00:05 Denver new key) must NOT skip onto Nov 17!
        let storage = tempDir.appendingPathComponent("r2-d1-reversal", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r2-d1-reversal-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0x31, count: 32)
        let salt1 = Data(repeating: 0x32, count: 16)
        let key2 = Data(repeating: 0x33, count: 32)
        let salt2 = Data(repeating: 0x34, count: 16)
        let folderUri = "content://test/r2-d1"

        // Nov 17 00:05 CST (UTC-6) = 2026-11-17T06:05:00Z
        let t1 = fixedDate("2026-11-17T06:05:00Z")
        // 5 min later in Denver (MST, UTC-7) = Nov 16 23:10 MST = 2026-11-17T06:10:00Z
        let t2 = fixedDate("2026-11-17T06:10:00Z")
        // 5 min later in Denver = Nov 16 23:15 MST = 2026-11-17T06:15:00Z
        let t3 = fixedDate("2026-11-17T06:15:00Z")
        // 50 min later in Denver = Nov 17 00:05 MST = 2026-11-17T07:05:00Z
        let t4 = fixedDate("2026-11-17T07:05:00Z")

        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        // 1. Nov 17 00:05 Chicago with old key1.
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )
        // 2. Nov 16 23:10 Denver with new key2.
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Denver", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )
        // 3. Nov 16 23:15 Denver with new key2 -> must NOT skip onto Nov 17!
        let r3 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Denver", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t3,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(r3.data?.saved, true)
        XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupDay, "2026-11-16",
                       "Nov 16 backup must never advance lastBackupDay to Nov 17")

        // 4. Nov 17 00:05 Denver with new key2 -> MUST NOT skip unchanged (Nov 17 was locked with old key1!);
        //    must set aside old-key Nov 17 and write a new-key Nov 17!
        let r4 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Denver", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t4,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(r4.data?.saved, true)
        XCTAssertEqual(r4.data?.skippedUnchanged, false, "Nov 17 with new key must NOT skip unchanged onto old-key Nov 17")
        let nov17Path = folder.dir.appendingPathComponent("ring-phone-2026-11-17.db.gz").path
        let rNew17Dir = tempDir.appendingPathComponent("r2-d1-restore-17", isDirectory: true)
        try FileManager.default.createDirectory(at: rNew17Dir, withIntermediateDirectories: true)
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rNew17Dir.path, dbPath: rNew17Dir.appendingPathComponent("ring.db").path,
                sourcePath: nov17Path, timeZoneID: "America/Denver", keyBytes: key2, now: t4, sealer: sealer
            ).data?.restored,
            true,
            "Nov 17 copy must open with the new password after date reversal"
        )
    }

    func testRound2A1NormalGrowthWithUpdatedValueReplacesInPlaceAndNightConflictSetsAside() throws {
        let storage = tempDir.appendingPathComponent("r2-a1-growth-night", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r2-a1-growth-night-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x41, count: 32)
        let salt = Data(repeating: 0x42, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T15:00:00Z")
        let t3 = fixedDate("2026-11-16T16:00:00Z")
        let folderUri = "content://test/r2-a1-growth"

        // 1. Seed initial reading + night on Nov 16 and back up.
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            try db.upsertSleep([
                SleepSession(
                    start: WallMinute(iso: "2026-11-15T23:00")!,
                    end: WallMinute(iso: "2026-11-16T07:00")!,
                    stages: []
                )
            ])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )

        // 2. Normal growth + updated value for existing 08:00 timestamp (same night) -> MUST replace in place!
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 63),
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 70),
            ])
        }
        let growth = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(growth.data?.saved, true)
        XCTAssertEqual(growth.data?.replacedOwnCopy, true, "Normal growth with updated value for same timestamp must replace in place")
        XCTAssertNil(growth.data?.setAsideName)
        let filesAfterGrowth = Set(try FileManager.default.contentsOfDirectory(atPath: folder.dir.path))
        XCTAssertEqual(filesAfterGrowth, Set([PhoneBackupFolder.markerName, "ring-phone-2026-11-16.db.gz"]))

        // 3. Night conflict (different overlapping sleep session on 2026-11-16) -> MUST set aside old copy!
        do {
            let db = try RingDatabase(path: dbPath)
            try db.connection.execute("DELETE FROM sleep_sessions")
            try db.upsertSleep([
                SleepSession(
                    start: WallMinute(iso: "2026-11-15T23:30")!,
                    end: WallMinute(iso: "2026-11-16T06:30")!,
                    stages: []
                )
            ])
        }
        let conflict = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(conflict.data?.saved, true)
        XCTAssertEqual(conflict.data?.replacedOwnCopy, false, "A conflicting night must NOT overwrite today's earlier copy")
        let conflictSetAside = try XCTUnwrap(conflict.data?.setAsideName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent(conflictSetAside).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent("ring-phone-2026-11-16.db.gz").path))
    }

    /// Stops after each step of A2:
    /// - After staging old copy to visible `set-aside-1`: old copy restores cleanly and the next backup succeeds.
    /// - After swapping & verifying new copy at `todayName`, right before deleting `set-aside-2`: both visible
    ///   copies restore cleanly, and a subsequent backup that same day answers `today_taken` ("again tomorrow",
    ///   matching iPhone) without deleting either copy — both remain intact and restorable.
    /// - When a foreign file occupies `todayName` and blocks rollback (A4): foreign file stays untouched, old copy
    ///   stays visibly under `set-aside-1`, and the failure message names `set-aside-1`.
    func testRound2A2StopAfterEachReplaceStepKeepsVisibleRestorableCopiesAndNeverDeletesOnNextBackup() throws {
        let storage = tempDir.appendingPathComponent("r2-a2-steps", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        try seedDB(at: dbPath, throughDay: "2026-11-16")
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r2-a2-steps-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x55, count: 32)
        let salt = Data(repeating: 0x56, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:10:00Z")
        let t3 = fixedDate("2026-11-16T14:20:00Z")
        let t4 = fixedDate("2026-11-16T14:30:00Z")
        let t5 = fixedDate("2026-11-16T14:40:00Z")
        let folderUri = "content://test/r2-a2"
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"

        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )

        // Step A: Stop right after moving old copy to visible set-aside-1 (before swapping new copy in).
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:05")!, value: 71)])
        }
        folder.stopAfterStagingOldCopy = true
        let stoppedAfterStage = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(stoppedAfterStage.data?.saved, false)
        XCTAssertEqual(stoppedAfterStage.data?.setAsideName, setAside1)
        XCTAssertEqual(stoppedAfterStage.data?.problemMessage, AndroidWording.backupFailedKeptAs(setAside1))
        let namesAfterStageStop = try FileManager.default.contentsOfDirectory(atPath: folder.dir.path)
        XCTAssertTrue(namesAfterStageStop.contains(setAside1), "Old copy must be visibly present under set-aside-1")
        XCTAssertFalse(namesAfterStageStop.contains { $0.contains(".replacing-") }, "Must never create hidden .replacing-* files")
        // Visible set-aside copy restores cleanly.
        let r1Dir = tempDir.appendingPathComponent("r2-a2-restore1", isDirectory: true)
        try FileManager.default.createDirectory(at: r1Dir, withIntermediateDirectories: true)
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: r1Dir.path, dbPath: r1Dir.appendingPathComponent("ring.db").path,
                sourcePath: folder.dir.appendingPathComponent(setAside1).path,
                timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
            ).data?.restored,
            true
        )
        // Next backup runs cleanly with NO hidden repair code needed!
        let nextAfterStage = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(nextAfterStage.data?.saved, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent(todayName).path))

        // Step B: Stop right after swapping & verifying new copy, right before deleting set-aside old copy.
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:15")!, value: 73)])
        }
        folder.stopBeforeDeletingSetAsideOldCopy = true
        let stoppedBeforeDelete = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t4,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(stoppedBeforeDelete.data?.saved, false)
        let namesBeforeDelete = try FileManager.default.contentsOfDirectory(atPath: folder.dir.path)
        XCTAssertTrue(namesBeforeDelete.contains(todayName))
        XCTAssertTrue(namesBeforeDelete.contains("ring-phone-2026-11-16.set-aside-2.db.gz"))
        XCTAssertFalse(namesBeforeDelete.contains { $0.contains(".replacing-") })
        // Both visible copies restore cleanly!
        let setAside2 = "ring-phone-2026-11-16.set-aside-2.db.gz"
        let bytesTodayBeforeNext = try Data(contentsOf: folder.dir.appendingPathComponent(todayName))
        let bytesSetAside2BeforeNext = try Data(contentsOf: folder.dir.appendingPathComponent(setAside2))

        // Gap 2 (8207379006): Run a backup right after Step B! Because the unrecorded new copy sits
        // under today's name, shared `PhoneBackupSave.check` answers `today_taken` ("again tomorrow",
        // matching iPhone) and deletes NOTHING — both copies stay intact and restore cleanly!
        let nextAfterBeforeDelete = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t4.addingTimeInterval(30),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(nextAfterBeforeDelete.data?.saved, false)
        XCTAssertEqual(nextAfterBeforeDelete.data?.problemCode, "today_taken")
        XCTAssertTrue(
            nextAfterBeforeDelete.data?.problemMessage?.lowercased().contains("tomorrow") == true,
            "Expected 'again tomorrow' wording on unrecorded today copy, got: \(String(describing: nextAfterBeforeDelete.data?.problemMessage))"
        )
        XCTAssertEqual(try Data(contentsOf: folder.dir.appendingPathComponent(todayName)), bytesTodayBeforeNext,
                       "Next backup after Step B must not modify or delete today's new copy")
        XCTAssertEqual(try Data(contentsOf: folder.dir.appendingPathComponent(setAside2)), bytesSetAside2BeforeNext,
                       "Next backup after Step B must not modify or delete set-aside-2")

        for (fileName, expect1015) in [(todayName, true), (setAside2, false)] {
            let dir = tempDir.appendingPathComponent("r2-a2-restore-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let restoreDB = dir.appendingPathComponent("ring.db").path
            XCTAssertEqual(
                AndroidBackupRuntime.restoreBackup(
                    storageDir: dir.path, dbPath: restoreDB,
                    sourcePath: folder.dir.appendingPathComponent(fileName).path,
                    timeZoneID: "America/Chicago", keyBytes: key, now: t4, sealer: sealer
                ).data?.restored,
                true,
                "Expected \(fileName) to restore cleanly"
            )
            let got1015 = try RingDatabase(path: restoreDB).connection
                .scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-16T10:15'")?.double
            if expect1015 {
                XCTAssertEqual(got1015, 73, "New copy at todayName must hold the 10:15 reading")
            } else {
                XCTAssertNil(got1015, "Earlier copy at set-aside-2 must hold the prior history without 10:15")
            }
        }

        // Step C (A4): Foreign file appears at todayName blocking rollback -> untouched foreign file,
        // old copy stays visible under set-aside-3, and failure message names set-aside-3!
        // Reset folder to one clean recorded copy first so replace path runs.
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.dir.path) where name != PhoneBackupFolder.markerName {
            try FileManager.default.removeItem(at: folder.dir.appendingPathComponent(name))
        }
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t4,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:25")!, value: 78)])
        }
        folder.blockRollbackWithForeignFileOnNextReplace = true
        let failedRollback = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t5,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(failedRollback.data?.saved, false)
        XCTAssertEqual(failedRollback.data?.setAsideName, setAside1)
        XCTAssertEqual(failedRollback.data?.problemMessage, AndroidWording.backupFailedKeptAs(setAside1))
        XCTAssertEqual(try Data(contentsOf: folder.dir.appendingPathComponent(todayName)), Data("foreign-file-appeared".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent(setAside1).path))
    }

    func testRound2Addition1ExtraBatteryOrSyncInOldCopySetsOldCopyAsideAndFooterAndRecordWordingHold() throws {
        // Addition 2 & 3 wording checks:
        XCTAssertEqual(
            AndroidWording.backupFooterOn,
            "Raavu saves a copy of this phone's ring history in this folder each time you tap Back up now, one file per day. A later copy takes the place of that day's earlier one only when it holds everything the earlier one has. Otherwise the earlier copy is kept. Raavu deletes nothing else in this folder. Each copy is locked with your backup password. If this folder belongs to an online drive, that drive's own app uploads the locked copies."
        )
        XCTAssertEqual(
            AndroidWording.backupRecordSaveFailed,
            "Today's backup was saved in your folder, but Raavu couldn't record it on this phone. Free up space if storage is full; another backup today won't delete that copy."
        )

        // Addition 1: Same readings and nights, but old copy has one extra battery reading (and sync run)
        // that the rebuilt DB lacks -> MUST set the old copy aside (trial import rowsAdded > 0)!
        let storage = tempDir.appendingPathComponent("r2-add1-battery", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r2-add1-battery-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x67, count: 32)
        let salt = Data(repeating: 0x68, count: 16)
        let t1 = fixedDate("2026-11-16T15:00:00Z")
        let t2 = fixedDate("2026-11-16T15:10:00Z")
        let folderUri = "content://test/r2-add1"

        // 1. Original DB has 1 hr sample, 1 night, AND 1 battery_log reading + 1 sync_runs row.
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 62)])
            try db.upsertSleep([
                SleepSession(
                    start: WallMinute(iso: "2026-11-15T23:00")!,
                    end: WallMinute(iso: "2026-11-16T07:00")!,
                    stages: []
                )
            ])
            try db.connection.execute(
                "INSERT INTO battery_log (ts, percent, charging, source) VALUES (?, ?, ?, ?)",
                [.text("2026-11-16T08:00"), .integer(84), .integer(0), .text("sync")]
            )
            try db.connection.execute(
                "INSERT INTO sync_runs (synced_at, battery, notes, status) VALUES (?, ?, ?, ?)",
                [.text("2026-11-16T08:00"), .integer(84), .text("morning"), .text("ok")]
            )
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )

        // 2. Rebuilt DB gets back the EXACT same reading and night (plus a newer 09:00 reading),
        //    but lacks the older battery reading and sync run!
        for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 62),
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 68),
            ])
            try db.upsertSleep([
                SleepSession(
                    start: WallMinute(iso: "2026-11-15T23:00")!,
                    end: WallMinute(iso: "2026-11-16T07:00")!,
                    stages: []
                )
            ])
        }

        let runAfterRebuild = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(runAfterRebuild.data?.saved, true)
        XCTAssertEqual(
            runAfterRebuild.data?.replacedOwnCopy,
            false,
            "Old copy holding an extra battery reading or sync run must NOT be replaced"
        )
        let keptOld = try XCTUnwrap(runAfterRebuild.data?.setAsideName, "Old copy with extra battery/sync must be set aside")

        // Restoring the set-aside copy brings back the battery reading and sync run!
        let restoreDir = tempDir.appendingPathComponent("r2-add1-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreDir, withIntermediateDirectories: true)
        let restoreDB = restoreDir.appendingPathComponent("ring.db").path
        let restored = AndroidBackupRuntime.restoreBackup(
            storageDir: restoreDir.path, dbPath: restoreDB,
            sourcePath: folder.dir.appendingPathComponent(keptOld).path,
            timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
        )
        XCTAssertEqual(restored.data?.restored, true)
        let batCount = try RingDatabase(path: restoreDB).connection.scalar("SELECT COUNT(*) FROM battery_log")?.int ?? 0
        let syncCount = try RingDatabase(path: restoreDB).connection.scalar("SELECT COUNT(*) FROM sync_runs")?.int ?? 0
        XCTAssertEqual(batCount, 1)
        XCTAssertEqual(syncCount, 1)
    }
}
