import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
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

    /// Point 3 (8311893258): Atomic no-overwrite file move for test folders using POSIX `link` +
    /// `unlink` so an occupied destination fails with `EEXIST` instead of being overwritten.
    private static func moveWithoutOverwrite(from src: URL, to dst: URL) throws {
        if link(src.path, dst.path) == 0 {
            if unlink(src.path) == 0 {
                return
            }
            let err = errno
            _ = unlink(dst.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        let err = errno
        if err == EEXIST {
            throw AndroidBackupFolderError.failed("destination_exists")
        }
        if err == ENOENT {
            throw AndroidBackupFolderError.failed("source_missing")
        }
        if err == EPERM || err == EOPNOTSUPP || err == EXDEV {
            guard !FileManager.default.fileExists(atPath: dst.path) else {
                throw AndroidBackupFolderError.failed("destination_exists")
            }
            try FileManager.default.moveItem(at: src, to: dst)
            return
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
    }

    /// Local-directory `AndroidVerifiedReplaceFolderAccess` implementation mirroring
    /// `SafBackupFolderBridge`'s visible set-aside staging, Point B verification, and no-overwrite semantics.
    private final class TestFolderAccess: AndroidVerifiedReplaceFolderAccess {
        let dir: URL
        var onBeforeStageMove: ((String) -> Void)?
        var onAfterStage: ((String) -> Void)?
        var forceBadDigestOnNextTemp = false
        var tamperTargetBeforeReplace: String?
        var mutateNextRenameTo: String?
        var replaceRenamedTargetWithForeignFile: (target: String, bytes: Data)?
        var failNextRenameToWithForeignFile: (target: String, bytes: Data)?
        var mutateNextReplaceTarget: String?
        var stopAfterStagingOldCopy = false
        var stopBeforeDeletingSetAsideOldCopy = false
        var blockRollbackWithForeignFileOnNextReplace = false
        var staleSizeOverride: [String: Int64] = [:]
        var failSizeOf: Set<String> = []
        var failDigestOf: Set<String> = []
        var failAllLists = false
        var armFailListOnNextRenameOrReplace = false
        var failNextRollbackRenameAfterMovingBack = false
        var loseRollbackReplyInReplace = false
        var corruptSetAsideAfterStageFailInReplace = false
        var stageRenameFailsWithForeignAtToday: Data?
        var stageRenameFailsWithStaleTodayListing = false
        var renameToSetAsideFailsAfterMoving: (setAside: String, foreignAtToday: Data?, staleTodayListing: Bool)?
        var staleExtraListedNames: [ListedBackup] = []
        private var expectedNewDigest: String?
        private var expectedNewBytes: Int64 = -1
        private var setAsideNames: [String] = []
        private struct FileKey: Equatable {
            let dev: UInt64
            let ino: UInt64
        }
        private struct TrackedEntry {
            let key: FileKey
            let createdByThisRun: Bool
            let expectedSize: Int64?
            let expectedDigest: String?
        }
        private var runFileKeys: [String: TrackedEntry] = [:]
        private var lastRenamedTargetName: String?
        private var lastRenamedFileKey: FileKey?
        var frozenListingSnapshot: [ListedBackup]?
        var freezeListingBeforeNextRename = false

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
            // Round 4 A1/A6: Per-run handle map starts fresh at the start of each backup run.
            runFileKeys.removeAll()
            lastRenamedTargetName = nil
            lastRenamedFileKey = nil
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
            if failAllLists {
                throw AndroidBackupFolderError.failed("list_failed")
            }
            if let frozen = frozenListingSnapshot {
                return frozen
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            var out = names.map { name -> ListedBackup in
                let path = url(name).path
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue,
                      let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                      let sz = attrs[.size] as? NSNumber else {
                    return ListedBackup(name: name, bytes: nil)
                }
                let reported = staleSizeOverride[name] ?? sz.int64Value
                return ListedBackup(name: name, bytes: reported)
            }
            for extra in staleExtraListedNames where !out.contains(where: { $0.name == extra.name }) {
                out.append(extra)
            }
            return out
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
            let dg = try? PhoneBackupSave.fileDigest(at: target)
            if let key = fileKey(at: target) {
                runFileKeys[name] = TrackedEntry(key: key, createdByThisRun: true, expectedSize: Int64(contents.count), expectedDigest: dg)
            }
        }

        func copy(localFile path: String, to name: String) throws {
            let target = url(name)
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw AndroidBackupFolderError.failed("exists")
            }
            let srcURL = URL(fileURLWithPath: path)
            let sz = (try? Data(contentsOf: srcURL)).map { Int64($0.count) }
            let dg = try? PhoneBackupSave.fileDigest(at: srcURL)
            try FileManager.default.copyItem(at: srcURL, to: target)
            if let key = fileKey(at: target) {
                runFileKeys[name] = TrackedEntry(key: key, createdByThisRun: true, expectedSize: sz, expectedDigest: dg)
            }
        }

        func rename(_ from: String, to: String) throws {
            if armFailListOnNextRenameOrReplace {
                armFailListOnNextRenameOrReplace = false
                failAllLists = true
            }
            if freezeListingBeforeNextRename {
                freezeListingBeforeNextRename = false
                frozenListingSnapshot = try? list()
            }
            lastRenamedTargetName = nil
            lastRenamedFileKey = nil
            let src = url(from)
            let dst = url(to)
            if let failSetAside = renameToSetAsideFailsAfterMoving, failSetAside.setAside == to {
                renameToSetAsideFailsAfterMoving = nil
                guard !FileManager.default.fileExists(atPath: dst.path) else {
                    throw AndroidBackupFolderError.failed("exists")
                }
                let oldSize = (try? FileManager.default.attributesOfItem(atPath: src.path)[.size] as? NSNumber)?.int64Value
                try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: src, to: dst)
                if let foreign = failSetAside.foreignAtToday {
                    try foreign.write(to: src, options: .atomic)
                } else if failSetAside.staleTodayListing {
                    staleExtraListedNames.append(ListedBackup(name: from, bytes: oldSize))
                }
                throw AndroidBackupFolderError.failed("rename_failed")
            }
            if let foreign = failNextRenameToWithForeignFile, foreign.target == to {
                failNextRenameToWithForeignFile = nil
                try foreign.bytes.write(to: dst, options: .atomic)
                throw AndroidBackupFolderError.failed("destination_exists")
            }
            guard !FileManager.default.fileExists(atPath: dst.path) else {
                throw AndroidBackupFolderError.failed("exists")
            }
            let tracked = runFileKeys[from]
            if let tracked, fileKey(at: src) != tracked.key {
                throw AndroidBackupFolderError.failed("source_handle_mismatch")
            }
            if let tracked, tracked.createdByThisRun,
               let wantSz = tracked.expectedSize, let wantDg = tracked.expectedDigest, !wantDg.isEmpty {
                let liveBytes = try? Data(contentsOf: src)
                let liveDg = try? PhoneBackupSave.fileDigest(at: src)
                guard let liveBytes, Int64(liveBytes.count) == wantSz, liveDg == wantDg else {
                    throw AndroidBackupFolderError.failed("new_file_mismatch")
                }
            }
            try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: src, to: dst)
            runFileKeys.removeValue(forKey: from)
            let movedKey = fileKey(at: dst) ?? tracked?.key
            let createdByRun = tracked?.createdByThisRun == true
            if let movedKey {
                runFileKeys[to] = TrackedEntry(
                    key: movedKey,
                    createdByThisRun: createdByRun,
                    expectedSize: tracked?.expectedSize,
                    expectedDigest: tracked?.expectedDigest
                )
            }
            if createdByRun {
                lastRenamedTargetName = to
                lastRenamedFileKey = movedKey
            }
            if failNextRollbackRenameAfterMovingBack && from.contains(".set-aside-") {
                failNextRollbackRenameAfterMovingBack = false
                throw AndroidBackupFolderError.failed("rollback_reply_lost")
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
            try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: target, to: url(abortedName))
            runFileKeys.removeValue(forKey: name)
            if let k = fileKey(at: url(abortedName)) {
                runFileKeys[abortedName] = TrackedEntry(key: k, createdByThisRun: true, expectedSize: nil, expectedDigest: nil)
            }
        }

        func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
            guard !expectedDigest.isEmpty,
                  name.hasPrefix("."),
                  name.hasSuffix(".tmp"),
                  let tracked = runFileKeys[name],
                  tracked.createdByThisRun else {
                throw AndroidBackupFolderError.failed("not_own_temp")
            }
            let target = url(name)
            guard FileManager.default.fileExists(atPath: target.path) else {
                runFileKeys.removeValue(forKey: name)
                return
            }
            guard fileKey(at: target) == tracked.key else {
                throw AndroidBackupFolderError.failed("foreign_file")
            }
            guard (try? PhoneBackupSave.fileDigest(at: target)) == expectedDigest else {
                throw AndroidBackupFolderError.failed("digest_mismatch")
            }
            try FileManager.default.removeItem(at: target)
            runFileKeys.removeValue(forKey: name)
        }

        func replace(_ name: String, with from: String, expecting digest: String) throws {
            if armFailListOnNextRenameOrReplace {
                armFailListOnNextRenameOrReplace = false
                failAllLists = true
            }
            let dst = url(name)
            let src = url(from)
            // Final check Point 1: Verify temporary copy FIRST, then fresh listing/set-aside slot,
            // then read today's file LAST (size + digest) right before moveItem with nothing in between.
            if let wantNewDigest = expectedNewDigest, expectedNewBytes > 0 {
                let srcBytes = try Data(contentsOf: src)
                let srcDigest = try PhoneBackupSave.fileDigest(at: src)
                guard Int64(srcBytes.count) == expectedNewBytes, srcDigest == wantNewDigest else {
                    throw AndroidBackupFolderError.failed("new_file_mismatch")
                }
            }
            let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            guard let setAsideName = setAsideNames.first(where: { !existing.contains($0) && !existing.contains(".\($0).icloud") }) else {
                throw AndroidBackupFolderError.failed("no_set_aside_name")
            }
            if let tamper = tamperTargetBeforeReplace, tamper == name {
                tamperTargetBeforeReplace = nil
                try Data("tampered-in-between".utf8).write(to: dst, options: .atomic)
            }
            let oldBytesData = try Data(contentsOf: dst)
            let oldSize = Int64(oldBytesData.count)
            guard try PhoneBackupSave.fileDigest(at: dst) == digest else {
                throw PhoneBackupFileChanged()
            }
            let setAsideURL = url(setAsideName)
            onBeforeStageMove?(setAsideName)
            do {
                try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: dst, to: setAsideURL)
            } catch {
                throw AndroidBackupFolderError.failed("stage_rename_failed")
            }
            runFileKeys.removeValue(forKey: name)
            if let stagedKey = fileKey(at: setAsideURL) {
                runFileKeys[setAsideName] = TrackedEntry(key: stagedKey, createdByThisRun: false, expectedSize: nil, expectedDigest: nil)
            }
            onAfterStage?(setAsideName)
            if corruptSetAsideAfterStageFailInReplace {
                corruptSetAsideAfterStageFailInReplace = false
                var bytes = try Data(contentsOf: setAsideURL)
                if !bytes.isEmpty { bytes[bytes.count - 1] ^= 0x77 }
                try bytes.write(to: setAsideURL, options: .atomic)
                throw AndroidBackupFolderError.failed("kept_as:\(setAsideName)")
            }
            if let foreign = stageRenameFailsWithForeignAtToday {
                stageRenameFailsWithForeignAtToday = nil
                try foreign.write(to: dst, options: .atomic)
                // Mirrors SafBackupFolderBridge returning "stage_rename_failed" (no kept_as:) when
                // something still shows under today's name after moving the old copy.
                throw AndroidBackupFolderError.failed("stage_rename_failed")
            }
            if stageRenameFailsWithStaleTodayListing {
                stageRenameFailsWithStaleTodayListing = false
                staleExtraListedNames.append(ListedBackup(name: name, bytes: oldSize))
                throw AndroidBackupFolderError.failed("stage_rename_failed")
            }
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
                guard !FileManager.default.fileExists(atPath: dst.path) else {
                    throw AndroidBackupFolderError.failed("kept_as:\(setAsideName)")
                }
                // Point 2 (8311893258): Re-read temporary copy right before moving it into dst.
                if let wantNewDigest = expectedNewDigest, expectedNewBytes > 0 {
                    let preSwapBytes = try Data(contentsOf: src)
                    let preSwapDigest = try PhoneBackupSave.fileDigest(at: src)
                    guard Int64(preSwapBytes.count) == expectedNewBytes, preSwapDigest == wantNewDigest else {
                        throw AndroidBackupFolderError.failed("new_file_mismatch")
                    }
                }
                try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: src, to: dst)
                runFileKeys.removeValue(forKey: from)
                if let newKey = fileKey(at: dst) {
                    runFileKeys[name] = TrackedEntry(key: newKey, createdByThisRun: true, expectedSize: expectedNewBytes, expectedDigest: expectedNewDigest)
                }
                if let mut = mutateNextReplaceTarget, mut == name {
                    mutateNextReplaceTarget = nil
                    var bytes = try Data(contentsOf: dst)
                    if !bytes.isEmpty { bytes[bytes.count - 1] ^= 0x3C }
                    try bytes.write(to: dst, options: .atomic)
                }
                if let wantNewDigest = expectedNewDigest, expectedNewBytes > 0 {
                    // Stream bytes directly like SafBackupFolderBridge.streamSizeAndDigest (not cached sizeOf).
                    let liveBytes = try Data(contentsOf: dst)
                    let liveDigest = try PhoneBackupSave.fileDigest(at: dst)
                    guard Int64(liveBytes.count) == expectedNewBytes, liveDigest == wantNewDigest else {
                        try? FileManager.default.removeItem(at: dst)
                        runFileKeys.removeValue(forKey: name)
                        if !FileManager.default.fileExists(atPath: dst.path) {
                            try? BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: setAsideURL, to: dst)
                            if let backKey = fileKey(at: dst) {
                                runFileKeys.removeValue(forKey: setAsideName)
                                runFileKeys[name] = TrackedEntry(key: backKey, createdByThisRun: false, expectedSize: nil, expectedDigest: nil)
                            }
                        }
                        if loseRollbackReplyInReplace {
                            loseRollbackReplyInReplace = false
                            throw AndroidBackupFolderError.failed("kept_as:\(setAsideName)")
                        }
                        throw AndroidBackupFolderError.failed("final_verify_failed")
                    }
                }
            } catch {
                if !FileManager.default.fileExists(atPath: dst.path),
                   FileManager.default.fileExists(atPath: setAsideURL.path) {
                    try? BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: setAsideURL, to: dst)
                    if let backKey = fileKey(at: dst) {
                        runFileKeys.removeValue(forKey: setAsideName)
                        runFileKeys[name] = TrackedEntry(key: backKey, createdByThisRun: false, expectedSize: nil, expectedDigest: nil)
                    }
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
                runFileKeys.removeValue(forKey: setAsideName)
            }
        }

        func size(of name: String) throws -> Int64 {
            if failSizeOf.contains(name) {
                throw AndroidBackupFolderError.failed("size_failed")
            }
            if let override = staleSizeOverride[name] {
                return override
            }
            // Round 4 A2/A6: Count bytes by reading the file directly rather than trusting metadata.
            let data = try Data(contentsOf: url(name))
            return Int64(data.count)
        }

        func digest(of name: String) throws -> String {
            if failDigestOf.contains(name) {
                throw AndroidBackupFolderError.failed("digest_failed")
            }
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

        // Add one reading to DB, then tamper the existing file right during replace -> under
        // Extra-round Point 1, a file that changed DURING the backup is left alone (not set aside,
        // not saved, only this run's own temp file deleted, backupFailedEarlierCopyUnchecked shown).
        let db = try RingDatabase(path: dbPath)
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:05")!, value: 74)])
        folder.tamperTargetBeforeReplace = "ring-phone-2026-11-16.db.gz"
        let run3 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: now.addingTimeInterval(120),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(run3.data?.saved, false)
        XCTAssertNil(run3.data?.setAsideName)
        XCTAssertEqual(run3.data?.problemCode, "not_saved")
        XCTAssertEqual(run3.data?.problemMessage, AndroidWording.backupFailedEarlierCopyUnchecked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent("ring-phone-2026-11-16.set-aside-1.db.gz").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupFileURL.path))
        let folderFilesAfterTamper = try FileManager.default.contentsOfDirectory(atPath: folder.dir.path)
        XCTAssertFalse(folderFilesAfterTamper.contains { $0.hasPrefix(".") && $0.hasSuffix(".tmp") })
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
            "Raavu saves a copy of this phone's ring history in this folder each time you tap Back up now, one file per day. A later copy takes the place of that day's earlier one only when it holds everything the earlier one has. Otherwise the earlier copy is kept. Raavu deletes no other backup in this folder. Each copy is locked with your backup password. Raavu doesn't upload the copies. To be ready for a lost or broken phone, copy all the files in the folder to a computer or another safe place yourself, and keep every backup password you used for them."
        )
        XCTAssertEqual(
            AndroidWording.backupRecordSaveFailed,
            "The backup was saved in your folder, but Raavu couldn't record it on this phone. Free up space if storage is full. Later backups won't delete that copy."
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

    // MARK: - Round 3 of 5 tests (comments 8209695864 & 8209721768)

    /// Point 1: Missing trailing sleep stage (last 160 min omitted), missing middle stage, or changed
    /// stage on the same night must keep the earlier backup visibly set aside so Restore recovers all
    /// three stages; unchanged night+stages plus new readings still replaces in place (one file).
    func testRound3Point1MissingOrChangedSleepStageKeepsOldCopyAndUnchangedNightReplacesInPlace() throws {
        let sealer = makeTestSealer()
        let key = Data(repeating: 0x71, count: 32)
        let salt = Data(repeating: 0x72, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:20:00Z")
        let t3 = fixedDate("2026-11-16T14:40:00Z")
        let todayName = "ring-phone-2026-11-16.db.gz"
        let nightStart = WallMinute(iso: "2026-11-15T23:00")!
        let nightEnd = WallMinute(iso: "2026-11-16T06:00")!
        let stage1 = RingStore.SleepStage(start: WallMinute(iso: "2026-11-15T23:00")!, stage: "deep", minutes: 120)
        let stage2 = RingStore.SleepStage(start: WallMinute(iso: "2026-11-16T01:00")!, stage: "light", minutes: 140)
        let stage3 = RingStore.SleepStage(start: WallMinute(iso: "2026-11-16T03:20")!, stage: "rem", minutes: 160)
        let fullStages = [stage1, stage2, stage3]

        func assertStageSetAside(
            label: String,
            secondStages: [RingStore.SleepStage]
        ) throws {
            let storage = tempDir.appendingPathComponent("r3-p1-\(label)", isDirectory: true)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            let dbPath = storage.appendingPathComponent("ring.db").path
            let folder = try TestFolderAccess(tempDir.appendingPathComponent("r3-p1-\(label)-folder", isDirectory: true))
            let folderUri = "content://test/r3-p1-\(label)"

            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
                try db.upsertSleep([SleepSession(start: nightStart, end: nightEnd, stages: fullStages)])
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

            // Re-record the same 23:00-06:00 night with missing/changed stage.
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSleep([SleepSession(start: nightStart, end: nightEnd, stages: secondStages)])
            }
            let second = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
                folderAccess: folder, sealer: sealer
            )
            XCTAssertEqual(second.data?.saved, true, "\(label): backup must succeed")
            XCTAssertEqual(second.data?.replacedOwnCopy, false, "\(label): missing/changed sleep stage must NOT replace earlier copy")
            let setAside = try XCTUnwrap(second.data?.setAsideName, "\(label): old copy must be visibly set aside")
            XCTAssertEqual(
                second.data?.statusMessage,
                "An earlier backup was kept as \(setAside), and the new copy was saved."
            )

            // Restoring the set-aside copy must bring back all three original stages!
            let restoreDir = tempDir.appendingPathComponent("r3-p1-\(label)-restore", isDirectory: true)
            try FileManager.default.createDirectory(at: restoreDir, withIntermediateDirectories: true)
            let restoreDB = restoreDir.appendingPathComponent("ring.db").path
            XCTAssertEqual(
                AndroidBackupRuntime.restoreBackup(
                    storageDir: restoreDir.path, dbPath: restoreDB,
                    sourcePath: folder.dir.appendingPathComponent(setAside).path,
                    timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
                ).data?.restored,
                true
            )
            let rows = try RingDatabase(path: restoreDB).connection.query(
                "SELECT ts, stage, minutes FROM sleep_stages WHERE session='2026-11-15T23:00' ORDER BY ts"
            )
            XCTAssertEqual(rows.count, 3, "\(label): restored earlier copy must have all 3 stages")
            XCTAssertEqual(rows.map { "\($0[0].string ?? ""):\($0[1].string ?? ""):\($0[2].int ?? 0)" }, [
                "2026-11-15T23:00:deep:120",
                "2026-11-16T01:00:light:140",
                "2026-11-16T03:20:rem:160",
            ])
        }

        // 1a. Last 160 minutes (03:20 stage) omitted on second read of the same night.
        try assertStageSetAside(label: "missing-last-160m", secondStages: [stage1, stage2])
        // 1b. Middle stage (01:00 stage) missing on second read of the same night.
        try assertStageSetAside(label: "missing-middle", secondStages: [stage1, stage3])
        // 1c. Stage type changed on same timestamp (01:00 light -> deep).
        try assertStageSetAside(
            label: "changed-stage",
            secondStages: [stage1, RingStore.SleepStage(start: stage2.start, stage: "deep", minutes: 140), stage3]
        )

        // 1d. Normal same-day backup with the same night and all 3 stages unchanged + new HR reading -> 1 file!
        let storageOk = tempDir.appendingPathComponent("r3-p1-unchanged", isDirectory: true)
        try FileManager.default.createDirectory(at: storageOk, withIntermediateDirectories: true)
        let dbOk = storageOk.appendingPathComponent("ring.db").path
        let folderOk = try TestFolderAccess(tempDir.appendingPathComponent("r3-p1-unchanged-folder", isDirectory: true))
        let uriOk = "content://test/r3-p1-unchanged"
        do {
            let db = try RingDatabase(path: dbOk)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            try db.upsertSleep([SleepSession(start: nightStart, end: nightEnd, stages: fullStages)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storageOk.path, dbPath: dbOk,
                folderUri: uriOk, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folderOk
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storageOk.path, dbPath: dbOk, expectedFolderUri: uriOk,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
                folderAccess: folderOk, sealer: sealer
            ).data?.saved,
            true
        )
        do {
            let db = try RingDatabase(path: dbOk)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 72)])
            try db.upsertSleep([SleepSession(start: nightStart, end: nightEnd, stages: fullStages)])
        }
        let growth = AndroidBackupRuntime.runBackup(
            storageDir: storageOk.path, dbPath: dbOk, expectedFolderUri: uriOk,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: folderOk, sealer: sealer
        )
        XCTAssertEqual(growth.data?.saved, true)
        XCTAssertEqual(growth.data?.replacedOwnCopy, true, "Unchanged night+stages plus new readings must replace in place")
        XCTAssertNil(growth.data?.setAsideName)
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: folderOk.dir.path)),
            Set([PhoneBackupFolder.markerName, todayName])
        )
    }

    /// Point 2: Provider returns a stale/old size after the rename, and in a second case fails the
    /// size query entirely: saved, Last backup is new, file restores, and another backup right after
    /// works — across ALL THREE ways (first copy, set-aside, and replace).
    func testRound3Point2StaleOrFailingSizeAfterRenameStillSavesAndAllowsNextBackupOnAllThreeWays() throws {
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0x81, count: 32)
        let salt1 = Data(repeating: 0x82, count: 16)
        let key2 = Data(repeating: 0x83, count: 32)
        let salt2 = Data(repeating: 0x84, count: 16)
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"

        for (modeLabel, failInsteadOfStale) in [("stale-size", false), ("fail-size", true)] {
            let storage = tempDir.appendingPathComponent("r3-p2-\(modeLabel)", isDirectory: true)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            let dbPath = storage.appendingPathComponent("ring.db").path
            let folder = try TestFolderAccess(tempDir.appendingPathComponent("r3-p2-\(modeLabel)-folder", isDirectory: true))
            let folderUri = "content://test/r3-p2-\(modeLabel)"
            let t1 = fixedDate("2026-11-16T14:00:00Z")
            let t2 = fixedDate("2026-11-16T14:10:00Z")
            let t3 = fixedDate("2026-11-16T14:20:00Z")
            let t4 = fixedDate("2026-11-16T14:30:00Z")
            let t5 = fixedDate("2026-11-16T14:40:00Z")
            let t6 = fixedDate("2026-11-16T14:50:00Z")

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

            // Way 1 (first copy of day): size(of: todayName) returns stale 14 bytes or throws!
            if failInsteadOfStale {
                folder.failSizeOf = [todayName]
            } else {
                folder.staleSizeOverride = [todayName: 14]
            }
            let w1 = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            )
            folder.failSizeOf = []
            folder.staleSizeOverride = [:]
            XCTAssertEqual(w1.data?.saved, true, "\(modeLabel) Way 1 must still save when digest matches")
            XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t1)
            let r1Dir = tempDir.appendingPathComponent("r3-p2-\(modeLabel)-r1", isDirectory: true)
            try FileManager.default.createDirectory(at: r1Dir, withIntermediateDirectories: true)
            XCTAssertEqual(
                AndroidBackupRuntime.restoreBackup(
                    storageDir: r1Dir.path, dbPath: r1Dir.appendingPathComponent("ring.db").path,
                    sourcePath: folder.dir.appendingPathComponent(todayName).path,
                    timeZoneID: "America/Chicago", keyBytes: key1, now: t1, sealer: sealer
                ).data?.restored,
                true
            )
            // Another backup right after Way 1 works cleanly!
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:15")!, value: 64)])
            }
            let w1Follow = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
                folderAccess: folder, sealer: sealer
            )
            XCTAssertEqual(w1Follow.data?.saved, true, "\(modeLabel) follow-up after Way 1 must succeed")
            XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t2)

            // Way 3 (replace path): normal growth, provider returns stale old size or fails size(of: todayName) after replace!
            let oldRealSize = Int64((try Data(contentsOf: folder.dir.appendingPathComponent(todayName))).count)
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:30")!, value: 68)])
            }
            // Only tamper size(of: todayName) — keep list() returning real size for check/isOwnCopy,
            // so size(of: todayName) returns stale oldRealSize (or throws) after replace!
            let way3Access = AndroidBackupFolderBridge(
                list: { try folder.list() },
                readMarker: { folder.readMarker(listed: $0) },
                create: { try folder.create($0, contents: $1) },
                copy: { try folder.copy(localFile: $0, to: $1) },
                rename: { try folder.rename($0, to: $1) },
                replace: { try folder.replace($0, with: $1, expecting: $2) },
                size: { name in
                    if name == todayName {
                        if failInsteadOfStale { throw AndroidBackupFolderError.failed("size_failed") }
                        return oldRealSize
                    }
                    return try folder.size(of: name)
                },
                digest: { try folder.digest(of: $0) }
            )
            final class Way3ForwardingAccess: AndroidVerifiedReplaceFolderAccess {
                let inner: TestFolderAccess
                let bridge: AndroidBackupFolderBridge
                init(_ inner: TestFolderAccess, _ bridge: AndroidBackupFolderBridge) {
                    self.inner = inner; self.bridge = bridge
                }
                func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
                    inner.setExpectedNewCopy(digest: digest, bytes: bytes, setAsideNames: setAsideNames)
                }
                func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
                    try inner.copyToLocalFile(name, toPath: destPath, maxBytes: maxBytes)
                }
                func moveOwnRenamedAside(_ name: String) throws { try inner.moveOwnRenamedAside(name) }
                func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
                    try inner.deleteOwnTemp(name, expectedDigest: expectedDigest)
                }
                func list() throws -> [ListedBackup] { try bridge.list() }
                func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { bridge.readMarker(listed: listed) }
                func create(_ name: String, contents: Data) throws { try bridge.create(name, contents: contents) }
                func copy(localFile path: String, to name: String) throws { try bridge.copy(localFile: path, to: name) }
                func rename(_ from: String, to: String) throws { try bridge.rename(from, to: to) }
                func replace(_ name: String, with from: String, expecting digest: String) throws {
                    try bridge.replace(name, with: from, expecting: digest)
                }
                func size(of name: String) throws -> Int64 { try bridge.size(of: name) }
                func digest(of name: String) throws -> String { try bridge.digest(of: name) }
            }
            let w3 = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t3,
                folderAccess: Way3ForwardingAccess(folder, way3Access), sealer: sealer
            )
            XCTAssertEqual(w3.data?.saved, true, "\(modeLabel) Way 3 must NOT fail after deleting old copy")
            XCTAssertEqual(w3.data?.replacedOwnCopy, true)
            XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t3)
            let r3Dir = tempDir.appendingPathComponent("r3-p2-\(modeLabel)-r3", isDirectory: true)
            try FileManager.default.createDirectory(at: r3Dir, withIntermediateDirectories: true)
            let r3DB = r3Dir.appendingPathComponent("ring.db").path
            XCTAssertEqual(
                AndroidBackupRuntime.restoreBackup(
                    storageDir: r3Dir.path, dbPath: r3DB,
                    sourcePath: folder.dir.appendingPathComponent(todayName).path,
                    timeZoneID: "America/Chicago", keyBytes: key1, now: t3, sealer: sealer
                ).data?.restored,
                true
            )
            XCTAssertEqual(
                try RingDatabase(path: r3DB).connection.scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-16T08:30'")?.double,
                68
            )
            // Another backup right after Way 3 works cleanly!
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:45")!, value: 70)])
            }
            let w3Follow = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t4,
                folderAccess: folder, sealer: sealer
            )
            XCTAssertEqual(w3Follow.data?.saved, true, "\(modeLabel) follow-up after Way 3 must succeed")
            XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t4)

            // Way 2 (set-aside path via new password): provider returns stale size or fails size(of: todayName & setAside1)!
            let oldSizeBeforeWay2 = Int64((try Data(contentsOf: folder.dir.appendingPathComponent(todayName))).count)
            let way2Access = AndroidBackupFolderBridge(
                list: { try folder.list() },
                readMarker: { folder.readMarker(listed: $0) },
                create: { try folder.create($0, contents: $1) },
                copy: { try folder.copy(localFile: $0, to: $1) },
                rename: { try folder.rename($0, to: $1) },
                replace: { try folder.replace($0, with: $1, expecting: $2) },
                size: { name in
                    if name == todayName || name == setAside1 {
                        if failInsteadOfStale { throw AndroidBackupFolderError.failed("size_failed") }
                        return oldSizeBeforeWay2 + 777
                    }
                    return try folder.size(of: name)
                },
                digest: { try folder.digest(of: $0) }
            )
            let w2 = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t5,
                folderAccess: Way3ForwardingAccess(folder, way2Access), sealer: sealer
            )
            XCTAssertEqual(w2.data?.saved, true, "\(modeLabel) Way 2 must still save when digest matches")
            XCTAssertEqual(w2.data?.setAsideName, setAside1)
            XCTAssertEqual(w2.data?.statusMessage, "An earlier backup was kept as \(setAside1), and the new copy was saved.")
            XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t5)
            let r2Dir = tempDir.appendingPathComponent("r3-p2-\(modeLabel)-r2", isDirectory: true)
            try FileManager.default.createDirectory(at: r2Dir, withIntermediateDirectories: true)
            XCTAssertEqual(
                AndroidBackupRuntime.restoreBackup(
                    storageDir: r2Dir.path, dbPath: r2Dir.appendingPathComponent("ring.db").path,
                    sourcePath: folder.dir.appendingPathComponent(todayName).path,
                    timeZoneID: "America/Chicago", keyBytes: key2, now: t5, sealer: sealer
                ).data?.restored,
                true
            )
            // Another backup right after Way 2 works cleanly!
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 75)])
            }
            let w2Follow = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t6,
                folderAccess: folder, sealer: sealer
            )
            XCTAssertEqual(w2Follow.data?.saved, true, "\(modeLabel) follow-up after Way 2 must succeed")
            XCTAssertEqual(w2Follow.data?.replacedOwnCopy, true)
            XCTAssertEqual(AndroidBackupStore.read(storageDir: storage.path).state.lastBackupAt, t6)
        }
    }

    /// Point 3 (all 5 exact wording cases, including 1-byte corruption during set-aside move with both
    /// a new password and a rebuilt history, lost rollback reply, failed listing, and Addition 8209721768
    /// learning the set-aside name when a foreign file or stale listing shows under today's name on
    /// BOTH replacement and set-aside ways).
    func testRound3Point3AndAdditionExactFiveWordingCasesAndLearningSetAsideName() throws {
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0x91, count: 32)
        let salt1 = Data(repeating: 0x92, count: 16)
        let key2 = Data(repeating: 0x93, count: 32)
        let salt2 = Data(repeating: 0x94, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:10:00Z")
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        let uncheckedSavedText =
            "The new copy was saved. Raavu tried to keep the earlier backup as \(setAside1) but couldn't check it, so it may not open."
        let uncheckedFailedText =
            "The new backup couldn't be saved, and Raavu couldn't check the earlier copy. Leave the files in your backups folder as they are."

        func setupOneBackup(_ label: String) throws -> (storage: URL, dbPath: String, folder: TestFolderAccess, uri: String) {
            let storage = tempDir.appendingPathComponent("r3-p3-\(label)", isDirectory: true)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            let dbPath = storage.appendingPathComponent("ring.db").path
            let folder = try TestFolderAccess(tempDir.appendingPathComponent("r3-p3-\(label)-folder", isDirectory: true))
            let uri = "content://test/r3-p3-\(label)"
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            }
            XCTAssertEqual(
                AndroidBackupRuntime.checkAndSelectFolder(
                    storageDir: storage.path, dbPath: dbPath,
                    folderUri: uri, folderName: "Backups",
                    timeZoneID: "America/Chicago", now: t1, folderAccess: folder
                ).data?.accepted,
                true
            )
            XCTAssertEqual(
                AndroidBackupRuntime.runBackup(
                    storageDir: storage.path, dbPath: dbPath, expectedFolderUri: uri,
                    timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                    keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                    folderAccess: folder, sealer: sealer
                ).data?.saved,
                true
            )
            return (storage, dbPath, folder, uri)
        }

        // Case 3.1: Saved, set-aside digest matches recorded digest -> "An earlier backup was kept as ..., and the new copy was saved."
        do {
            let env = try setupOneBackup("case1-kept")
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, true)
            XCTAssertEqual(res.data?.statusMessage, "An earlier backup was kept as \(setAside1), and the new copy was saved.")
        }

        // Case 3.2a: Saved, 1 byte corrupted while moving old copy to set-aside with a NEW PASSWORD ->
        // new copy STILL saved, statusMessage is the exact unchecked warning (NEVER "kept")!
        do {
            let env = try setupOneBackup("case2a-corrupt-newpw")
            env.folder.mutateNextRenameTo = setAside1
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, true, "New copy is still saved when old copy was damaged by move")
            XCTAssertEqual(res.data?.statusMessage, uncheckedSavedText)
            XCTAssertFalse(res.data?.statusMessage?.lowercased().contains("kept") == true)
            XCTAssertEqual(AndroidBackupStore.read(storageDir: env.storage.path).state.lastBackupAt, t2)
        }

        // Case 3.2b: Saved, 1 byte corrupted while moving old copy to set-aside with a REBUILT HISTORY ->
        // exact unchecked warning (NEVER "kept")!
        do {
            let env = try setupOneBackup("case2b-corrupt-rebuilt")
            for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: env.dbPath + suffix) }
            do {
                let db = try RingDatabase(path: env.dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 74)])
            }
            env.folder.mutateNextRenameTo = setAside1
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, true)
            XCTAssertEqual(res.data?.statusMessage, uncheckedSavedText)
            XCTAssertFalse(res.data?.statusMessage?.lowercased().contains("kept") == true)
        }

        // Case 3.2c: Saved, set-aside file can't be read afterwards (digest throws) -> exact unchecked warning!
        do {
            let env = try setupOneBackup("case2c-unreadable-setaside")
            env.folder.failDigestOf = [setAside1]
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, true)
            XCTAssertEqual(res.data?.statusMessage, uncheckedSavedText)
        }

        // Case 3.3: Not saved, set-aside file is listed and its digest matches recorded -> backupFailedKeptAs!
        do {
            let env = try setupOneBackup("case3-failed-kept")
            do {
                let db = try RingDatabase(path: env.dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:30")!, value: 66)])
            }
            env.folder.stopAfterStagingOldCopy = true
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, false)
            XCTAssertEqual(res.data?.setAsideName, setAside1)
            XCTAssertEqual(
                res.data?.problemMessage,
                "The new backup couldn't be saved. Your earlier backup is still safe as \(setAside1) in your backups folder."
            )
        }

        // Case 3.4a (Way 2) & Case 3.4b (Way 3): Not saved, old copy moved back under today's name
        // even though rollback's reply was LOST -> normal "not saved" WITHOUT a set-aside name!
        do {
            let env = try setupOneBackup("case4a-lost-rollback-way2")
            env.folder.mutateNextRenameTo = todayName
            env.folder.failNextRollbackRenameAfterMovingBack = true
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, false)
            XCTAssertNil(res.data?.setAsideName, "Must NOT name missing set-aside file when original is back under today's name")
            XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupProblem(.notSaved))
            XCTAssertFalse(FileManager.default.fileExists(atPath: env.folder.dir.appendingPathComponent(setAside1).path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: env.folder.dir.appendingPathComponent(todayName).path))
        }
        do {
            let env = try setupOneBackup("case4b-lost-rollback-way3")
            do {
                let db = try RingDatabase(path: env.dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:30")!, value: 66)])
            }
            env.folder.mutateNextReplaceTarget = todayName
            env.folder.loseRollbackReplyInReplace = true
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, false)
            XCTAssertNil(res.data?.setAsideName, "Way 3 lost rollback reply must NOT name absent set-aside file")
            XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupProblem(.notSaved))
        }
        // Case 3.4c: Not saved with ENOSPC while old copy is confirmed intact under today's name ->
        // returns folder no-space message WITHOUT a set-aside name!
        do {
            let env = try setupOneBackup("case4c-nospace-back-at-today")
            let noSpaceAfterAttempt = AndroidBackupFolderBridge(
                list: { try env.folder.list() },
                readMarker: { env.folder.readMarker(listed: $0) },
                create: { try env.folder.create($0, contents: $1) },
                copy: { try env.folder.copy(localFile: $0, to: $1) },
                rename: { from, to in
                    if from == todayName && to == setAside1 {
                        throw AndroidBackupFolderError.noSpace
                    }
                    try env.folder.rename(from, to: to)
                },
                replace: { try env.folder.replace($0, with: $1, expecting: $2) },
                size: { try env.folder.size(of: $0) },
                digest: { try env.folder.digest(of: $0) }
            )
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: noSpaceAfterAttempt, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, false)
            XCTAssertNil(res.data?.setAsideName)
            XCTAssertEqual(res.data?.problemCode, "no_space_folder")
            XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupNoSpaceInFolder)
        }

        // Case 3.5a: Not saved, set-aside copy corrupted during stage (bridge returns kept_as:<setAside1>,
        // but bytes no longer match recorded digest!) -> exact unchecked failure sentence (NEVER "still safe")!
        do {
            let env = try setupOneBackup("case5a-corrupt-kept-as")
            do {
                let db = try RingDatabase(path: env.dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:30")!, value: 66)])
            }
            env.folder.corruptSetAsideAfterStageFailInReplace = true
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, false)
            XCTAssertNil(res.data?.setAsideName)
            XCTAssertEqual(res.data?.problemMessage, uncheckedFailedText)
            XCTAssertFalse(res.data?.problemMessage?.lowercased().contains("still safe") == true)
        }

        // Case 3.5b: Not saved, post-failure listing fails -> exact unchecked failure sentence!
        do {
            let env = try setupOneBackup("case5b-list-fails")
            do {
                let db = try RingDatabase(path: env.dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:30")!, value: 66)])
            }
            env.folder.stopAfterStagingOldCopy = true
            env.folder.armFailListOnNextRenameOrReplace = true
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, false)
            XCTAssertNil(res.data?.setAsideName)
            XCTAssertEqual(res.data?.problemMessage, uncheckedFailedText)
        }

        // Addition 8209721768 (all 4 combinations):
        // Old copy moves, and another file OR a stale listing still shows under today's name —
        // on BOTH replacement way ("stage_rename_failed" with NO kept_as:) and set-aside way
        // ("rename_failed"): message names set-aside-1, foreign file is untouched, old copy restores!
        let foreignBytes = Data("foreign-file-at-today-name".utf8)
        for (label, isReplaceWay, useForeign) in [
            ("add-replace-foreign", true, true),
            ("add-replace-stale", true, false),
            ("add-setaside-foreign", false, true),
            ("add-setaside-stale", false, false),
        ] {
            let env = try setupOneBackup(label)
            if isReplaceWay {
                do {
                    let db = try RingDatabase(path: env.dbPath)
                    try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:30")!, value: 66)])
                }
                if useForeign {
                    env.folder.stageRenameFailsWithForeignAtToday = foreignBytes
                } else {
                    env.folder.stageRenameFailsWithStaleTodayListing = true
                }
            } else {
                env.folder.renameToSetAsideFailsAfterMoving = (
                    setAside: setAside1,
                    foreignAtToday: useForeign ? foreignBytes : nil,
                    staleTodayListing: !useForeign
                )
            }
            let res = AndroidBackupRuntime.runBackup(
                storageDir: env.storage.path, dbPath: env.dbPath, expectedFolderUri: env.uri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: isReplaceWay ? key1 : key2,
                saltBytes: isReplaceWay ? salt1 : salt2,
                rounds: 600_000, now: t2,
                folderAccess: env.folder, sealer: sealer
            )
            XCTAssertEqual(res.data?.saved, false, "\(label): backup must fail")
            XCTAssertEqual(res.data?.setAsideName, setAside1, "\(label): must learn set-aside name from fresh listing")
            XCTAssertEqual(
                res.data?.problemMessage,
                "The new backup couldn't be saved. Your earlier backup is still safe as \(setAside1) in your backups folder.",
                "\(label): expected backupFailedKeptAs"
            )
            if useForeign {
                XCTAssertEqual(
                    try Data(contentsOf: env.folder.dir.appendingPathComponent(todayName)),
                    foreignBytes,
                    "\(label): foreign file at today's name must stay completely untouched"
                )
            }
            let restoreDir = tempDir.appendingPathComponent("r3-p3-\(label)-restore", isDirectory: true)
            try FileManager.default.createDirectory(at: restoreDir, withIntermediateDirectories: true)
            let restoreDB = restoreDir.appendingPathComponent("ring.db").path
            XCTAssertEqual(
                AndroidBackupRuntime.restoreBackup(
                    storageDir: restoreDir.path, dbPath: restoreDB,
                    sourcePath: env.folder.dir.appendingPathComponent(setAside1).path,
                    timeZoneID: "America/Chicago", keyBytes: key1, now: t2, sealer: sealer
                ).data?.restored,
                true,
                "\(label): old copy at \(setAside1) must restore cleanly"
            )
            XCTAssertEqual(
                try RingDatabase(path: restoreDB).connection.scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-16T08:00'")?.double,
                60
            )
        }
    }

    /// Point 4: Folder contents behind the same URI switch to another folder of this install between
    /// the trial import and the write: must NOT replace Folder B's un-trialled copy — both copies stay!
    func testRound3Point4FolderSwitchToAnotherOwnFolderBetweenTrialAndWriteKeepsBothCopies() throws {
        let storage = tempDir.appendingPathComponent("r3-p4-switch", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folderA = try TestFolderAccess(tempDir.appendingPathComponent("r3-p4-folderA", isDirectory: true))
        let folderB = try TestFolderAccess(tempDir.appendingPathComponent("r3-p4-folderB", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xA1, count: 32)
        let salt = Data(repeating: 0xA2, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:10:00Z")
        let t3 = fixedDate("2026-11-16T14:20:00Z")
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        let uriA = "content://test/r3-p4-A"
        let uriB = "content://test/r3-p4-B"

        // 1. Seed DB with 08:00 + 08:30 and back up into Folder B (so ONLY Folder B holds 08:30!).
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60),
                SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:30")!, value: 65),
            ])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: uriB, folderName: "FolderB",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folderB
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: uriB,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
                folderAccess: folderB, sealer: sealer
            ).data?.saved,
            true
        )

        // 2. Rebuild DB with ONLY 08:00 and back up into Folder A.
        for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: uriA, folderName: "FolderA",
                timeZoneID: "America/Chicago", now: t2, folderAccess: folderA
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: uriA,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
                folderAccess: folderA, sealer: sealer
            ).data?.saved,
            true
        )

        // 3. Add 09:00 to DB (still lacks B's 08:30!). Trial runs against Folder A and passes.
        //    Right before folder write, switch the contents behind the URI from Folder A to Folder B!
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 75)])
        }
        final class SwitchableFolderAccess: AndroidVerifiedReplaceFolderAccess {
            var current: TestFolderAccess
            init(_ initial: TestFolderAccess) { self.current = initial }
            func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
                current.setExpectedNewCopy(digest: digest, bytes: bytes, setAsideNames: setAsideNames)
            }
            func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
                try current.copyToLocalFile(name, toPath: destPath, maxBytes: maxBytes)
            }
            func moveOwnRenamedAside(_ name: String) throws { try current.moveOwnRenamedAside(name) }
            func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
                try current.deleteOwnTemp(name, expectedDigest: expectedDigest)
            }
            func list() throws -> [ListedBackup] { try current.list() }
            func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { current.readMarker(listed: listed) }
            func create(_ name: String, contents: Data) throws { try current.create(name, contents: contents) }
            func copy(localFile path: String, to name: String) throws { try current.copy(localFile: path, to: name) }
            func rename(_ from: String, to: String) throws { try current.rename(from, to: to) }
            func replace(_ name: String, with from: String, expecting digest: String) throws {
                try current.replace(name, with: from, expecting: digest)
            }
            func size(of name: String) throws -> Int64 { try current.size(of: name) }
            func digest(of name: String) throws -> String { try current.digest(of: name) }
        }
        let switchable = SwitchableFolderAccess(folderA)
        let res = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: uriA,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: switchable, sealer: sealer,
            beforeFolderWrite: {
                switchable.current = folderB
            }
        )
        // Extra round 6 Point 1: Because today's file changed between the start of the backup
        // (Folder A) and the write (Folder B), Raavu must neither replace nor move Folder B's
        // file: it leaves Folder B's copy untouched, deletes only its own temp file, and shows
        // backupFailedEarlierCopyUnchecked.
        XCTAssertEqual(res.data?.saved, false)
        XCTAssertEqual(res.data?.replacedOwnCopy, false, "Must NEVER replace Folder B's copy without a trial on Folder B")
        XCTAssertNil(res.data?.setAsideName, "Must NOT move Folder B's changed file to a set-aside name")
        XCTAssertEqual(res.data?.problemCode, "not_saved")
        XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupFailedEarlierCopyUnchecked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderB.dir.appendingPathComponent(setAside1).path))
        let folderBFiles = try FileManager.default.contentsOfDirectory(atPath: folderB.dir.path)
        XCTAssertFalse(folderBFiles.contains { $0.hasPrefix(".") && $0.hasSuffix(".tmp") })

        // Restore Folder B's untouched today copy -> 08:30 MUST still be there (and NOT overwritten with 09:00)!
        let rOldDir = tempDir.appendingPathComponent("r3-p4-restore-old", isDirectory: true)
        try FileManager.default.createDirectory(at: rOldDir, withIntermediateDirectories: true)
        let rOldDB = rOldDir.appendingPathComponent("ring.db").path
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rOldDir.path, dbPath: rOldDB,
                sourcePath: folderB.dir.appendingPathComponent(todayName).path,
                timeZoneID: "America/Chicago", keyBytes: key, now: t3, sealer: sealer
            ).data?.restored,
            true
        )
        XCTAssertEqual(
            try RingDatabase(path: rOldDB).connection.scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-16T08:30'")?.double,
            65,
            "Folder B's 08:30 reading must stay untouched under \(todayName)"
        )
        XCTAssertNil(
            try RingDatabase(path: rOldDB).connection.scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-16T09:00'")?.double,
            "Folder B's untouched copy must not have been overwritten with 09:00"
        )
    }

    /// Addition (8209721768) test 2: Compare EVERY table of the live database before and after a
    /// backup that runs the trial import — once when replacing today's copy and once when setting
    /// today's copy aside. Every table must have identical rows and `phone_imports` must have 0 rows.
    func testRound3AdditionTrialImportLeavesLiveDatabaseCompletelyUnchanged() throws {
        let storage = tempDir.appendingPathComponent("r3-add-live-db", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r3-add-live-db-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xB1, count: 32)
        let salt = Data(repeating: 0xB2, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:15:00Z")
        let t3 = fixedDate("2026-11-16T14:30:00Z")
        let folderUri = "content://test/r3-add-live-db"

        func snapshotAllTables(at path: String) throws -> [String: [[String]]] {
            let db = try RingDatabase(path: path)
            let tableRows = try db.connection.query(
                "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name"
            )
            let actualTables = Set(tableRows.compactMap { $0[0].string })
            let queries: [(String, SQL)] = [
                ("samples", "SELECT kind, ts, value FROM samples ORDER BY kind, ts"),
                ("sleep_sessions", "SELECT start, end, wake_day FROM sleep_sessions ORDER BY start"),
                ("sleep_stages", "SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts"),
                ("raw_packets", "SELECT id, synced_at, label, hex, batch FROM raw_packets ORDER BY id"),
                ("sync_runs", "SELECT synced_at, battery, notes, status FROM sync_runs ORDER BY synced_at"),
                ("battery_log", "SELECT ts, percent, charging, source FROM battery_log ORDER BY ts, source"),
                ("link_log", "SELECT ts, linked, hid_devices FROM link_log ORDER BY ts"),
                ("morning_notes", "SELECT day, created_at, facts, note_values, plain, fixed, source, ai_text, reason, sent, sent_instructions, sent_at FROM morning_notes ORDER BY day"),
                ("past_samples", "SELECT * FROM past_samples"),
                ("past_sleep", "SELECT * FROM past_sleep"),
                ("phone_imports", "SELECT sha256, imported_at, kind, source_name, counts FROM phone_imports ORDER BY imported_at, source_name"),
            ]
            let knownNames = Set(queries.map(\.0))
            XCTAssertTrue(
                actualTables.isSubset(of: knownNames),
                "Unexpected SQLite table(s) not covered by snapshotAllTables: \(actualTables.subtracting(knownNames))"
            )
            var dump: [String: [[String]]] = [:]
            for (name, sql) in queries where actualTables.contains(name) {
                let rows = try db.connection.query(sql)
                dump[name] = rows.map { cols in
                    cols.map { val -> String in
                        switch val {
                        case .null: return "<NULL>"
                        case .integer(let i): return "I:\(i)"
                        case .real(let d): return "R:\(d)"
                        case .text(let s): return "T:\(s)"
                        case .blob(let b): return "B:\(Data(b).base64EncodedString())"
                        }
                    }
                }
            }
            return dump
        }

        // 1. Seed initial DB and save first backup.
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            try db.upsertSleep([
                SleepSession(
                    start: WallMinute(iso: "2026-11-15T23:00")!,
                    end: WallMinute(iso: "2026-11-16T06:00")!,
                    stages: [
                        RingStore.SleepStage(start: WallMinute(iso: "2026-11-15T23:00")!, stage: "deep", minutes: 120),
                        RingStore.SleepStage(start: WallMinute(iso: "2026-11-16T01:00")!, stage: "light", minutes: 300),
                    ]
                )
            ])
            try db.connection.execute(
                "INSERT INTO battery_log (ts, percent, charging, source) VALUES (?, ?, ?, ?)",
                [.text("2026-11-16T08:00"), .integer(88), .integer(0), .text("sync")]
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

        // 2. Replace path: add a reading, snapshot EVERY table before backup, run backup (trial import runs),
        //    and compare EVERY table after backup + assert 0 rows in phone_imports.
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 70)])
        }
        let beforeReplace = try snapshotAllTables(at: dbPath)
        XCTAssertEqual(beforeReplace["phone_imports"]?.count ?? 0, 0)
        let replaceRun = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(replaceRun.data?.saved, true)
        XCTAssertEqual(replaceRun.data?.replacedOwnCopy, true)
        let afterReplace = try snapshotAllTables(at: dbPath)
        XCTAssertEqual(afterReplace, beforeReplace, "Trial import on replace path must leave EVERY table in live DB identical")
        XCTAssertEqual(afterReplace["phone_imports"]?.count ?? 0, 0, "Live DB must have 0 rows in phone_imports after replace")

        // 3. Set-aside path: rebuild live DB without 08:00 and battery_log (so trial import inserts them
        //    into the throwaway DB!), snapshot EVERY table before backup, run backup, and verify live DB
        //    is 100% unchanged and still has 0 rows in phone_imports!
        for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:00")!, value: 76)])
        }
        let beforeSetAside = try snapshotAllTables(at: dbPath)
        XCTAssertEqual(beforeSetAside["phone_imports"]?.count ?? 0, 0)
        let setAsideRun = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t3,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(setAsideRun.data?.saved, true)
        XCTAssertEqual(setAsideRun.data?.replacedOwnCopy, false)
        XCTAssertNotNil(setAsideRun.data?.setAsideName)
        let afterSetAside = try snapshotAllTables(at: dbPath)
        XCTAssertEqual(afterSetAside, beforeSetAside, "Trial import on set-aside path must leave EVERY table in live DB identical")
        XCTAssertEqual(afterSetAside["phone_imports"]?.count ?? 0, 0, "Live DB must have 0 rows in phone_imports after set-aside")
    }

    // MARK: - Round 4 of 5 tests (comments 8222311594 & 8222161883)

    /// Codex Blocker 2 + A1/A3: First backup where the rename succeeds on a working handle, while
    /// the folder listing lags and keeps showing the `.tmp` name through verification — MUST save,
    /// update Last backup, restore cleanly, and allow a second backup with new readings the same day!
    func testRound4Codex2FirstBackupSucceedsWhenListingLagsThroughVerification() throws {
        let storage = tempDir.appendingPathComponent("r4-codex2", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r4-codex2-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xC1, count: 32)
        let salt = Data(repeating: 0xC2, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T15:31:00Z")
        let folderUri = "content://test/r4-codex2"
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

        // Wrap folder so after rename(tmp -> today), `list()` lags and still shows `.tmp` while
        // `digest(of: today)` / `size(of: today)` behave as a handle-backed bridge (or listing-backed
        // before the fix).
        // Simulate Codex Blocker 2 directly: before A1, a listing-backed lookup for `todayName`
        // missed the renamed file whenever `list()` lagged. Here we test that `TestFolderAccess`
        // itself follows A1 (handle-first) AND that `NoSpaceTrackingFolderAccess.rename` never fails
        // due to a lagging listing.
        folder.freezeListingBeforeNextRename = true
        let r1 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
            folderAccess: folder, sealer: sealer
        )
        folder.frozenListingSnapshot = nil
        XCTAssertEqual(r1.data?.saved, true)

        // Add 09:31 and back up again -> must succeed and replace in place!
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:31")!, value: 73)])
        }
        let r2 = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(r2.data?.saved, true)
        XCTAssertEqual(r2.data?.replacedOwnCopy, true)
        let rDir = tempDir.appendingPathComponent("r4-codex2-restore", isDirectory: true)
        try FileManager.default.createDirectory(at: rDir, withIntermediateDirectories: true)
        let rDB = rDir.appendingPathComponent("ring.db").path
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rDir.path, dbPath: rDB,
                sourcePath: folder.dir.appendingPathComponent(todayName).path,
                timeZoneID: "America/Chicago", keyBytes: key, now: t2, sealer: sealer
            ).data?.restored,
            true
        )
        XCTAssertEqual(
            try RingDatabase(path: rDB).connection.scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-16T09:31'")?.double,
            73
        )
    }

    /// Codex Blocker 3 + Point B: Ten consecutive failed tries (e.g. rename refused 10 times) MUST
    /// delete each run's own temporary file (only by its own handle & matching digest) so attempt 11
    /// on a healthy drive saves cleanly instead of running out of the 10 temp names!
    func testRound4Codex3AndPointBTenFailedTriesCleanOwnTempFilesSoAttempt11Saves() throws {
        let storage = tempDir.appendingPathComponent("r4-codex3-ten", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r4-codex3-ten-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xC3, count: 32)
        let salt = Data(repeating: 0xC4, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let folderUri = "content://test/r4-codex3-ten"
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

        // Seed an unrelated pre-existing .tmp file that must NEVER be touched!
        let foreignTmp = folder.dir.appendingPathComponent(".foreign-keep.tmp")
        try Data("do-not-delete-foreign-tmp".utf8).write(to: foreignTmp)

        // Fail 10 consecutive backups at the final rename (after copyLocalFile wrote the temp file!).
        for i in 0..<10 {
            let refusingBridge = AndroidBackupFolderBridge(
                list: { try folder.list() },
                readMarker: { folder.readMarker(listed: $0) },
                create: { try folder.create($0, contents: $1) },
                copy: { try folder.copy(localFile: $0, to: $1) },
                rename: { from, to in
                    if to == todayName { throw AndroidBackupFolderError.failed("rename_refused") }
                    try folder.rename(from, to: to)
                },
                replace: { try folder.replace($0, with: $1, expecting: $2) },
                size: { try folder.size(of: $0) },
                digest: { try folder.digest(of: $0) }
            )
            final class RefusingAccess: AndroidVerifiedReplaceFolderAccess {
                let inner: TestFolderAccess
                let bridge: AndroidBackupFolderBridge
                init(_ inner: TestFolderAccess, _ bridge: AndroidBackupFolderBridge) {
                    self.inner = inner; self.bridge = bridge
                }
                func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
                    inner.setExpectedNewCopy(digest: digest, bytes: bytes, setAsideNames: setAsideNames)
                }
                func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
                    try inner.copyToLocalFile(name, toPath: destPath, maxBytes: maxBytes)
                }
                func moveOwnRenamedAside(_ name: String) throws { try inner.moveOwnRenamedAside(name) }
                func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
                    try inner.deleteOwnTemp(name, expectedDigest: expectedDigest)
                }
                func list() throws -> [ListedBackup] { try bridge.list() }
                func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { bridge.readMarker(listed: listed) }
                func create(_ name: String, contents: Data) throws { try bridge.create(name, contents: contents) }
                func copy(localFile path: String, to name: String) throws { try bridge.copy(localFile: path, to: name) }
                func rename(_ from: String, to: String) throws { try bridge.rename(from, to: to) }
                func replace(_ name: String, with from: String, expecting digest: String) throws {
                    try bridge.replace(name, with: from, expecting: digest)
                }
                func size(of name: String) throws -> Int64 { try bridge.size(of: name) }
                func digest(of name: String) throws -> String { try bridge.digest(of: name) }
            }
            let failed = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1.addingTimeInterval(Double(i * 10)),
                folderAccess: RefusingAccess(folder, refusingBridge), sealer: sealer
            )
            XCTAssertEqual(failed.data?.saved, false, "Try \(i + 1) should fail while rename is refused")
        }

        // Foreign .tmp must still exist untouched, and ZERO Raavu .ring-phone-*.tmp files should remain!
        XCTAssertEqual(try Data(contentsOf: foreignTmp), Data("do-not-delete-foreign-tmp".utf8))
        let remainingOwnTemps = try FileManager.default.contentsOfDirectory(atPath: folder.dir.path)
            .filter { $0.hasPrefix(".ring-phone-") && $0.hasSuffix(".tmp") }
        XCTAssertTrue(remainingOwnTemps.isEmpty, "Failed tries must leave no pile of own temp files: \(remainingOwnTemps)")

        // Attempt 11 on a healthy drive MUST save cleanly!
        let eleventh = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1.addingTimeInterval(200),
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(eleventh.data?.saved, true, "Attempt 11 on a healthy drive must save cleanly after 10 failed tries")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.dir.appendingPathComponent(todayName).path))
    }

    /// Codex Blocker 4 + Point C (all four engine sentences) & Point B footer wording:
    /// - Record write fails after an unchanged skip -> distinct message with NO promise about deleting.
    /// - Record write fails after a newly written file -> "The backup was saved... Later backups won't delete that copy."
    /// - backupFailedEarlierCopyUnchecked -> "the earlier copy" (never "today's earlier copy").
    /// - backupSetAsideUncheckedMessage -> "Raavu tried to keep the earlier backup as ... but couldn't check it, so it may not open."
    /// - backupFooterOn -> "Raavu deletes no other backup in this folder."
    func testRound4Codex4AndPointCExactSentencesForSkipRecordFailNewWriteFailAndUnchecked() throws {
        // Exact Point B footer & Point C wording assertions:
        XCTAssertEqual(
            AndroidWording.backupFooterOn,
            "Raavu saves a copy of this phone's ring history in this folder each time you tap Back up now, one file per day. A later copy takes the place of that day's earlier one only when it holds everything the earlier one has. Otherwise the earlier copy is kept. Raavu deletes no other backup in this folder. Each copy is locked with your backup password. Raavu doesn't upload the copies. To be ready for a lost or broken phone, copy all the files in the folder to a computer or another safe place yourself, and keep every backup password you used for them."
        )
        XCTAssertEqual(
            AndroidWording.backupRecordSaveFailed,
            "The backup was saved in your folder, but Raavu couldn't record it on this phone. Free up space if storage is full. Later backups won't delete that copy."
        )
        XCTAssertEqual(
            AndroidWording.backupFailedEarlierCopyUnchecked,
            "The new backup couldn't be saved, and Raavu couldn't check the earlier copy. Leave the files in your backups folder as they are."
        )
        XCTAssertEqual(
            AndroidWording.backupSetAsideUncheckedMessage(setAsideName: "ring-phone-2026-11-16.set-aside-1.db.gz"),
            "The new copy was saved. Raavu tried to keep the earlier backup as ring-phone-2026-11-16.set-aside-1.db.gz but couldn't check it, so it may not open."
        )

        let storage = tempDir.appendingPathComponent("r4-codex4-skip-rec", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try TestFolderAccess(tempDir.appendingPathComponent("r4-codex4-skip-rec-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xC5, count: 32)
        let salt = Data(repeating: 0xC6, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:05:00Z")
        let t3 = fixedDate("2026-11-16T14:10:00Z")
        let folderUri = "content://test/r4-codex4"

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

        // 1. First backup (newly written file) where writing raavu-backups.json fails -> backupRecordSaveFailed!
        var lockedPerms = false
        defer {
            if lockedPerms { chmod(storage.path, 0o755) }
        }
        let newWriteRecFail = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
            folderAccess: folder, sealer: sealer,
            afterFolderSaveBeforeRecordUpdate: {
                chmod(storage.path, 0o555)
                lockedPerms = true
            }
        )
        chmod(storage.path, 0o755)
        lockedPerms = false
        XCTAssertEqual(newWriteRecFail.data?.saved, false)
        XCTAssertEqual(newWriteRecFail.data?.problemCode, "record_save_failed")
        XCTAssertEqual(
            newWriteRecFail.data?.problemMessage,
            "The backup was saved in your folder, but Raavu couldn't record it on this phone. Free up space if storage is full. Later backups won't delete that copy."
        )

        // 2. Clean fresh folder -> save once, then back up again with UNCHANGED data while writing
        //    raavu-backups.json fails -> MUST use the skipped wording with NO promise about deleting!
        let storage2 = tempDir.appendingPathComponent("r4-codex4-skip-rec-2", isDirectory: true)
        try FileManager.default.createDirectory(at: storage2, withIntermediateDirectories: true)
        let dbPath2 = storage2.appendingPathComponent("ring.db").path
        let folder2 = try TestFolderAccess(tempDir.appendingPathComponent("r4-codex4-skip-rec-folder-2", isDirectory: true))
        do {
            let db = try RingDatabase(path: dbPath2)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage2.path, dbPath: dbPath2,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder2
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage2.path, dbPath: dbPath2, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
                folderAccess: folder2, sealer: sealer
            ).data?.saved,
            true
        )
        var lockedPerms2 = false
        defer {
            if lockedPerms2 { chmod(storage2.path, 0o755) }
        }
        let skipRecFail = AndroidBackupRuntime.runBackup(
            storageDir: storage2.path, dbPath: dbPath2, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: folder2, sealer: sealer,
            afterFolderSaveBeforeRecordUpdate: {
                chmod(storage2.path, 0o555)
                lockedPerms2 = true
            }
        )
        chmod(storage2.path, 0o755)
        lockedPerms2 = false
        XCTAssertEqual(skipRecFail.data?.saved, false)
        XCTAssertEqual(skipRecFail.data?.problemCode, "record_save_failed")
        XCTAssertEqual(
            skipRecFail.data?.problemMessage,
            "Your latest backup is already in your folder, but Raavu couldn't update its record on this phone. Free up space if storage is full."
        )
        XCTAssertFalse(skipRecFail.data?.problemMessage?.lowercased().contains("delete") == true)
        _ = t3
    }

    /// Codex Rare Follow-up 1 + Point D: Identical history saved in Folder B with old key1 and in
    /// Folder A with current key2. Switch contents behind A's URI to Folder B between trial and write:
    /// shared unchanged skip MUST NOT fire on Folder B (which holds old key1); instead Folder B's
    /// old-key copy is set aside and todayName gets a fresh key2 copy!
    func testRound4PointDUnchangedSkipNeverSelectsAnotherFoldersOldKeyCopy() throws {
        let storage = tempDir.appendingPathComponent("r4-pointd-skip", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folderA = try TestFolderAccess(tempDir.appendingPathComponent("r4-pointd-folderA", isDirectory: true))
        let folderB = try TestFolderAccess(tempDir.appendingPathComponent("r4-pointd-folderB", isDirectory: true))
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xD1, count: 32)
        let salt1 = Data(repeating: 0xD2, count: 16)
        let key2 = Data(repeating: 0xD3, count: 32)
        let salt2 = Data(repeating: 0xD4, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:10:00Z")
        let t3 = fixedDate("2026-11-16T14:20:00Z")
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        let uriA = "content://test/r4-pointd-A"
        let uriB = "content://test/r4-pointd-B"

        // 1. Seed DB and back up to Folder B with old key1.
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: uriB, folderName: "FolderB",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folderB
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: uriB,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: folderB, sealer: sealer
            ).data?.saved,
            true
        )

        // 2. Back up the EXACT SAME unchanged DB to Folder A with current key2.
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: uriA, folderName: "FolderA",
                timeZoneID: "America/Chicago", now: t2, folderAccess: folderA
            ).data?.accepted,
            true
        )
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: uriA,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: folderA, sealer: sealer
            ).data?.saved,
            true
        )

        // 3. Back up again with key2 and unchanged DB; switch contents behind A's URI to Folder B
        //    between trial (on Folder A) and write! Must NOT skip onto B's key1 copy!
        final class SwitchAccess: AndroidVerifiedReplaceFolderAccess {
            var current: TestFolderAccess
            init(_ initial: TestFolderAccess) { self.current = initial }
            func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
                current.setExpectedNewCopy(digest: digest, bytes: bytes, setAsideNames: setAsideNames)
            }
            func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
                try current.copyToLocalFile(name, toPath: destPath, maxBytes: maxBytes)
            }
            func moveOwnRenamedAside(_ name: String) throws { try current.moveOwnRenamedAside(name) }
            func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
                try current.deleteOwnTemp(name, expectedDigest: expectedDigest)
            }
            func list() throws -> [ListedBackup] { try current.list() }
            func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { current.readMarker(listed: listed) }
            func create(_ name: String, contents: Data) throws { try current.create(name, contents: contents) }
            func copy(localFile path: String, to name: String) throws { try current.copy(localFile: path, to: name) }
            func rename(_ from: String, to: String) throws { try current.rename(from, to: to) }
            func replace(_ name: String, with from: String, expecting digest: String) throws {
                try current.replace(name, with: from, expecting: digest)
            }
            func size(of name: String) throws -> Int64 { try current.size(of: name) }
            func digest(of name: String) throws -> String { try current.digest(of: name) }
        }
        let switchable = SwitchAccess(folderA)
        let res = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: uriA,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t3,
            folderAccess: switchable, sealer: sealer,
            beforeFolderWrite: {
                switchable.current = folderB
            }
        )
        // Extra round 6 Point 1: Must NEVER skip unchanged onto Folder B's old-key copy, and
        // because today's file changed mid-backup (Folder A -> Folder B), Folder B's copy is left
        // untouched under todayName rather than moved to set-aside-1.
        XCTAssertEqual(res.data?.saved, false)
        XCTAssertEqual(res.data?.skippedUnchanged, false, "Must NEVER skip unchanged onto another folder's old-key copy")
        XCTAssertNil(res.data?.setAsideName)
        XCTAssertEqual(res.data?.problemCode, "not_saved")
        XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupFailedEarlierCopyUnchecked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderB.dir.appendingPathComponent(setAside1).path))
        let folderBFiles = try FileManager.default.contentsOfDirectory(atPath: folderB.dir.path)
        XCTAssertFalse(folderBFiles.contains { $0.hasPrefix(".") && $0.hasSuffix(".tmp") })

        // Earlier copy in Folder B MUST stay untouched under todayName and still open with old key1!
        let rOldDir = tempDir.appendingPathComponent("r4-pointd-restore-old", isDirectory: true)
        try FileManager.default.createDirectory(at: rOldDir, withIntermediateDirectories: true)
        XCTAssertEqual(
            AndroidBackupRuntime.restoreBackup(
                storageDir: rOldDir.path, dbPath: rOldDir.appendingPathComponent("ring.db").path,
                sourcePath: folderB.dir.appendingPathComponent(todayName).path,
                timeZoneID: "America/Chicago", keyBytes: key1, now: t3, sealer: sealer
            ).data?.restored,
            true,
            "Earlier copy in Folder B must stay untouched under \(todayName) and still open with old key1"
        )
    }

    // MARK: - Round 4 Swift Engine Fault-Matrix Table Test (All 9 Faults × Every Call × All 3 Ways × 2 Durations)

    private enum SwiftTableWay: String, CaseIterable {
        case firstCopy = "FIRST_COPY"
        case replace = "REPLACE"
        case setAside = "SET_ASIDE"
    }

    private enum SwiftTableFault: String, CaseIterable {
        case oldListing = "OLD_LISTING"
        case oldSize = "OLD_SIZE"
        case sizeZero = "SIZE_ZERO"
        case lateDisplayName = "LATE_DISPLAY_NAME"
        case lostAnswerAfterWork = "LOST_ANSWER_AFTER_WORK"
        case actionRefused = "ACTION_REFUSED"
        case oneByteChanged = "ONE_BYTE_CHANGED"
        case otherDocAtDest = "OTHER_DOC_AT_DEST"
        case listingFails = "LISTING_FAILS"
    }

    private enum SwiftTableDuration: String, CaseIterable {
        case singleCall = "SINGLE_CALL"
        case untilEndOfRun = "UNTIL_END_OF_RUN"
    }

    private enum SwiftAgreedRetryException: String {
        case foreignDocAtToday = "FOREIGN_DOC_AT_TODAY"
        case foreignInEmptyFolder = "FOREIGN_IN_EMPTY_FOLDER"
        case unrecordedOwnNewCopyAtToday = "UNRECORDED_OWN_NEW_COPY_AT_TODAY"
        case unrecordedCorruptedFileAtToday = "UNRECORDED_CORRUPTED_FILE_AT_TODAY"
    }

    /// Fake cloud drive + Swift mirror of `SafBackupFolderBridge`'s A1–A5 + Point B handle-first
    /// rules, running directly underneath the REAL `AndroidBackupRuntime.runBackup` +
    /// `PhoneBackupSave.save` + `NoSpaceTrackingFolderAccess`.
    private final class FaultySwiftDrive {
        final class Doc {
            let id: String
            var name: String
            var previousName: String?
            var bytes: Data
            var previousSize: Int64
            init(id: String, name: String, bytes: Data) {
                self.id = id
                self.name = name
                self.previousName = nil
                self.bytes = bytes
                self.previousSize = Int64(bytes.count)
            }
        }
        struct ChildEntry {
            let id: String
            let name: String
            let size: Int64?
        }

        let todayName: String
        var docs: [String: Doc] = [:]
        var docOrder: [String] = []
        var protectedDocs: [String: (name: String, bytes: Data)] = [:]
        var pathAsIdAndConflictRename = false
        var refuseRenamePair: (from: String, to: String)?
        var onReadDocument: ((String) -> Void)?
        var onQueryChildren: (() -> Void)?
        var onAfterRenameDocument: ((_ from: String, _ actualTo: String) -> Void)?
        var renameLog: [(from: String, to: String)] = []
        var deleteLog: [String] = []
        private var nextId = 1
        var callCount = 0
        var fault: (kind: SwiftTableFault, triggerCall: Int, duration: SwiftTableDuration)?
        private var frozenListing: [ChildEntry]?
        private var foreignSeq = 0

        private func uniqueConflictName(for requested: String) -> String {
            let existing = Set(docs.values.map(\.name))
            if !existing.contains(requested) { return requested }
            if let dot = requested.lastIndex(of: "."), dot > requested.startIndex {
                let base = String(requested[..<dot])
                let ext = String(requested[dot...])
                var n = 1
                while true {
                    let cand = "\(base) (\(n))\(ext)"
                    if !existing.contains(cand) { return cand }
                    n += 1
                }
            }
            var n = 1
            while true {
                let cand = "\(requested) (\(n))"
                if !existing.contains(cand) { return cand }
                n += 1
            }
        }

        init(todayName: String) {
            self.todayName = todayName
        }

        func seedDoc(id: String, name: String, bytes: Data, protect: Bool) {
            docs[id] = Doc(id: id, name: name, bytes: bytes)
            if !docOrder.contains(id) { docOrder.append(id) }
            if protect {
                protectedDocs[id] = (name: name, bytes: bytes)
            }
        }

        func clearFaults() {
            fault = nil
            frozenListing = nil
        }

        func snapshotCurrentListing() -> [ChildEntry] {
            docOrder.compactMap { id in
                guard let d = docs[id] else { return nil }
                return ChildEntry(id: d.id, name: d.name, size: Int64(d.bytes.count))
            }
        }

        private func nextFault() -> SwiftTableFault? {
            callCount += 1
            guard let cfg = fault else { return nil }
            if callCount < cfg.triggerCall {
                if cfg.kind == .oldListing {
                    frozenListing = snapshotCurrentListing()
                }
                return nil
            }
            if cfg.duration == .singleCall {
                return callCount == cfg.triggerCall ? cfg.kind : nil
            }
            if cfg.kind == .oldListing && frozenListing == nil {
                frozenListing = snapshotCurrentListing()
            }
            return cfg.kind
        }

        private func insertForeign(at destName: String) {
            if protectedDocs.values.contains(where: { $0.name == destName }) &&
                docs.values.contains(where: { $0.name == destName && protectedDocs[$0.id] != nil }) {
                return
            }
            foreignSeq += 1
            let id = "doc-foreign-\(foreignSeq)"
            let data = Data("FOREIGN-SWIFT-DOC-\(foreignSeq)-\(destName)".utf8)
            seedDoc(id: id, name: destName, bytes: data, protect: true)
        }

        func queryChildren() -> [ChildEntry]? {
            onQueryChildren?()
            switch nextFault() {
            case .listingFails:
                return nil
            case .oldListing:
                if let snap = frozenListing { return snap }
                let snap = snapshotCurrentListing()
                frozenListing = snap
                return snap
            case .otherDocAtDest:
                insertForeign(at: todayName)
                return snapshotCurrentListing()
            case .oldSize:
                return docOrder.compactMap { id in
                    guard let d = docs[id] else { return nil }
                    let stale = (d.previousSize != Int64(d.bytes.count)) ? d.previousSize : (Int64(d.bytes.count) + 17)
                    return ChildEntry(id: d.id, name: d.name, size: stale)
                }
            case .sizeZero:
                return docOrder.compactMap { id in
                    guard let d = docs[id] else { return nil }
                    return ChildEntry(id: d.id, name: d.name, size: 0)
                }
            default:
                return snapshotCurrentListing()
            }
        }

        func queryDisplayName(_ id: String) -> String? {
            let doc = docs[id]
            switch nextFault() {
            case .lateDisplayName: return doc?.previousName
            case .actionRefused: return nil
            default: return doc?.name
            }
        }

        func createDocument(_ displayName: String) -> String? {
            switch nextFault() {
            case .actionRefused:
                return nil
            case .otherDocAtDest:
                insertForeign(at: displayName)
                return nil
            case .lostAnswerAfterWork:
                let id = "doc-gen-\(nextId)"
                nextId += 1
                docs[id] = Doc(id: id, name: displayName, bytes: Data())
                docOrder.append(id)
                return nil
            default:
                let id = "doc-gen-\(nextId)"
                nextId += 1
                docs[id] = Doc(id: id, name: displayName, bytes: Data())
                docOrder.append(id)
                return id
            }
        }

        func writeDocument(_ id: String, bytes: Data) -> Bool {
            let f = nextFault()
            if f == .actionRefused { return false }
            guard let doc = docs[id] else { return false }
            doc.previousSize = Int64(doc.bytes.count)
            var out = bytes
            if f == .oneByteChanged && !out.isEmpty {
                out[out.count - 1] ^= 0x3C
            }
            doc.bytes = out
            return f != .lostAnswerAfterWork
        }

        func readDocument(_ id: String) -> Data? {
            let f = nextFault()
            if f == .actionRefused { return nil }
            guard var out = docs[id]?.bytes else { return nil }
            let docName = docs[id]?.name
            if let docName {
                onReadDocument?(docName)
            }
            if f == .oneByteChanged && !out.isEmpty {
                out[out.count - 1] ^= 0x29
            }
            return out
        }

        func renameDocument(_ id: String, to displayName: String) -> String? {
            let f = nextFault()
            guard let doc = docs[id] else { return nil }
            renameLog.append((from: doc.name, to: displayName))
            if let refused = refuseRenamePair, refused.from == doc.name && refused.to == displayName {
                return nil
            }
            switch f {
            case .actionRefused:
                return nil
            case .otherDocAtDest:
                insertForeign(at: displayName)
                return nil
            default:
                if pathAsIdAndConflictRename {
                    let oldName = doc.name
                    let actualName = uniqueConflictName(for: displayName)
                    let newId = "primary:Documents/Raavu/\(actualName)"
                    let moved = Doc(id: newId, name: actualName, bytes: doc.bytes)
                    moved.previousName = oldName
                    moved.previousSize = doc.previousSize
                    docs.removeValue(forKey: id)
                    docOrder.removeAll(where: { $0 == id })
                    docs[newId] = moved
                    docOrder.append(newId)
                    onAfterRenameDocument?(oldName, actualName)
                    return f == .lostAnswerAfterWork ? nil : newId
                }
                // Simulate cloud provider that overwrites an existing document at displayName!
                let collided = docs.values.filter { $0.id != id && $0.name == displayName }.map(\.id)
                for cid in collided {
                    docs.removeValue(forKey: cid)
                    docOrder.removeAll(where: { $0 == cid })
                }
                doc.previousName = doc.name
                doc.name = displayName
                if f == .oneByteChanged && !doc.bytes.isEmpty {
                    doc.bytes[doc.bytes.count - 1] ^= 0x5A
                }
                return f == .lostAnswerAfterWork ? nil : id
            }
        }

        func deleteDocument(_ id: String) -> Bool {
            if let n = docs[id]?.name {
                deleteLog.append(n)
            } else {
                deleteLog.append(id)
            }
            switch nextFault() {
            case .actionRefused:
                return false
            case .lostAnswerAfterWork:
                docs.removeValue(forKey: id)
                docOrder.removeAll(where: { $0 == id })
                return false
            default:
                let existed = docs.removeValue(forKey: id) != nil
                docOrder.removeAll(where: { $0 == id })
                return existed
            }
        }
    }

    private final class FaultySwiftSafBridge: AndroidVerifiedReplaceFolderAccess {
        private struct TrackedDoc {
            let id: String
            let createdByThisRun: Bool
            let previousName: String?
            let expectedSizeDigest: SizeDigest?
            init(id: String, createdByThisRun: Bool, previousName: String?, expectedSizeDigest: SizeDigest? = nil) {
                self.id = id
                self.createdByThisRun = createdByThisRun
                self.previousName = previousName
                self.expectedSizeDigest = expectedSizeDigest
            }
        }

        private enum StageSetAsideResult {
            case confirmed(id: String)
            case failed(error: String)
        }

        let drive: FaultySwiftDrive
        let scratchDir: URL
        private var runHandles: [String: TrackedDoc] = [:]
        private var seenReservedNames: Set<String> = []
        private var observedExistingDocs: [String: String] = [:]
        private var observedExistingSizeAndDigest: [String: SizeDigest] = [:]
        private var lastRenamedTargetName: String?
        private var lastRenamedDoc: TrackedDoc?
        private var expectedNewDigest: String?
        private var expectedNewBytes: Int64 = -1
        private var setAsideCandidates: [String] = []

        init(drive: FaultySwiftDrive, scratchDir: URL) {
            self.drive = drive
            self.scratchDir = scratchDir
        }

        private func isReservedSlotName(_ name: String) -> Bool {
            name.contains(".set-aside-") ||
                name.contains(".aborted-") ||
                (name.hasPrefix(".") && name.hasSuffix(".tmp"))
        }

        private func isTrackedAnywhere(_ id: String) -> Bool {
            runHandles.values.contains(where: { $0.id == id })
        }

        private func queryChildrenChecked() -> [FaultySwiftDrive.ChildEntry]? {
            guard let raw = drive.queryChildren() else { return nil }
            for e in raw {
                if e.id.isEmpty || e.name.isEmpty { return nil }
                if isReservedSlotName(e.name) && !isTrackedAnywhere(e.id) {
                    seenReservedNames.insert(e.name)
                }
            }
            return raw
        }

        func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
            expectedNewDigest = digest
            expectedNewBytes = bytes
            setAsideCandidates = setAsideNames
        }

        private func sha256(_ data: Data) -> String {
            #if canImport(CryptoKit)
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #else
            let u = scratchDir.appendingPathComponent("h-\(UUID().uuidString).bin")
            defer { try? FileManager.default.removeItem(at: u) }
            try? data.write(to: u)
            return (try? PhoneBackupSave.fileDigest(at: u)) ?? ""
            #endif
        }

        private struct SizeDigest: Equatable {
            let size: Int64
            let digest: String
        }

        private func streamSizeAndDigest(_ id: String) -> SizeDigest? {
            guard let bytes = drive.readDocument(id) else { return nil }
            let d = sha256(bytes)
            guard !d.isEmpty else { return nil }
            return SizeDigest(size: Int64(bytes.count), digest: d)
        }

        private func matchesBytes(_ id: String, size: Int64, digest: String) -> Bool {
            streamSizeAndDigest(id) == SizeDigest(size: size, digest: digest)
        }

        private func isTrackedUnderAnotherName(_ entry: FaultySwiftDrive.ChildEntry, name: String) -> Bool {
            runHandles.contains { trackedName, doc in
                trackedName != name && doc.id == entry.id
            }
        }

        private func hasOtherDocumentNamed(
            _ children: [FaultySwiftDrive.ChildEntry],
            name: String,
            ownIds: Set<String> = []
        ) -> Bool {
            children.contains { $0.name == name && !ownIds.contains($0.id) }
        }

        private func resolveHandleForRead(_ name: String) -> String? {
            if let tracked = runHandles[name] {
                let dn = drive.queryDisplayName(tracked.id)
                if dn == name { return tracked.id }
                let fresh = drive.queryChildren()
                if dn != nil {
                    if let fresh, fresh.contains(where: { $0.name == name && $0.id == tracked.id }) {
                        return tracked.id
                    }
                    runHandles.removeValue(forKey: name)
                } else {
                    if fresh == nil { return tracked.id }
                    if fresh!.contains(where: { $0.name == name && $0.id == tracked.id }) {
                        return tracked.id
                    }
                    let movedElsewhere = fresh!.contains(where: {
                        $0.id == tracked.id && $0.name != name && $0.name != tracked.previousName
                    })
                    if movedElsewhere {
                        runHandles.removeValue(forKey: name)
                    } else {
                        return tracked.id
                    }
                }
            }
            guard let children = queryChildrenChecked() else { return nil }
            let matches = children.filter { $0.name == name && !isTrackedUnderAnotherName($0, name: name) }
            guard matches.count == 1 else { return nil }
            if observedExistingDocs[name] == nil {
                observedExistingDocs[name] = matches[0].id
            }
            return matches[0].id
        }

        func list() throws -> [ListedBackup] {
            guard let children = queryChildrenChecked() else {
                throw AndroidBackupFolderError.failed("list_failed")
            }
            let visible = children.filter { !isTrackedUnderAnotherName($0, name: $0.name) }
            var order: [String] = []
            var grouped: [String: [FaultySwiftDrive.ChildEntry]] = [:]
            for e in visible {
                if grouped[e.name] == nil { order.append(e.name) }
                grouped[e.name, default: []].append(e)
            }
            var result = order.map { name -> ListedBackup in
                let entries = grouped[name]!
                if entries.count == 1 && runHandles[name] == nil && observedExistingDocs[name] == nil {
                    observedExistingDocs[name] = entries[0].id
                }
                return ListedBackup(name: name, bytes: entries.count == 1 ? entries[0].size : nil)
            }
            for reserved in seenReservedNames where grouped[reserved] == nil {
                result.append(ListedBackup(name: reserved, bytes: nil))
            }
            return result
        }

        func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead {
            guard let children = queryChildrenChecked() else { return .notDownloaded }
            let matches = children.filter {
                $0.name == PhoneBackupFolder.markerName && !isTrackedUnderAnotherName($0, name: $0.name)
            }
            if matches.isEmpty { return .absent }
            if matches.count > 1 { return .notDownloaded }
            guard let data = drive.readDocument(matches[0].id) else { return .notDownloaded }
            return .bytes(data)
        }

        func create(_ name: String, contents: Data) throws {
            guard let children = queryChildrenChecked() else {
                throw AndroidBackupFolderError.failed("list_failed")
            }
            if children.contains(where: { $0.name == name && !isTrackedUnderAnotherName($0, name: name) }) ||
                runHandles[name] != nil ||
                seenReservedNames.contains(name) {
                throw AndroidBackupFolderError.failed("already_exists")
            }
            guard let id = drive.createDocument(name) else {
                if isReservedSlotName(name) { seenReservedNames.insert(name) }
                throw AndroidBackupFolderError.failed("create_failed")
            }
            let nameOk = drive.queryDisplayName(id) == name ||
                (queryChildrenChecked()?.contains(where: { $0.id == id && $0.name == name }) == true)
            if !nameOk {
                _ = drive.deleteDocument(id)
                throw AndroidBackupFolderError.failed("provider_renamed")
            }
            guard drive.writeDocument(id, bytes: contents) else {
                _ = drive.deleteDocument(id)
                throw AndroidBackupFolderError.failed("write_failed")
            }
            let expectedSD = SizeDigest(size: Int64(contents.count), digest: sha256(contents))
            runHandles[name] = TrackedDoc(id: id, createdByThisRun: true, previousName: nil, expectedSizeDigest: expectedSD)
        }

        func copy(localFile path: String, to name: String) throws {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            try create(name, contents: data)
        }

        func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
            guard let id = resolveHandleForRead(name), let data = drive.readDocument(id) else {
                throw AndroidBackupFolderError.failed("source_missing")
            }
            guard Int64(data.count) <= maxBytes else {
                throw AndroidBackupFolderError.failed("too_large")
            }
            try data.write(to: URL(fileURLWithPath: destPath), options: .atomic)
        }

        /// Shared Point 1 helper mirroring `SafBackupFolderBridge.confirmReturnedSetAsideMoveOrRestore`
        /// used by both `replace()` (R4) and `rename()` (moving today's file to a set-aside slot).
        private func confirmReturnedSetAsideMoveOrRestore(
            returnedId: String,
            targetName: String,
            setAsideName: String,
            expectedOldBytes: Int64,
            expectedOldDigest: String,
            failureCode: String,
            requireConfirmedBytes: Bool
        ) -> StageSetAsideResult {
            let stageDn = drive.queryDisplayName(returnedId)
            if stageDn == setAsideName {
                if !requireConfirmedBytes || matchesBytes(returnedId, size: expectedOldBytes, digest: expectedOldDigest) {
                    return .confirmed(id: returnedId)
                }
                return .failed(error: failureCode)
            }
            let afterStage = drive.queryChildren()
            let ownEntry = afterStage?.first(where: { $0.id == returnedId })
            if let ownEntry, ownEntry.name == setAsideName {
                if !requireConfirmedBytes || matchesBytes(ownEntry.id, size: expectedOldBytes, digest: expectedOldDigest) {
                    return .confirmed(id: ownEntry.id)
                }
                return .failed(error: failureCode)
            }
            let actualStageName = (ownEntry?.name ?? stageDn).flatMap { $0.isEmpty ? nil : $0 }
            guard let actualStageName, actualStageName != targetName else {
                return .failed(error: failureCode)
            }
            runHandles.removeValue(forKey: targetName)
            runHandles[actualStageName] = TrackedDoc(id: returnedId, createdByThisRun: false, previousName: targetName)
            guard matchesBytes(returnedId, size: expectedOldBytes, digest: expectedOldDigest) else {
                if isReservedSlotName(actualStageName) { seenReservedNames.insert(actualStageName) }
                return .failed(error: failureCode)
            }
            let preBack = drive.queryChildren()
            let occupied = preBack == nil || hasOtherDocumentNamed(preBack!, name: targetName, ownIds: [returnedId])
            var movedBack = false
            var reportedKeptName = actualStageName
            if !occupied {
                let back = drive.renameDocument(returnedId, to: targetName)
                let backCand = back ?? returnedId
                let backOwnIds: Set<String> = [backCand]
                let backDn = drive.queryDisplayName(backCand)
                let backListing = (backDn == targetName) ? nil : drive.queryChildren()
                let backMatched = backListing?.first(where: { $0.name == targetName && backOwnIds.contains($0.id) })
                let backNameOk = backDn == targetName || backMatched != nil
                if backNameOk, matchesBytes(backCand, size: expectedOldBytes, digest: expectedOldDigest) {
                    movedBack = true
                    runHandles.removeValue(forKey: actualStageName)
                    runHandles[targetName] = TrackedDoc(id: backMatched?.id ?? backCand, createdByThisRun: false, previousName: actualStageName)
                } else if let back {
                    let backOwnEntry = backListing?.first(where: { $0.id == back })
                    let newRealName = (backOwnEntry?.name ?? backDn).flatMap { (!$0.isEmpty && $0 != targetName) ? $0 : nil }
                    if let newRealName {
                        reportedKeptName = newRealName
                        runHandles.removeValue(forKey: actualStageName)
                        runHandles[newRealName] = TrackedDoc(id: backOwnEntry?.id ?? back, createdByThisRun: false, previousName: actualStageName)
                    }
                }
            }
            if !movedBack {
                if isReservedSlotName(reportedKeptName) { seenReservedNames.insert(reportedKeptName) }
                return .failed(error: "kept_as:\(reportedKeptName)")
            }
            return .failed(error: failureCode)
        }

        func rename(_ from: String, to: String) throws {
            lastRenamedTargetName = nil
            lastRenamedDoc = nil
            let trackedSrc = runHandles[from]
            let srcId: String
            let srcCreated: Bool
            if let tracked = trackedSrc {
                srcId = tracked.id
                srcCreated = tracked.createdByThisRun
            } else {
                guard let children = drive.queryChildren() else {
                    throw AndroidBackupFolderError.failed("list_failed")
                }
                let matches = children.filter { $0.name == from && !isTrackedUnderAnotherName($0, name: from) }
                guard matches.count == 1 else {
                    throw AndroidBackupFolderError.failed(matches.isEmpty ? "source_missing" : "ambiguous_source")
                }
                srcId = matches[0].id
                srcCreated = false
            }
            if let existingDest = runHandles[to], existingDest.id != srcId {
                throw AndroidBackupFolderError.failed("destination_exists")
            }
            if seenReservedNames.contains(to) && runHandles[to]?.id != srcId {
                throw AndroidBackupFolderError.failed("destination_exists")
            }
            guard let pre = queryChildrenChecked() else {
                throw AndroidBackupFolderError.failed("list_failed")
            }
            if to.contains(".set-aside-") {
                if trackedSrc == nil, let obs = observedExistingDocs[from], obs != srcId {
                    throw AndroidBackupFolderError.failed("source_changed")
                }
                let srcShownAtFrom = pre.contains(where: { $0.name == from && $0.id == srcId })
                if !srcShownAtFrom || hasOtherDocumentNamed(pre, name: from, ownIds: [srcId]) {
                    throw AndroidBackupFolderError.failed("source_moved_or_missing")
                }
            }
            if hasOtherDocumentNamed(pre, name: to, ownIds: [srcId]) {
                throw AndroidBackupFolderError.failed("destination_exists")
            }
            // Final check Point 1 & Follow-up (8312843695):
            // - Set-aside move: read today's bytes LAST right before renameDocument.
            // - This run's temp copy rename: read temp bytes right before renameDocument; on mismatch
            //   rename nothing and delete nothing.
            var preMoveOldCheck: SizeDigest? = nil
            if to.contains(".set-aside-") {
                if trackedSrc == nil, let expectedSizeDigest = observedExistingSizeAndDigest[from] {
                    guard let liveCheck = streamSizeAndDigest(srcId), liveCheck == expectedSizeDigest else {
                        throw AndroidBackupFolderError.failed("source_bytes_changed")
                    }
                    preMoveOldCheck = liveCheck
                } else {
                    guard let liveCheck = streamSizeAndDigest(srcId) else {
                        throw AndroidBackupFolderError.failed("digest_failed")
                    }
                    preMoveOldCheck = liveCheck
                }
            } else if let trackedSrc, trackedSrc.createdByThisRun, let expectedNew = trackedSrc.expectedSizeDigest {
                guard let liveNew = streamSizeAndDigest(srcId), liveNew == expectedNew else {
                    throw AndroidBackupFolderError.failed("new_file_mismatch")
                }
            }
            let renamed = drive.renameDocument(srcId, to: to)
            let confirmedId: String
            if to.contains(".set-aside-"), let renamed, let preMoveOldCheck {
                switch confirmReturnedSetAsideMoveOrRestore(
                    returnedId: renamed,
                    targetName: from,
                    setAsideName: to,
                    expectedOldBytes: preMoveOldCheck.size,
                    expectedOldDigest: preMoveOldCheck.digest,
                    failureCode: "rename_name_mismatch",
                    requireConfirmedBytes: false
                ) {
                case .confirmed(let id):
                    confirmedId = id
                case .failed(let err):
                    throw AndroidBackupFolderError.failed(err)
                }
            } else {
                let cand = renamed ?? srcId
                let ok = drive.queryDisplayName(cand) == to ||
                    (queryChildrenChecked()?.contains(where: { $0.name == to && ($0.id == cand || (renamed == nil && $0.id == srcId)) }) == true)
                guard ok else {
                    throw AndroidBackupFolderError.failed(renamed == nil ? "rename_failed" : "rename_name_mismatch")
                }
                confirmedId = cand
            }
            runHandles.removeValue(forKey: from)
            if isReservedSlotName(to) { seenReservedNames.insert(to) }
            let next = TrackedDoc(
                id: confirmedId,
                createdByThisRun: srcCreated,
                previousName: from,
                expectedSizeDigest: trackedSrc?.expectedSizeDigest
            )
            runHandles[to] = next
            if srcCreated {
                lastRenamedTargetName = to
                lastRenamedDoc = next
            }
        }

        func moveOwnRenamedAside(_ name: String) throws {
            guard lastRenamedTargetName == name, let doc = lastRenamedDoc else {
                throw AndroidBackupFolderError.failed("not_own_renamed")
            }
            lastRenamedTargetName = nil
            lastRenamedDoc = nil
            guard let cur = drive.queryChildren() else {
                throw AndroidBackupFolderError.failed("list_failed")
            }
            let dn = drive.queryDisplayName(doc.id)
            let listedHere = cur.contains(where: { $0.name == name && $0.id == doc.id })
            if dn != name && !listedHere {
                throw AndroidBackupFolderError.failed("foreign_or_missing")
            }
            if !listedHere && cur.contains(where: { $0.name == name && $0.id != doc.id }) {
                throw AndroidBackupFolderError.failed("foreign_or_missing")
            }
            let curNames = Set(cur.map(\.name))
            guard let aborted = (1...99).map({ ".\(name).aborted-\($0).tmp" })
                .first(where: { !curNames.contains($0) && runHandles[$0] == nil }) else {
                throw AndroidBackupFolderError.failed("no_aborted_name")
            }
            let moved = drive.renameDocument(doc.id, to: aborted)
            let cand = moved ?? doc.id
            let movedOk = drive.queryDisplayName(cand) == aborted ||
                (drive.queryChildren()?.contains(where: { $0.name == aborted && $0.id == cand }) == true)
            guard movedOk else { throw AndroidBackupFolderError.failed("aborted_move_failed") }
            runHandles.removeValue(forKey: name)
            runHandles[aborted] = TrackedDoc(id: cand, createdByThisRun: true, previousName: name)
        }

        func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
            guard !expectedDigest.isEmpty, name.hasPrefix("."), name.hasSuffix(".tmp"),
                  let tracked = runHandles[name], tracked.createdByThisRun else {
                throw AndroidBackupFolderError.failed("not_own_temp")
            }
            if let dn = drive.queryDisplayName(tracked.id), dn != name {
                let listedHere = drive.queryChildren()?.contains(where: { $0.name == name && $0.id == tracked.id }) == true
                if !listedHere { throw AndroidBackupFolderError.failed("name_changed") }
            }
            guard let check = streamSizeAndDigest(tracked.id), check.digest == expectedDigest else {
                throw AndroidBackupFolderError.failed("digest_mismatch")
            }
            let deleted = drive.deleteDocument(tracked.id)
            if deleted || streamSizeAndDigest(tracked.id) == nil {
                runHandles.removeValue(forKey: name)
                if lastRenamedTargetName == name {
                    lastRenamedTargetName = nil
                    lastRenamedDoc = nil
                }
            } else {
                throw AndroidBackupFolderError.failed("delete_failed")
            }
        }

        func replace(_ targetName: String, with fromName: String, expecting expectedOldDigest: String) throws {
            guard !expectedOldDigest.isEmpty,
                  let expectedNewDigest, !expectedNewDigest.isEmpty,
                  expectedNewBytes > 0, !setAsideCandidates.isEmpty else {
                throw AndroidBackupFolderError.failed("invalid_expected_copy")
            }
            let initList = drive.queryChildren()
            let targetId: String
            if let t = runHandles[targetName] {
                targetId = t.id
            } else {
                guard let list = initList else { throw AndroidBackupFolderError.failed("list_failed") }
                let m = list.filter { $0.name == targetName && !isTrackedUnderAnotherName($0, name: targetName) }
                guard m.count == 1 else { throw AndroidBackupFolderError.failed("target_missing") }
                targetId = m[0].id
            }
            let sourceId: String
            if let s = runHandles[fromName] {
                sourceId = s.id
            } else {
                guard let list = initList else { throw AndroidBackupFolderError.failed("list_failed") }
                let m = list.filter { $0.name == fromName && !isTrackedUnderAnotherName($0, name: fromName) }
                guard m.count == 1 else { throw AndroidBackupFolderError.failed("source_missing") }
                sourceId = m[0].id
            }
            // Final check Point 1: Check temp copy FIRST, fresh listing with name/occupant checks
            // next, then read today's file LAST right before renameDocument with nothing in between.
            guard let srcCheck = streamSizeAndDigest(sourceId),
                  srcCheck.size == expectedNewBytes, srcCheck.digest == expectedNewDigest else {
                throw AndroidBackupFolderError.failed("new_file_mismatch")
            }
            guard let preStage = queryChildrenChecked() else {
                throw AndroidBackupFolderError.failed("list_failed")
            }
            let preStageNames = Set(preStage.map(\.name))
            guard let setAsideName = setAsideCandidates.first(where: {
                !preStageNames.contains($0) && runHandles[$0] == nil && !seenReservedNames.contains($0)
            }) else {
                throw AndroidBackupFolderError.failed("no_set_aside_name")
            }
            let targetShownAtName = preStage.contains(where: { $0.name == targetName && $0.id == targetId })
            if !targetShownAtName {
                throw AndroidBackupFolderError.failed("target_moved_or_missing")
            }
            if hasOtherDocumentNamed(preStage, name: targetName, ownIds: [targetId]) {
                throw AndroidBackupFolderError.failed("target_ambiguous")
            }
            guard let oldCheck = streamSizeAndDigest(targetId) else {
                throw AndroidBackupFolderError.failed("digest_failed")
            }
            if oldCheck.digest != expectedOldDigest ||
                (runHandles[targetName] == nil &&
                    observedExistingSizeAndDigest[targetName] != nil &&
                    oldCheck != observedExistingSizeAndDigest[targetName]) {
                throw PhoneBackupFileChanged()
            }
            let expectedOldBytes = oldCheck.size
            let staged = drive.renameDocument(targetId, to: setAsideName)
            var confirmedOldId: String?
            if let staged {
                // Shared Point 1 helper (8311893258 & 8312843695).
                switch confirmReturnedSetAsideMoveOrRestore(
                    returnedId: staged,
                    targetName: targetName,
                    setAsideName: setAsideName,
                    expectedOldBytes: expectedOldBytes,
                    expectedOldDigest: expectedOldDigest,
                    failureCode: "stage_rename_failed",
                    requireConfirmedBytes: true
                ) {
                case .confirmed(let id):
                    confirmedOldId = id
                case .failed(let err):
                    throw AndroidBackupFolderError.failed(err)
                }
            } else {
                // Lost reply (renameDocument returned nil): keep the present lookup and never swap/delete.
                if drive.queryDisplayName(targetId) == setAsideName,
                   matchesBytes(targetId, size: expectedOldBytes, digest: expectedOldDigest) {
                    confirmedOldId = targetId
                }
                if confirmedOldId == nil, let afterStage = drive.queryChildren() {
                    if let m = afterStage.first(where: { e in
                        e.name == setAsideName && (e.id == targetId || matchesBytes(e.id, size: expectedOldBytes, digest: expectedOldDigest))
                    }), matchesBytes(m.id, size: expectedOldBytes, digest: expectedOldDigest) {
                        confirmedOldId = m.id
                    }
                }
                if let oldId = confirmedOldId {
                    runHandles.removeValue(forKey: targetName)
                    runHandles[setAsideName] = TrackedDoc(id: oldId, createdByThisRun: false, previousName: targetName)
                    let bytesOk = matchesBytes(oldId, size: expectedOldBytes, digest: expectedOldDigest)
                    let preBack = bytesOk ? drive.queryChildren() : nil
                    let occupied = preBack == nil || hasOtherDocumentNamed(preBack!, name: targetName, ownIds: [oldId])
                    var movedBack = false
                    if bytesOk && !occupied {
                        let back = drive.renameDocument(oldId, to: targetName)
                        let backCand = back ?? oldId
                        let nameOk = drive.queryDisplayName(backCand) == targetName ||
                            (drive.queryChildren()?.contains(where: { $0.name == targetName && $0.id == backCand }) == true)
                        if nameOk, matchesBytes(backCand, size: expectedOldBytes, digest: expectedOldDigest) {
                            movedBack = true
                            runHandles.removeValue(forKey: setAsideName)
                            runHandles[targetName] = TrackedDoc(id: backCand, createdByThisRun: false, previousName: setAsideName)
                        }
                    }
                    if !movedBack {
                        if isReservedSlotName(setAsideName) { seenReservedNames.insert(setAsideName) }
                        throw AndroidBackupFolderError.failed("kept_as:\(setAsideName)")
                    }
                }
                throw AndroidBackupFolderError.failed("stage_rename_failed")
            }
            let stagedOldId = confirmedOldId!
            var keptOldName = setAsideName
            runHandles.removeValue(forKey: targetName)
            runHandles[setAsideName] = TrackedDoc(id: stagedOldId, createdByThisRun: false, previousName: targetName)

            func rollback(swappedNewId: String?, swapRenameAttemptedWithNoHandle: Bool = false) -> Bool {
                guard let cur = drive.queryChildren() else { return false }
                let ownNewIds: Set<String>
                if let swappedNewId {
                    ownNewIds = [swappedNewId]
                } else if swapRenameAttemptedWithNoHandle {
                    ownNewIds = [sourceId]
                } else {
                    ownNewIds = []
                }
                let atTarget = cur.filter { $0.name == targetName && $0.id != stagedOldId }
                var toMove: [String] = []
                for occ in atTarget {
                    let isOurNew = ownNewIds.contains(occ.id) ||
                        (swappedNewId == nil && swapRenameAttemptedWithNoHandle &&
                            matchesBytes(occ.id, size: expectedNewBytes, digest: expectedNewDigest))
                    if !isOurNew { return false }
                    if !toMove.contains(occ.id) { toMove.append(occ.id) }
                }
                if let swappedNewId, drive.queryDisplayName(swappedNewId) == targetName, !toMove.contains(swappedNewId) {
                    toMove.append(swappedNewId)
                }
                if !toMove.isEmpty {
                    var curNames = Set(cur.map(\.name))
                    for ownH in toMove {
                        let aborted = (1...99).map { ".\(targetName).aborted-\($0).tmp" }
                            .first { !curNames.contains($0) && runHandles[$0] == nil && !seenReservedNames.contains($0) }
                        var cleared = false
                        if let aborted {
                            curNames.insert(aborted)
                            let moved = drive.renameDocument(ownH, to: aborted)
                            let cand = moved ?? ownH
                            let ok = drive.queryDisplayName(cand) == aborted ||
                                (drive.queryChildren()?.contains(where: { $0.name == aborted && $0.id == cand }) == true)
                            if ok {
                                cleared = true
                                runHandles.removeValue(forKey: fromName)
                                runHandles.removeValue(forKey: targetName)
                                seenReservedNames.insert(aborted)
                                runHandles[aborted] = TrackedDoc(id: cand, createdByThisRun: true, previousName: targetName)
                            }
                        }
                        if !cleared {
                            guard matchesBytes(ownH, size: expectedNewBytes, digest: expectedNewDigest) else { return false }
                            _ = drive.deleteDocument(ownH)
                            if streamSizeAndDigest(ownH) != nil { return false }
                            runHandles.removeValue(forKey: fromName)
                            runHandles.removeValue(forKey: targetName)
                        }
                    }
                }
                guard matchesBytes(stagedOldId, size: expectedOldBytes, digest: expectedOldDigest) else { return false }
                guard let preRestore = drive.queryChildren(),
                      !hasOtherDocumentNamed(preRestore, name: targetName, ownIds: [stagedOldId]) else { return false }
                let restored = drive.renameDocument(stagedOldId, to: targetName)
                let restCand = restored ?? stagedOldId
                let restDn = drive.queryDisplayName(restCand)
                let restListing = (restDn == targetName) ? nil : drive.queryChildren()
                let restMatched = restListing?.first(where: { $0.name == targetName && $0.id == restCand })
                let restOk = restDn == targetName || restMatched != nil
                if !restOk {
                    if let restored {
                        let restOwnEntry = restListing?.first(where: { $0.id == restored })
                        if let realName = (restOwnEntry?.name ?? restDn).flatMap({ (!$0.isEmpty && $0 != targetName) ? $0 : nil }) {
                            keptOldName = realName
                            runHandles.removeValue(forKey: setAsideName)
                            runHandles[realName] = TrackedDoc(id: restOwnEntry?.id ?? restored, createdByThisRun: false, previousName: setAsideName)
                        }
                    }
                    return false
                }
                guard matchesBytes(restCand, size: expectedOldBytes, digest: expectedOldDigest) else { return false }
                runHandles.removeValue(forKey: setAsideName)
                runHandles[targetName] = TrackedDoc(id: restMatched?.id ?? restCand, createdByThisRun: false, previousName: setAsideName)
                return true
            }

            let preSwap = drive.queryChildren()
            if preSwap == nil || hasOtherDocumentNamed(preSwap!, name: targetName, ownIds: [stagedOldId]) {
                let rolled = (preSwap == nil) ? rollback(swappedNewId: nil) : false
                if !rolled { seenReservedNames.insert(keptOldName) }
                throw AndroidBackupFolderError.failed(rolled ? "swap_rename_failed" : "kept_as:\(keptOldName)")
            }
            // Point 2 (8311893258): Re-read temporary copy right after preSwap listing and right
            // BEFORE drive.renameDocument(sourceId, to: targetName) with nothing in between.
            guard let preSwapSrc = streamSizeAndDigest(sourceId),
                  preSwapSrc.size == expectedNewBytes,
                  preSwapSrc.digest == expectedNewDigest else {
                let rolled = rollback(swappedNewId: nil)
                if !rolled { seenReservedNames.insert(keptOldName) }
                throw AndroidBackupFolderError.failed(rolled ? "new_file_mismatch" : "kept_as:\(keptOldName)")
            }
            let swapped = drive.renameDocument(sourceId, to: targetName)
            let swapCand = swapped ?? sourceId
            var finalId: String?
            if drive.queryDisplayName(swapCand) == targetName,
               matchesBytes(swapCand, size: expectedNewBytes, digest: expectedNewDigest) {
                finalId = swapCand
            }
            if finalId == nil, let afterSwap = drive.queryChildren() {
                if let swapped {
                    if let m = afterSwap.first(where: { e in
                        e.name == targetName && e.id != stagedOldId && e.id == swapped
                    }), matchesBytes(m.id, size: expectedNewBytes, digest: expectedNewDigest) {
                        finalId = m.id
                    }
                } else {
                    if let m = afterSwap.first(where: { e in
                        e.name == targetName && e.id != stagedOldId && (
                            e.id == sourceId || matchesBytes(e.id, size: expectedNewBytes, digest: expectedNewDigest)
                        )
                    }), matchesBytes(m.id, size: expectedNewBytes, digest: expectedNewDigest) {
                        finalId = m.id
                    }
                }
            }
            guard let finalId else {
                let rolled = rollback(swappedNewId: swapped, swapRenameAttemptedWithNoHandle: swapped == nil)
                if !rolled { seenReservedNames.insert(keptOldName) }
                throw AndroidBackupFolderError.failed(rolled ? "final_verify_failed" : "kept_as:\(keptOldName)")
            }
            let postSwap = queryChildrenChecked()
            let ownNewIds: Set<String> = (swapped != nil) ? [finalId, swapped!] : [finalId, sourceId]
            let allOwn = ownNewIds.union([stagedOldId])
            if postSwap == nil {
                let rolled = rollback(swappedNewId: finalId)
                if !rolled { seenReservedNames.insert(keptOldName) }
                throw AndroidBackupFolderError.failed(rolled ? "final_verify_failed" : "kept_as:\(keptOldName)")
            }
            if hasOtherDocumentNamed(postSwap!, name: targetName, ownIds: allOwn) {
                let curNames = Set(postSwap!.map(\.name))
                if let aborted = (1...99).map({ ".\(targetName).aborted-\($0).tmp" })
                    .first(where: { !curNames.contains($0) && runHandles[$0] == nil && !seenReservedNames.contains($0) }) {
                    if let moved = drive.renameDocument(finalId, to: aborted),
                       drive.queryDisplayName(moved) == aborted {
                        runHandles.removeValue(forKey: fromName)
                        seenReservedNames.insert(aborted)
                        runHandles[aborted] = TrackedDoc(id: moved, createdByThisRun: true, previousName: targetName)
                    }
                }
                seenReservedNames.insert(keptOldName)
                throw AndroidBackupFolderError.failed("kept_as:\(keptOldName)")
            }
            let newShownAtTarget = postSwap!.contains(where: { $0.name == targetName && ownNewIds.contains($0.id) })
            if !newShownAtTarget {
                let rolled = rollback(swappedNewId: finalId)
                if !rolled { seenReservedNames.insert(keptOldName) }
                throw AndroidBackupFolderError.failed(rolled ? "final_verify_failed" : "kept_as:\(keptOldName)")
            }
            if stagedOldId != finalId, matchesBytes(stagedOldId, size: expectedOldBytes, digest: expectedOldDigest) {
                _ = drive.deleteDocument(stagedOldId)
            }
            runHandles.removeValue(forKey: fromName)
            runHandles.removeValue(forKey: setAsideName)
            runHandles[targetName] = TrackedDoc(id: finalId, createdByThisRun: true, previousName: fromName)
        }

        func size(of name: String) throws -> Int64 {
            guard let id = resolveHandleForRead(name), let chk = streamSizeAndDigest(id) else {
                throw AndroidBackupFolderError.failed("size_failed")
            }
            if runHandles[name] == nil && observedExistingSizeAndDigest[name] == nil {
                observedExistingSizeAndDigest[name] = chk
            }
            return chk.size
        }

        func digest(of name: String) throws -> String {
            guard let id = resolveHandleForRead(name), let chk = streamSizeAndDigest(id) else {
                throw AndroidBackupFolderError.failed("digest_failed")
            }
            if runHandles[name] == nil && observedExistingSizeAndDigest[name] == nil {
                observedExistingSizeAndDigest[name] = chk
            }
            return chk.digest
        }
    }

    /// Round 4 Swift Engine comprehensive fault-matrix table test: runs ALL 9 online-drive faults
    /// at EVERY drive call across ALL 3 ways (first copy, replace, set aside) for both single-call
    /// and sticky durations directly through the REAL `AndroidBackupRuntime.runBackup`,
    /// `PhoneBackupSave.save`, `NoSpaceTrackingFolderAccess`, `RingDatabase`, `BackupLock`, and
    /// `AndroidBackupRuntime.restoreBackup`, plus a conflict-rename check on Way 2.
    func testRound4SwiftEngineFaultTableAcrossAllNineFaultsAllCallsAndAllThreeWays() throws {
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0x41, count: 32)
        let salt1 = Data(repeating: 0x42, count: 16)
        let key2 = Data(repeating: 0x51, count: 32)
        let salt2 = Data(repeating: 0x52, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:10:00Z")
        let t3 = fixedDate("2026-11-16T14:20:00Z")
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAsideNames = Set(PhoneBackupName(day: RingDay(iso: "2026-11-16")!).setAsideNames)
        let folderUri = "content://test/r4-swift-table"
        let scratch = tempDir.appendingPathComponent("swift-table-scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        // 1. Create minimal template SQLite databases (empty, old -> new -> retry) once.
        let emptyDBTemplate = scratch.appendingPathComponent("tpl-empty.db")
        let oldDBTemplate = scratch.appendingPathComponent("tpl-old.db")
        let newDBTemplate = scratch.appendingPathComponent("tpl-new.db")
        let retryDBTemplate = scratch.appendingPathComponent("tpl-retry.db")
        do {
            _ = try RingDatabase(path: emptyDBTemplate.path)
            let db = try RingDatabase(path: oldDBTemplate.path)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            try db.upsertSleep([SleepSession(start: WallMinute(iso: "2026-11-15T23:00")!, end: WallMinute(iso: "2026-11-16T06:00")!, stages: [])])
        }
        try FileManager.default.copyItem(at: oldDBTemplate, to: newDBTemplate)
        do {
            let db = try RingDatabase(path: newDBTemplate.path)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 72)])
        }
        try FileManager.default.copyItem(at: newDBTemplate, to: retryDBTemplate)
        do {
            let db = try RingDatabase(path: retryDBTemplate.path)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T10:00")!, value: 78)])
        }

        // 2. Seed initial marker, old locked backup, and saved AndroidBackupConfig snapshots once.
        let seedStorage = scratch.appendingPathComponent("seed-storage", isDirectory: true)
        try FileManager.default.createDirectory(at: seedStorage, withIntermediateDirectories: true)
        let seedDrive = FaultySwiftDrive(todayName: todayName)
        let seedBridge = FaultySwiftSafBridge(drive: seedDrive, scratchDir: scratch)
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: seedStorage.path, dbPath: oldDBTemplate.path,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: seedBridge
            ).data?.accepted,
            true
        )
        let firstCopyConfigBytes = try Data(contentsOf: AndroidBackupStore.fileURL(in: seedStorage.path))
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: seedStorage.path, dbPath: oldDBTemplate.path, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: FaultySwiftSafBridge(drive: seedDrive, scratchDir: scratch), sealer: sealer
            ).data?.saved,
            true
        )
        let existingConfigBytes = try Data(contentsOf: AndroidBackupStore.fileURL(in: seedStorage.path))
        let markerBytes = try XCTUnwrap(seedDrive.docs.values.first(where: { $0.name == PhoneBackupFolder.markerName })?.bytes)
        let oldLockedBytes = try XCTUnwrap(seedDrive.docs.values.first(where: { $0.name == todayName })?.bytes)
        let bystanderBytes = Data("bystander-notes-must-never-change".utf8)

        // Helper: restore a backup blob via REAL AndroidBackupRuntime.restoreBackup and return restored HR values.
        func restoreHRValues(from bytes: Data, key: Data) -> Set<Int>? {
            let rDir = scratch.appendingPathComponent("rest-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: rDir) }
            guard (try? FileManager.default.createDirectory(at: rDir, withIntermediateDirectories: true)) != nil else { return nil }
            let src = rDir.appendingPathComponent("copy.db.gz")
            guard (try? bytes.write(to: src)) != nil else { return nil }
            let rDBURL = rDir.appendingPathComponent("ring.db")
            guard (try? FileManager.default.copyItem(at: emptyDBTemplate, to: rDBURL)) != nil else { return nil }
            let rDB = rDBURL.path
            let res = AndroidBackupRuntime.restoreBackup(
                storageDir: rDir.path, dbPath: rDB, sourcePath: src.path,
                timeZoneID: "America/Chicago", keyBytes: key, now: t3, sealer: sealer
            )
            guard res.data?.restored == true else { return nil }
            guard let db = try? RingDatabase(path: rDB) else { return nil }
            let rows = (try? db.connection.query("SELECT value FROM samples WHERE kind='hr'")) ?? []
            return Set(rows.compactMap { $0[0].int })
        }

        // Verify the seeded oldLockedBytes restores cleanly once up front.
        XCTAssertEqual(restoreHRValues(from: oldLockedBytes, key: key1), Set([60]))

        func makeCaseFixture(way: SwiftTableWay, caseStorage: URL) throws -> FaultySwiftDrive {
            try FileManager.default.createDirectory(at: caseStorage, withIntermediateDirectories: true)
            let cfgURL = AndroidBackupStore.fileURL(in: caseStorage.path)
            try (way == .firstCopy ? firstCopyConfigBytes : existingConfigBytes).write(to: cfgURL)
            let dbURL = caseStorage.appendingPathComponent("ring.db")
            try FileManager.default.copyItem(at: newDBTemplate, to: dbURL)

            let drive = FaultySwiftDrive(todayName: todayName)
            drive.seedDoc(id: "doc-bystander", name: "notes-keep-me.txt", bytes: bystanderBytes, protect: true)
            if way != .firstCopy {
                drive.seedDoc(id: "doc-marker", name: PhoneBackupFolder.markerName, bytes: markerBytes, protect: true)
                drive.seedDoc(id: "doc-old-today", name: todayName, bytes: oldLockedBytes, protect: false)
            }
            return drive
        }

        // 3. Measure exact baseline drive call count for each of the 3 ways.
        var baselineCalls: [SwiftTableWay: Int] = [:]
        for way in SwiftTableWay.allCases {
            let dir = scratch.appendingPathComponent("base-\(way.rawValue)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let drive = try makeCaseFixture(way: way, caseStorage: dir)
            let useKey = (way == .setAside) ? key2 : key1
            let useSalt = (way == .setAside) ? salt2 : salt1
            let out = AndroidBackupRuntime.runBackup(
                storageDir: dir.path, dbPath: dir.appendingPathComponent("ring.db").path,
                expectedFolderUri: folderUri, timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: useKey, saltBytes: useSalt, rounds: 600_000, now: t2,
                folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch), sealer: sealer
            )
            XCTAssertEqual(out.data?.saved, true, "Baseline \(way.rawValue) must save cleanly: \(String(describing: out))")
            XCTAssertGreaterThan(drive.callCount, 0)
            baselineCalls[way] = drive.callCount
        }

        // 4. Run full matrix: way × fault × duration × every drive call index!
        var totalCases = 0
        var exceptions: [SwiftAgreedRetryException: Int] = [:]
        let caseDir = scratch.appendingPathComponent("active-case", isDirectory: true)

        for way in SwiftTableWay.allCases {
            let maxCalls = baselineCalls[way]!
            let useKey = (way == .setAside) ? key2 : key1
            let useSalt = (way == .setAside) ? salt2 : salt1
            let expectedNewHR: Set<Int> = [60, 72]

            for fault in SwiftTableFault.allCases {
                for duration in SwiftTableDuration.allCases {
                    for callIdx in 1...maxCalls {
                        totalCases += 1
                        let cid = "way=\(way.rawValue) fault=\(fault.rawValue) dur=\(duration.rawValue) call=\(callIdx)/\(maxCalls)"
                        try? FileManager.default.removeItem(at: caseDir)
                        let drive = try makeCaseFixture(way: way, caseStorage: caseDir)
                        drive.fault = (kind: fault, triggerCall: callIdx, duration: duration)

                        let env = AndroidBackupRuntime.runBackup(
                            storageDir: caseDir.path, dbPath: caseDir.appendingPathComponent("ring.db").path,
                            expectedFolderUri: folderUri, timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                            keyBytes: useKey, saltBytes: useSalt, rounds: 600_000, now: t2,
                            folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch), sealer: sealer
                        )
                        let payload = try XCTUnwrap(env.data, "\(cid): missing payload")
                        drive.clearFaults()

                        // INVARIANT 1: Every protected document (marker, bystander, injected foreign) is untouched!
                        for (protId, want) in drive.protectedDocs {
                            let live = drive.docs[protId]
                            XCTAssertNotNil(live, "\(cid): protected \(protId) was deleted!")
                            XCTAssertEqual(live?.name, want.name, "\(cid): protected \(protId) was renamed!")
                            XCTAssertEqual(live?.bytes, want.bytes, "\(cid): protected \(protId) bytes changed!")
                        }

                        let visibleBackups = drive.docs.values.filter { $0.name == todayName || setAsideNames.contains($0.name) }
                        let docsAtToday = drive.docs.values.filter { $0.name == todayName }

                        var caseRestoreCache: [Data: Set<Int>?] = [:]
                        func cachedRestoreHR(from bytes: Data, key: Data) -> Set<Int>? {
                            let cacheKey = key + bytes
                            if let hit = caseRestoreCache[cacheKey] { return hit }
                            let res = restoreHRValues(from: bytes, key: key)
                            caseRestoreCache[cacheKey] = res
                            return res
                        }

                        // INVARIANT 2: A visible full copy restores (except when drive itself flipped a byte of the old copy during its move and the new copy didn't save).
                        if way != .firstCopy {
                            let hasExactOld = visibleBackups.contains { $0.bytes == oldLockedBytes }
                            let hasRestorableNew = visibleBackups.contains {
                                $0.bytes != oldLockedBytes && cachedRestoreHR(from: $0.bytes, key: useKey) == expectedNewHR
                            }
                            let oldCorruptedByDriveDuringMove = (fault == .oneByteChanged && !payload.saved)
                            if !oldCorruptedByDriveDuringMove {
                                XCTAssertTrue(
                                    hasExactOld || hasRestorableNew,
                                    "\(cid): no full visible restorable backup! visible=\(visibleBackups.map(\.name))"
                                )
                            }
                        }

                        // INVARIANT 3: If Raavu says saved, today's file uniquely exists and restores exact new readings!
                        if payload.saved {
                            XCTAssertEqual(docsAtToday.count, 1, "\(cid): saved=true must have exactly 1 doc at todayName")
                            if let doc = docsAtToday.first {
                                XCTAssertEqual(
                                    cachedRestoreHR(from: doc.bytes, key: useKey),
                                    expectedNewHR,
                                    "\(cid): saved=true todayName must restore new HR readings"
                                )
                            }
                        }

                        // INVARIANT 4: Every sentence is strictly true for the real files on the drive!
                        if let status = payload.statusMessage, status.hasPrefix("An earlier backup was kept as ") {
                            let sa = try XCTUnwrap(payload.setAsideName, "\(cid): kept status must name setAsideName")
                            let m = drive.docs.values.filter { $0.name == sa }
                            XCTAssertEqual(m.count, 1, "\(cid): 'kept as \(sa)' requires \(sa) on drive")
                            XCTAssertEqual(m.first?.bytes, oldLockedBytes, "\(cid): 'kept as \(sa)' must hold exact old backup")
                        }
                        if let prob = payload.problemMessage, prob.contains("still safe as ") {
                            let sa = try XCTUnwrap(payload.setAsideName, "\(cid): still safe must name setAsideName")
                            let m = drive.docs.values.filter { $0.name == sa }
                            XCTAssertEqual(m.count, 1, "\(cid): 'still safe as \(sa)' requires \(sa) on drive")
                            XCTAssertEqual(m.first?.bytes, oldLockedBytes, "\(cid): 'still safe as \(sa)' must hold exact old backup")
                        }
                        if !payload.saved && payload.problemMessage == AndroidWording.backupProblem(.notSaved) && way != .firstCopy {
                            XCTAssertTrue(
                                docsAtToday.contains(where: { $0.bytes == oldLockedBytes }),
                                "\(cid): plain notSaved without warning requires old copy intact at todayName!"
                            )
                        }

                        // INVARIANT 5: Healthy same-day retry saves cleanly (except explicitly agreed exceptions)!
                        let dbURL = caseDir.appendingPathComponent("ring.db")
                        try? FileManager.default.removeItem(at: dbURL)
                        try FileManager.default.copyItem(at: retryDBTemplate, to: dbURL)
                        let retryEnv = AndroidBackupRuntime.runBackup(
                            storageDir: caseDir.path, dbPath: dbURL.path,
                            expectedFolderUri: folderUri, timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t3,
                            folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch), sealer: sealer
                        )
                        let retry = try XCTUnwrap(retryEnv.data, "\(cid): retry missing payload")
                        if retry.saved {
                            let afterToday = drive.docs.values.filter { $0.name == todayName }
                            XCTAssertEqual(afterToday.count, 1, "\(cid): retry saved must have 1 todayName")
                            if let doc = afterToday.first {
                                XCTAssertEqual(
                                    restoreHRValues(from: doc.bytes, key: key2),
                                    Set([60, 72, 78]),
                                    "\(cid): retry saved todayName must restore retry readings"
                                )
                            }
                        } else {
                            let foreignAtToday = docsAtToday.contains { drive.protectedDocs[$0.id] != nil }
                            let foreignMarker = drive.docs.values.contains {
                                $0.name == PhoneBackupFolder.markerName && drive.protectedDocs[$0.id] != nil && $0.id != "doc-marker"
                            }
                            let ownUnrecordedNew = !payload.saved && docsAtToday.contains {
                                $0.bytes != oldLockedBytes && cachedRestoreHR(from: $0.bytes, key: useKey) == expectedNewHR
                            }
                            let corruptedOwn = !payload.saved && fault == .oneByteChanged && !docsAtToday.isEmpty
                            if way == .firstCopy && retry.problemCode == "other_owner" && (foreignAtToday || foreignMarker) {
                                // Empty folder (no marker yet) received an injected foreign backup or foreign marker:
                                // PhoneBackupFolder.verdict rightly refuses to claim another owner's folder!
                                exceptions[.foreignInEmptyFolder, default: 0] += 1
                            } else if retry.problemCode == "today_taken" && foreignAtToday {
                                exceptions[.foreignDocAtToday, default: 0] += 1
                            } else if retry.problemCode == "today_taken" && ownUnrecordedNew {
                                exceptions[.unrecordedOwnNewCopyAtToday, default: 0] += 1
                            } else if retry.problemCode == "today_taken" && corruptedOwn {
                                exceptions[.unrecordedCorruptedFileAtToday, default: 0] += 1
                            } else {
                                XCTFail("\(cid): healthy retry failed outside agreed exceptions! first=\(payload) retry=\(retry)")
                            }
                        }
                    }
                }
            }
        }

        let baseSummary = baselineCalls.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: ", ")
        let excSummary = exceptions.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: ", ")
        print("SWIFT_FAULT_TABLE_SUMMARY totalCases=\(totalCases) baselineCalls={\(baseSummary)} exceptions={\(excSummary)}")
        XCTAssertGreaterThan(totalCases, 500)
        XCTAssertEqual(exceptions[.unrecordedCorruptedFileAtToday] ?? 0, 0)

        // 5. Conflict-rename check on Way 2: drive silently renames set-aside-1 -> "set-aside-1 (1)"
        //    after rename -> engine MUST output backupSetAsideUncheckedMessage, NEVER "kept"!
        try? FileManager.default.removeItem(at: caseDir)
        let crDrive = try makeCaseFixture(way: .setAside, caseStorage: caseDir)
        final class ConflictRenameAccess: AndroidVerifiedReplaceFolderAccess {
            let inner: FaultySwiftSafBridge
            let drive: FaultySwiftDrive
            let setAside1: String
            init(_ inner: FaultySwiftSafBridge, _ drive: FaultySwiftDrive, _ setAside1: String) {
                self.inner = inner; self.drive = drive; self.setAside1 = setAside1
            }
            func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
                inner.setExpectedNewCopy(digest: digest, bytes: bytes, setAsideNames: setAsideNames)
            }
            func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
                try inner.copyToLocalFile(name, toPath: destPath, maxBytes: maxBytes)
            }
            func moveOwnRenamedAside(_ name: String) throws { try inner.moveOwnRenamedAside(name) }
            func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
                try inner.deleteOwnTemp(name, expectedDigest: expectedDigest)
            }
            func list() throws -> [ListedBackup] { try inner.list() }
            func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { inner.readMarker(listed: listed) }
            func create(_ name: String, contents: Data) throws { try inner.create(name, contents: contents) }
            func copy(localFile path: String, to name: String) throws { try inner.copy(localFile: path, to: name) }
            func rename(_ from: String, to: String) throws {
                try inner.rename(from, to: to)
                if to == setAside1, let old = drive.docs.values.first(where: { $0.name == setAside1 }) {
                    old.previousName = setAside1
                    old.name = "\(setAside1) (1)"
                }
            }
            func replace(_ name: String, with from: String, expecting digest: String) throws {
                try inner.replace(name, with: from, expecting: digest)
            }
            func size(of name: String) throws -> Int64 { try inner.size(of: name) }
            func digest(of name: String) throws -> String { try inner.digest(of: name) }
        }
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        let crRes = AndroidBackupRuntime.runBackup(
            storageDir: caseDir.path, dbPath: caseDir.appendingPathComponent("ring.db").path,
            expectedFolderUri: folderUri, timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
            folderAccess: ConflictRenameAccess(FaultySwiftSafBridge(drive: crDrive, scratchDir: scratch), crDrive, setAside1),
            sealer: sealer
        )
        XCTAssertEqual(crRes.data?.saved, true)
        XCTAssertEqual(
            crRes.data?.statusMessage,
            "The new copy was saved. Raavu tried to keep the earlier backup as \(setAside1) but couldn't check it, so it may not open."
        )
    }

    /// Round 5 B4 (Codex rare follow-up 1): If the marker's expected digest cannot be computed
    /// (for example because the scratch directory is unwritable during marker hashing), backup
    /// MUST stop BEFORE writing any marker file into the folder (never skipping marker verification
    /// and never leaving a truncated/corrupt marker behind).
    func testRound5PointB4UncomputableMarkerDigestStopsBeforeWritingMarkerToFolder() throws {
        let storage = tempDir.appendingPathComponent("r5-b4-marker-digest", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
        }
        let folderDir = tempDir.appendingPathComponent("r5-b4-folder", isDirectory: true)
        let inner = try TestFolderAccess(folderDir)
        let sealer = makeTestSealer()
        let key = Data(repeating: 0xA4, count: 32)
        let salt = Data(repeating: 0xB4, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:10:00Z")
        let folderUri = "content://com.android.externalstorage.documents/tree/primary%3ARaavuB4"

        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Backups",
                timeZoneID: "America/Chicago", now: t1, folderAccess: inner
            ).data?.accepted,
            true
        )

        final class TruncatingMarkerSpy: AndroidVerifiedReplaceFolderAccess {
            let inner: TestFolderAccess
            var createCalls: [String] = []
            var truncateFirstCreate = true
            init(_ inner: TestFolderAccess) { self.inner = inner }
            func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
                inner.setExpectedNewCopy(digest: digest, bytes: bytes, setAsideNames: setAsideNames)
            }
            func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
                try inner.copyToLocalFile(name, toPath: destPath, maxBytes: maxBytes)
            }
            func moveOwnRenamedAside(_ name: String) throws { try inner.moveOwnRenamedAside(name) }
            func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
                try inner.deleteOwnTemp(name, expectedDigest: expectedDigest)
            }
            func list() throws -> [ListedBackup] { try inner.list() }
            func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { inner.readMarker(listed: listed) }
            func create(_ name: String, contents: Data) throws {
                createCalls.append(name)
                // Simulate a truncated marker write if create is mistakenly reached without a digest.
                let payload = truncateFirstCreate ? Data(contents.prefix(max(1, contents.count / 2))) : contents
                truncateFirstCreate = false
                try inner.create(name, contents: payload)
            }
            func copy(localFile path: String, to name: String) throws { try inner.copy(localFile: path, to: name) }
            func rename(_ from: String, to: String) throws { try inner.rename(from, to: to) }
            func replace(_ name: String, with from: String, expecting digest: String) throws {
                try inner.replace(name, with: from, expecting: digest)
            }
            func size(of name: String) throws -> Int64 { try inner.size(of: name) }
            func digest(of name: String) throws -> String { try inner.digest(of: name) }
        }
        let spy = TruncatingMarkerSpy(inner)
        var lockedWorkDirs: [URL] = []
        defer {
            for u in lockedWorkDirs { chmod(u.path, 0o755) }
        }
        let first = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t1,
            folderAccess: spy, sealer: sealer,
            beforeFolderWrite: {
                // Make the active raavu-backup-* scratch directory unwritable right before Step 4
                // so computeDigestForData(markerContents) fails!
                let tmp = FileManager.default.temporaryDirectory
                let items = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
                for item in items where item.lastPathComponent.hasPrefix(AndroidBackupTempCopies.backupPrefix) {
                    chmod(item.path, 0o500)
                    lockedWorkDirs.append(item)
                }
            }
        )
        for u in lockedWorkDirs { chmod(u.path, 0o755) }
        lockedWorkDirs.removeAll()

        XCTAssertEqual(first.data?.saved, false, "Backup MUST stop when marker expected digest cannot be computed")
        XCTAssertTrue(spy.createCalls.isEmpty, "Must stop BEFORE calling base.create for the marker! calls=\(spy.createCalls)")
        let filesAfterFail = try FileManager.default.contentsOfDirectory(atPath: folderDir.path)
        XCTAssertTrue(filesAfterFail.isEmpty, "Folder must stay completely empty when marker digest cannot be computed! files=\(filesAfterFail)")

        // With scratch writable again, the next backup writes a clean marker and saves!
        spy.truncateFirstCreate = false
        let second = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key, saltBytes: salt, rounds: 600_000, now: t2,
            folderAccess: spy, sealer: sealer
        )
        XCTAssertEqual(second.data?.saved, true, "Healthy retry must write clean marker and save")
    }

    /// Round 5 A3 + Extra round 6 Point 2: Verifies all four updated backup/about texts
    /// (`aboutParagraphs`, `backupFooterOff`, `backupAlertMessage`, `backupFooterOn`) match the
    /// brief verbatim and contain none of the retired wording.
    func testRound5PointA3ExactPhoneOnlyWordingAndNoOnlineDriveMention() {
        let uploadAndKeepSentence =
            "Raavu doesn't upload the copies. To be ready for a lost or broken phone, copy all the files in the folder to a computer or another safe place yourself, and keep every backup password you used for them."
        XCTAssertEqual(
            AndroidWording.aboutParagraphs.first,
            "Raavu reads your ring over Bluetooth and works out your scores on this phone. Raavu can send the ring the time for its clock, after reading your data, usually once a day, and again if travel or daylight saving changes the local time, or after an update or an interrupted sync. It can also update the ring's logging settings to match your choices. These control how often the ring records heart rate and whether it records blood oxygen, stress, HRV and skin temperature. Raavu has no internet permission, so it can't upload your data. Backups go only into the folder you choose."
        )
        XCTAssertEqual(
            AndroidWording.backupFooterOff,
            "Raavu can keep a copy of this phone's ring history in a folder you choose. Each copy is locked on this phone with a backup password you choose before it is written. \(uploadAndKeepSentence) Nothing is copied until you choose a folder."
        )
        XCTAssertEqual(
            AndroidWording.backupAlertMessage(databaseBytes: 1_500_000),
            "Raavu will save a copy of this phone's ring history in the folder you choose: once when you choose it, and again each time you tap Back up now. Each copy is about 2 MB. Each copy is locked on this phone with your backup password before it is saved. Nobody can recover that password, and without it your backups can't be opened. \(uploadAndKeepSentence) Make a new folder that only you use: anyone you share the folder with can see the copies."
        )
        XCTAssertEqual(
            AndroidWording.backupFooterOn,
            "Raavu saves a copy of this phone's ring history in this folder each time you tap Back up now, one file per day. A later copy takes the place of that day's earlier one only when it holds everything the earlier one has. Otherwise the earlier copy is kept. Raavu deletes no other backup in this folder. Each copy is locked with your backup password. \(uploadAndKeepSentence)"
        )
        for text in AndroidWording.aboutParagraphs + [
            AndroidWording.backupFooterOff,
            AndroidWording.backupAlertMessage(databaseBytes: 1_500_000),
            AndroidWording.backupFooterOn,
        ] {
            let low = text.lowercased()
            XCTAssertFalse(low.contains("online drive"), "Unexpected 'online drive' in: \(text)")
            XCTAssertFalse(low.contains("uploads"), "Unexpected 'uploads' in: \(text)")
            XCTAssertFalse(low.contains("the copies stay on this phone"), "Retired wording in: \(text)")
            XCTAssertFalse(low.contains("copy the newest one"), "Retired wording in: \(text)")
            XCTAssertFalse(low.contains("never sends your data off this phone"), "Retired wording in: \(text)")
        }
    }

    // MARK: - Extra Round 6 Short-List Tests (Comment 8269268273)

    /// Path-based-ID folder adapter mirroring Android's `ExternalStorageProvider`, where every file's
    /// document ID is built strictly from its volume + path (`primary:Documents/Raavu/<name>`).
    /// When today's file is moved to `MyArchive.db.gz` and a different file is placed at `todayName`,
    /// the different file receives the EXACT SAME path-based ID!
    private final class PathIdSwiftSafBridge: AndroidVerifiedReplaceFolderAccess {
        private struct TrackedDoc {
            let pathId: String
            let createdByThisRun: Bool
            let expectedSize: Int64?
            let expectedDigest: String?
            init(pathId: String, createdByThisRun: Bool, expectedSize: Int64? = nil, expectedDigest: String? = nil) {
                self.pathId = pathId
                self.createdByThisRun = createdByThisRun
                self.expectedSize = expectedSize
                self.expectedDigest = expectedDigest
            }
        }

        let dir: URL
        let prefix = "primary:Documents/Raavu/"
        private var runHandles: [String: TrackedDoc] = [:]
        private var observedExistingIds: [String: String] = [:]
        private var expectedNewDigest: String?
        private var expectedNewBytes: Int64 = -1
        private var setAsideCandidates: [String] = []
        var onAfterCopyTemp: (() -> Void)?
        var onBeforeStageMove: ((String) -> Void)?
        var onAfterStage: ((String) -> Void)?

        init(_ dir: URL) throws {
            self.dir = dir
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        private func pathId(for name: String) -> String { prefix + name }
        private func url(_ name: String) -> URL { dir.appendingPathComponent(name, isDirectory: false) }

        func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
            expectedNewDigest = digest
            expectedNewBytes = bytes
            setAsideCandidates = setAsideNames
        }

        func resetPerRunTracking() {
            runHandles.removeAll()
            observedExistingIds.removeAll()
        }

        func list() throws -> [ListedBackup] {
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
            return names.map { name in
                let u = url(name)
                let bytes = (try? Data(contentsOf: u)).map { Int64($0.count) }
                if runHandles[name] == nil && observedExistingIds[name] == nil {
                    observedExistingIds[name] = pathId(for: name)
                }
                return ListedBackup(name: name, bytes: bytes)
            }
        }

        func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead {
            guard listed.contains(PhoneBackupFolder.markerName) else { return .absent }
            guard let data = try? Data(contentsOf: url(PhoneBackupFolder.markerName)) else { return .notDownloaded }
            return .bytes(data)
        }

        func create(_ name: String, contents: Data) throws {
            let dst = url(name)
            guard !FileManager.default.fileExists(atPath: dst.path) else {
                throw AndroidBackupFolderError.failed("already_exists")
            }
            try contents.write(to: dst, options: .atomic)
            let dg = try? PhoneBackupSave.fileDigest(at: dst)
            runHandles[name] = TrackedDoc(pathId: pathId(for: name), createdByThisRun: true, expectedSize: Int64(contents.count), expectedDigest: dg)
        }

        func copy(localFile path: String, to name: String) throws {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            try create(name, contents: data)
            onAfterCopyTemp?()
        }

        func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
            let data = try Data(contentsOf: url(name))
            guard Int64(data.count) <= maxBytes else {
                throw AndroidBackupFolderError.failed("too_large")
            }
            if runHandles[name] == nil && observedExistingIds[name] == nil {
                observedExistingIds[name] = pathId(for: name)
            }
            try data.write(to: URL(fileURLWithPath: destPath), options: .atomic)
        }

        func rename(_ from: String, to: String) throws {
            let src = url(from)
            let dst = url(to)
            guard FileManager.default.fileExists(atPath: src.path) else {
                throw AndroidBackupFolderError.failed("source_missing")
            }
            guard !FileManager.default.fileExists(atPath: dst.path) else {
                throw AndroidBackupFolderError.failed("destination_exists")
            }
            // Path-ID check ONLY (mirroring ExternalStorageProvider where path-IDs match in place):
            if to.contains(".set-aside-"),
               runHandles[from] == nil,
               let obs = observedExistingIds[from],
               obs != pathId(for: from) {
                throw AndroidBackupFolderError.failed("source_changed")
            }
            let tracked = runHandles[from]
            if let tracked, tracked.createdByThisRun,
               let wantSz = tracked.expectedSize, let wantDg = tracked.expectedDigest, !wantDg.isEmpty {
                let liveBytes = try? Data(contentsOf: src)
                let liveDg = try? PhoneBackupSave.fileDigest(at: src)
                guard let liveBytes, Int64(liveBytes.count) == wantSz, liveDg == wantDg else {
                    throw AndroidBackupFolderError.failed("new_file_mismatch")
                }
            }
            try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: src, to: dst)
            let removed = runHandles.removeValue(forKey: from)
            runHandles[to] = TrackedDoc(
                pathId: pathId(for: to),
                createdByThisRun: removed?.createdByThisRun ?? false,
                expectedSize: removed?.expectedSize,
                expectedDigest: removed?.expectedDigest
            )
        }

        func moveOwnRenamedAside(_ name: String) throws {
            guard let tracked = runHandles[name], tracked.createdByThisRun else {
                throw AndroidBackupFolderError.failed("not_own_renamed")
            }
            let src = url(name)
            guard FileManager.default.fileExists(atPath: src.path) else {
                throw AndroidBackupFolderError.failed("missing")
            }
            let aborted = ".\(name).aborted-1.tmp"
            try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: src, to: url(aborted))
            runHandles.removeValue(forKey: name)
            runHandles[aborted] = TrackedDoc(pathId: pathId(for: aborted), createdByThisRun: true)
        }

        func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
            guard !expectedDigest.isEmpty, name.hasPrefix("."), name.hasSuffix(".tmp"),
                  let tracked = runHandles[name], tracked.createdByThisRun else {
                throw AndroidBackupFolderError.failed("not_own_temp")
            }
            let u = url(name)
            guard FileManager.default.fileExists(atPath: u.path) else {
                runHandles.removeValue(forKey: name)
                return
            }
            let dg = try PhoneBackupSave.fileDigest(at: u)
            guard dg == expectedDigest else {
                throw AndroidBackupFolderError.failed("digest_mismatch")
            }
            try FileManager.default.removeItem(at: u)
            runHandles.removeValue(forKey: name)
        }

        func replace(_ name: String, with from: String, expecting digest: String) throws {
            let dst = url(name)
            let src = url(from)
            guard FileManager.default.fileExists(atPath: dst.path),
                  FileManager.default.fileExists(atPath: src.path) else {
                throw AndroidBackupFolderError.failed("missing")
            }
            if let wantNewDigest = expectedNewDigest, expectedNewBytes > 0 {
                let srcBytes = try Data(contentsOf: src)
                let srcDigest = try PhoneBackupSave.fileDigest(at: src)
                guard Int64(srcBytes.count) == expectedNewBytes, srcDigest == wantNewDigest else {
                    throw AndroidBackupFolderError.failed("new_file_mismatch")
                }
            }
            let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            guard let sa = setAsideCandidates.first(where: { !existing.contains($0) }) else {
                throw AndroidBackupFolderError.failed("no_set_aside_name")
            }
            let liveDigest = try PhoneBackupSave.fileDigest(at: dst)
            guard liveDigest == digest else {
                throw PhoneBackupFileChanged()
            }
            let saURL = url(sa)
            onBeforeStageMove?(sa)
            do {
                try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: dst, to: saURL)
            } catch {
                throw AndroidBackupFolderError.failed("stage_rename_failed")
            }
            onAfterStage?(sa)
            if FileManager.default.fileExists(atPath: dst.path) {
                throw AndroidBackupFolderError.failed("kept_as:\(sa)")
            }
            // Point 2 (8311893258): Re-read temporary copy right before moving it to dst.
            if let wantNewDigest = expectedNewDigest, expectedNewBytes > 0 {
                let preSwapBytes = try? Data(contentsOf: src)
                let preSwapDigest = try? PhoneBackupSave.fileDigest(at: src)
                guard let preSwapBytes, Int64(preSwapBytes.count) == expectedNewBytes, preSwapDigest == wantNewDigest else {
                    let restored = (try? BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: saURL, to: dst)) != nil
                    throw AndroidBackupFolderError.failed(restored ? "new_file_mismatch" : "kept_as:\(sa)")
                }
            }
            do {
                try BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: src, to: dst)
            } catch {
                let restored = (try? BackupAndDeleteBridgeTests.moveWithoutOverwrite(from: saURL, to: dst)) != nil
                throw AndroidBackupFolderError.failed(restored ? "swap_rename_failed" : "kept_as:\(sa)")
            }
            try? FileManager.default.removeItem(at: saURL)
            runHandles.removeValue(forKey: from)
            runHandles[name] = TrackedDoc(pathId: pathId(for: name), createdByThisRun: true)
        }

        func size(of name: String) throws -> Int64 {
            let u = url(name)
            if runHandles[name] == nil && observedExistingIds[name] == nil {
                observedExistingIds[name] = pathId(for: name)
            }
            return Int64(try Data(contentsOf: u).count)
        }

        func digest(of name: String) throws -> String {
            let u = url(name)
            if runHandles[name] == nil && observedExistingIds[name] == nil {
                observedExistingIds[name] = pathId(for: name)
            }
            return try PhoneBackupSave.fileDigest(at: u)
        }
    }

    /// Extra round 6 Point 1 (new password path, path-based IDs):
    /// While backup #2 (with a new password) writes its temporary copy, today's file is moved to
    /// `MyArchive.db.gz` and an unrelated 18-byte file is copied into `todayName` (getting the exact
    /// same path-based ID). Raavu must leave the 18-byte file untouched under `todayName`, move
    /// nothing, don't save, remove only this run's own `.tmp` file, and show
    /// `backupFailedEarlierCopyUnchecked`.
    func testExtraRoundPoint1PathIdReplacedFileDuringNewPasswordBackupIsLeftAlone() throws {
        let storage = tempDir.appendingPathComponent("er6-p1-newpw", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try PathIdSwiftSafBridge(tempDir.appendingPathComponent("er6-p1-newpw-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xE1, count: 32)
        let salt1 = Data(repeating: 0xE2, count: 16)
        let key2 = Data(repeating: 0xE3, count: 32)
        let salt2 = Data(repeating: 0xE4, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:15:00Z")
        let folderUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
        let todayName = "ring-phone-2026-11-16.db.gz"
        let archiveName = "MyArchive.db.gz"
        let otherFileBytes = Data("other-18-byte-file".utf8)
        XCTAssertEqual(otherFileBytes.count, 18)

        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Raavu",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        folder.resetPerRunTracking()
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )
        let originalBackupBytes = try Data(contentsOf: folder.dir.appendingPathComponent(todayName))

        // Backup #2 with a NEW password (set-aside path). While it writes the temp copy, move
        // today's file to MyArchive.db.gz and place an unrelated 18-byte file at todayName!
        folder.resetPerRunTracking()
        var swapped = false
        folder.onAfterCopyTemp = {
            guard !swapped else { return }
            swapped = true
            let todayURL = folder.dir.appendingPathComponent(todayName)
            let archiveURL = folder.dir.appendingPathComponent(archiveName)
            try? FileManager.default.moveItem(at: todayURL, to: archiveURL)
            try? otherFileBytes.write(to: todayURL, options: .atomic)
        }
        let res = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        folder.onAfterCopyTemp = nil

        XCTAssertTrue(swapped, "Test setup must have swapped today's file while temp copy was written")
        XCTAssertEqual(res.data?.saved, false, "Must NOT save when today's file changed during new-password backup")
        XCTAssertNil(res.data?.setAsideName, "Must NOT move or name a set-aside file")
        XCTAssertEqual(res.data?.problemCode, "not_saved")
        XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupFailedEarlierCopyUnchecked)

        let files = try FileManager.default.contentsOfDirectory(atPath: folder.dir.path)
        XCTAssertTrue(files.contains(todayName), "Other file must keep its name under \(todayName)")
        XCTAssertEqual(try Data(contentsOf: folder.dir.appendingPathComponent(todayName)), otherFileBytes, "Other file must keep its exact bytes")
        XCTAssertEqual(try Data(contentsOf: folder.dir.appendingPathComponent(archiveName)), originalBackupBytes, "MyArchive must keep its exact bytes")
        XCTAssertFalse(files.contains { $0.contains(".set-aside-") }, "Must NOT create any set-aside file: \(files)")
        XCTAssertFalse(files.contains { $0.hasPrefix(".") && $0.hasSuffix(".tmp") }, "Must remove this run's own temp file: \(files)")
    }

    /// Extra round 6 Point 1 (normal growth / `file_changed` fallback path, path-based IDs):
    /// Same password, new reading added so trial import passes (`replace` path). While backup #2
    /// writes its temporary copy, today's file is moved to `MyArchive.db.gz` and an unrelated
    /// 18-byte file is copied into `todayName` (getting the exact same path-based ID). `replace`
    /// throws `PhoneBackupFileChanged`, shared `PhoneBackupSave` falls back to `rename(todayName -> set-aside)`,
    /// and Android folder access must refuse because the bytes no longer match the start of the run.
    func testExtraRoundPoint1PathIdReplacedFileDuringNormalGrowthBackupIsLeftAlone() throws {
        let storage = tempDir.appendingPathComponent("er6-p1-growth", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try PathIdSwiftSafBridge(tempDir.appendingPathComponent("er6-p1-growth-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xE5, count: 32)
        let salt1 = Data(repeating: 0xE6, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:20:00Z")
        let folderUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
        let todayName = "ring-phone-2026-11-16.db.gz"
        let archiveName = "MyArchive.db.gz"
        let otherFileBytes = Data("other-18-byte-file".utf8)
        XCTAssertEqual(otherFileBytes.count, 18)

        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Raavu",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        folder.resetPerRunTracking()
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )
        let originalBackupBytes = try Data(contentsOf: folder.dir.appendingPathComponent(todayName))

        // Add a new reading (normal growth -> trial passes, replace path runs). While temp copy
        // is written, move today's file to MyArchive.db.gz and write 18-byte other file at todayName!
        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:31")!, value: 73)])
        }
        folder.resetPerRunTracking()
        var swapped = false
        folder.onAfterCopyTemp = {
            guard !swapped else { return }
            swapped = true
            let todayURL = folder.dir.appendingPathComponent(todayName)
            let archiveURL = folder.dir.appendingPathComponent(archiveName)
            try? FileManager.default.moveItem(at: todayURL, to: archiveURL)
            try? otherFileBytes.write(to: todayURL, options: .atomic)
        }
        let res = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        folder.onAfterCopyTemp = nil

        XCTAssertTrue(swapped, "Test setup must have swapped today's file while temp copy was written")
        XCTAssertEqual(res.data?.saved, false, "Must NOT save when today's file changed during normal-growth backup")
        XCTAssertNil(res.data?.setAsideName, "Must NOT move or name a set-aside file after file_changed")
        XCTAssertEqual(res.data?.problemCode, "not_saved")
        XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupFailedEarlierCopyUnchecked)

        let files = try FileManager.default.contentsOfDirectory(atPath: folder.dir.path)
        XCTAssertTrue(files.contains(todayName), "Other file must keep its name under \(todayName)")
        XCTAssertEqual(try Data(contentsOf: folder.dir.appendingPathComponent(todayName)), otherFileBytes, "Other file must keep its exact bytes")
        XCTAssertEqual(try Data(contentsOf: folder.dir.appendingPathComponent(archiveName)), originalBackupBytes, "MyArchive must keep its exact bytes")
        XCTAssertFalse(files.contains { $0.contains(".set-aside-") }, "Must NOT create any set-aside file: \(files)")
        XCTAssertFalse(files.contains { $0.hasPrefix(".") && $0.hasSuffix(".tmp") }, "Must remove this run's own temp file: \(files)")
    }

    /// Extra round 6 Point 1 invariant: A file that was ALREADY damaged before the backup started
    /// (same length as recorded, 1 byte flipped beforehand) is still set aside cleanly as before.
    func testExtraRoundPoint1AlreadyDamagedFileBeforeBackupStartsIsStillSetAside() throws {
        let storage = tempDir.appendingPathComponent("er6-p1-predamaged", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let dbPath = storage.appendingPathComponent("ring.db").path
        let folder = try PathIdSwiftSafBridge(tempDir.appendingPathComponent("er6-p1-predamaged-folder", isDirectory: true))
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xE7, count: 32)
        let salt1 = Data(repeating: 0xE8, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:25:00Z")
        let folderUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"

        do {
            let db = try RingDatabase(path: dbPath)
            try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
        }
        XCTAssertEqual(
            AndroidBackupRuntime.checkAndSelectFolder(
                storageDir: storage.path, dbPath: dbPath,
                folderUri: folderUri, folderName: "Raavu",
                timeZoneID: "America/Chicago", now: t1, folderAccess: folder
            ).data?.accepted,
            true
        )
        folder.resetPerRunTracking()
        XCTAssertEqual(
            AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: folder, sealer: sealer
            ).data?.saved,
            true
        )
        // Flip 1 byte BEFORE backup #2 starts!
        let todayURL = folder.dir.appendingPathComponent(todayName)
        var damaged = try Data(contentsOf: todayURL)
        damaged[damaged.count - 1] ^= 0x5A
        try damaged.write(to: todayURL, options: .atomic)

        folder.resetPerRunTracking()
        let res = AndroidBackupRuntime.runBackup(
            storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
            timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
            keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
            folderAccess: folder, sealer: sealer
        )
        XCTAssertEqual(res.data?.saved, true, "Already-damaged file present when backup starts must still be set aside")
        XCTAssertEqual(res.data?.setAsideName, setAside1)
        XCTAssertEqual(try Data(contentsOf: folder.dir.appendingPathComponent(setAside1)), damaged)
    }

    // MARK: - Codex Check After b6812f6c (Points 1, 2, 3 — Comment 8311893258)

    /// Point 1 end-to-end through `AndroidBackupRuntime.runBackup` + `NoSpaceTrackingFolderAccess` +
    /// path-ID conflict-naming provider:
    /// - Incoming file lands in slot 1 while today's file is read (same bytes AND other bytes) ->
    ///   incoming keeps its name & bytes, today's backup is back under today's name, save fails.
    /// - Moving back fails too (refused OR today occupied) -> save fails and `problemMessage` names
    ///   the REAL provider conflict file name (`ring-phone-2026-11-16.set-aside-1.db (1).gz`).
    func testCodexCheckPoint1ConflictRenameEndToEndRestoresOldAndReportsRealConflictName() throws {
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xC1, count: 32)
        let salt1 = Data(repeating: 0xC2, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:15:00Z")
        let folderUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        let conflictName = "ring-phone-2026-11-16.set-aside-1.db (1).gz"
        let otherIncomingBytes = Data("incoming-other-backup-bytes".utf8)
        let blockerAtTodayBytes = Data("unrelated-blocker-at-today".utf8)
        let prefix = "primary:Documents/Raavu/"

        func runCase(
            label: String,
            sameBytesIncoming: Bool,
            refuseMoveBack: Bool = false,
            occupyTodayBeforeMoveBack: Bool = false
        ) throws {
            let storage = tempDir.appendingPathComponent("cc-p1-\(label)", isDirectory: true)
            let scratch = tempDir.appendingPathComponent("cc-p1-\(label)-scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let dbPath = storage.appendingPathComponent("ring.db").path
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            }
            let drive = FaultySwiftDrive(todayName: todayName)
            drive.pathAsIdAndConflictRename = true

            XCTAssertEqual(
                AndroidBackupRuntime.checkAndSelectFolder(
                    storageDir: storage.path, dbPath: dbPath,
                    folderUri: folderUri, folderName: "Raavu",
                    timeZoneID: "America/Chicago", now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch)
                ).data?.accepted,
                true
            )
            XCTAssertEqual(
                AndroidBackupRuntime.runBackup(
                    storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                    timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                    keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                    sealer: sealer
                ).data?.saved,
                true
            )
            let originalBackupBytes = try XCTUnwrap(drive.docs.values.first(where: { $0.name == todayName })?.bytes)
            let incomingBytes = sameBytesIncoming ? originalBackupBytes : otherIncomingBytes

            // Add a reading so backup #2 takes the replace() path.
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 68)])
            }

            drive.renameLog.removeAll()
            drive.deleteLog.removeAll()
            var incomingLanded = false
            var blockerLanded = false
            // Replace reads today's file AFTER copying the temp file (when a `.tmp` doc exists on the drive).
            drive.onReadDocument = { docName in
                guard docName == todayName,
                      !incomingLanded,
                      drive.docs.values.contains(where: { $0.name.hasPrefix(".") && $0.name.hasSuffix(".tmp") }) else {
                    return
                }
                incomingLanded = true
                drive.seedDoc(id: prefix + setAside1, name: setAside1, bytes: incomingBytes, protect: true)
            }
            if refuseMoveBack {
                drive.refuseRenamePair = (from: conflictName, to: todayName)
            }
            if occupyTodayBeforeMoveBack {
                drive.onAfterRenameDocument = { from, actualTo in
                    guard from == todayName, actualTo == conflictName, !blockerLanded else { return }
                    blockerLanded = true
                    drive.seedDoc(id: prefix + todayName, name: todayName, bytes: blockerAtTodayBytes, protect: true)
                }
            }

            let res = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
                folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                sealer: sealer
            )
            drive.onReadDocument = nil
            drive.onAfterRenameDocument = nil
            drive.refuseRenamePair = nil

            XCTAssertTrue(incomingLanded, "\(label): incoming file must have landed in slot 1 while reading today")
            XCTAssertEqual(res.data?.saved, false, "\(label): save MUST fail")
            XCTAssertFalse(
                drive.deleteLog.contains(setAside1),
                "\(label): incoming file at \(setAside1) must NEVER be deleted! deletes=\(drive.deleteLog)"
            )
            let liveIncoming = drive.docs.values.first(where: { $0.name == setAside1 })
            XCTAssertEqual(liveIncoming?.bytes, incomingBytes, "\(label): incoming file must keep its name and exact bytes")

            if !refuseMoveBack && !occupyTodayBeforeMoveBack {
                let liveToday = drive.docs.values.first(where: { $0.name == todayName })
                XCTAssertEqual(liveToday?.bytes, originalBackupBytes, "\(label): today's backup must be back under \(todayName)")
                XCTAssertNil(drive.docs.values.first(where: { $0.name == conflictName }), "\(label): conflict file must not remain")
                XCTAssertNil(res.data?.setAsideName, "\(label): no setAsideName when moved back to today")
                XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupProblem(.notSaved), "\(label): expected plain not_saved")
            } else {
                let liveConflict = try XCTUnwrap(
                    drive.docs.values.first(where: { $0.name == conflictName }),
                    "\(label): old backup must remain intact at real conflict name \(conflictName)"
                )
                XCTAssertEqual(liveConflict.bytes, originalBackupBytes)
                XCTAssertEqual(res.data?.setAsideName, conflictName, "\(label): setAsideName must name real conflict file")
                XCTAssertEqual(
                    res.data?.problemMessage,
                    AndroidWording.backupFailedKeptAs(conflictName),
                    "\(label): problemMessage must name real conflict file \(conflictName)"
                )
                if occupyTodayBeforeMoveBack {
                    XCTAssertEqual(
                        drive.docs.values.first(where: { $0.name == todayName })?.bytes,
                        blockerAtTodayBytes,
                        "\(label): blocker file at today must stay untouched"
                    )
                }
            }
        }

        try runCase(label: "same-bytes-restore", sameBytesIncoming: true)
        try runCase(label: "other-bytes-restore", sameBytesIncoming: false)
        try runCase(label: "same-bytes-refuse-back", sameBytesIncoming: true, refuseMoveBack: true)
        try runCase(label: "other-bytes-refuse-back", sameBytesIncoming: false, refuseMoveBack: true)
        try runCase(label: "same-bytes-today-occupied", sameBytesIncoming: true, occupyTodayBeforeMoveBack: true)
        try runCase(label: "other-bytes-today-occupied", sameBytesIncoming: false, occupyTodayBeforeMoveBack: true)
    }

    /// Point 2 end-to-end through `AndroidBackupRuntime.runBackup`:
    /// While `replace()` reads today's file, `.tmp` is replaced in place (same path-based ID) with
    /// (a) an 18-byte file and (b) a same-size different-bytes file. The substituted file must keep
    /// its exact name and bytes (never renamed to today's name, never renamed to `.aborted-N.tmp`,
    /// never deleted by cleanup), and today's backup must be restored under today's name.
    func testCodexCheckPoint2TempReplacedWhileReadingTodayEndToEndIsLeftUntouched() throws {
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xD1, count: 32)
        let salt1 = Data(repeating: 0xD2, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:20:00Z")
        let folderUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
        let todayName = "ring-phone-2026-11-16.db.gz"
        let tmpName = ".\(todayName).tmp"
        let other18Bytes = Data("other-18-byte-file".utf8)
        XCTAssertEqual(other18Bytes.count, 18)

        for sameSize in [false, true] {
            let label = sameSize ? "same-size" : "18-bytes"
            let storage = tempDir.appendingPathComponent("cc-p2-\(label)", isDirectory: true)
            let scratch = tempDir.appendingPathComponent("cc-p2-\(label)-scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let dbPath = storage.appendingPathComponent("ring.db").path
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            }
            let drive = FaultySwiftDrive(todayName: todayName)
            drive.pathAsIdAndConflictRename = true

            XCTAssertEqual(
                AndroidBackupRuntime.checkAndSelectFolder(
                    storageDir: storage.path, dbPath: dbPath,
                    folderUri: folderUri, folderName: "Raavu",
                    timeZoneID: "America/Chicago", now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch)
                ).data?.accepted,
                true
            )
            XCTAssertEqual(
                AndroidBackupRuntime.runBackup(
                    storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                    timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                    keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                    sealer: sealer
                ).data?.saved,
                true
            )
            let originalBackupBytes = try XCTUnwrap(drive.docs.values.first(where: { $0.name == todayName })?.bytes)
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:15")!, value: 71)])
            }

            drive.renameLog.removeAll()
            drive.deleteLog.removeAll()
            var substituted = false
            var expectedSubBytes = other18Bytes
            drive.onReadDocument = { docName in
                guard docName == todayName,
                      !substituted,
                      let tmpDoc = drive.docs.values.first(where: { $0.name == tmpName }) else {
                    return
                }
                substituted = true
                if sameSize {
                    var alt = tmpDoc.bytes
                    if !alt.isEmpty { alt[0] ^= 0xFF; alt[alt.count - 1] ^= 0x5A }
                    expectedSubBytes = alt
                } else {
                    expectedSubBytes = other18Bytes
                }
                tmpDoc.bytes = expectedSubBytes
            }

            let res = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t2,
                folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                sealer: sealer
            )
            drive.onReadDocument = nil

            XCTAssertTrue(substituted, "\(label): substitution must have fired while reading today")
            XCTAssertEqual(res.data?.saved, false, "\(label): save MUST fail")
            XCTAssertFalse(
                drive.renameLog.contains(where: { $0.from == tmpName || $0.to.contains(".aborted-") }),
                "\(label): substituted temp must NEVER be renamed! renames=\(drive.renameLog)"
            )
            XCTAssertTrue(drive.deleteLog.isEmpty, "\(label): substituted temp must NEVER be deleted! deletes=\(drive.deleteLog)")
            XCTAssertEqual(
                drive.docs.values.first(where: { $0.name == tmpName })?.bytes,
                expectedSubBytes,
                "\(label): substituted file must keep exact name and bytes"
            )
            XCTAssertEqual(
                drive.docs.values.first(where: { $0.name == todayName })?.bytes,
                originalBackupBytes,
                "\(label): today's backup must be restored under \(todayName)"
            )
            XCTAssertFalse(
                drive.docs.values.contains(where: { $0.name.contains(".set-aside-") || $0.name.contains(".aborted-") }),
                "\(label): no set-aside or aborted file may remain: \(drive.docs.values.map(\.name))"
            )
        }
    }

    /// Point 3 + Point 2 for Swift local test folders (`TestFolderAccess` and `PathIdSwiftSafBridge`):
    /// - A move refuses an occupied destination (`EEXIST`) instead of overwriting it.
    /// - Replacing `.tmp` right before swap restores today's backup and leaves `.tmp` untouched.
    func testCodexCheckPoint3SwiftTestFoldersRefuseOccupiedDestinationAndRecheckTempBeforeSwap() throws {
        let todayName = "ring-phone-2026-11-16.db.gz"
        let tmpName = ".\(todayName).tmp"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        let oldBytes = Data((0..<1024).map { UInt8(($0 * 31 + 7) & 0xFF) })
        let newBytes = Data((0..<1536).map { UInt8(($0 * 17 + 13) & 0xFF) })
        let incomingSlotBytes = Data("incoming-slot-1-contents".utf8)
        let sub18Bytes = Data("other-18-byte-file".utf8)

        // 1. TestFolderAccess
        let dir1 = tempDir.appendingPathComponent("cc-p3-test-folder-access", isDirectory: true)
        let tfa = try TestFolderAccess(dir1)
        try oldBytes.write(to: dir1.appendingPathComponent(todayName))
        let oldDigest = try tfa.digest(of: todayName)
        try tfa.create(tmpName, contents: newBytes)
        let newDigest = try tfa.digest(of: tmpName)
        tfa.setExpectedNewCopy(digest: newDigest, bytes: Int64(newBytes.count), setAsideNames: [setAside1])
        tfa.onBeforeStageMove = { slot in
            try? incomingSlotBytes.write(to: dir1.appendingPathComponent(slot), options: .withoutOverwriting)
        }
        XCTAssertThrowsError(try tfa.replace(todayName, with: tmpName, expecting: oldDigest))
        tfa.onBeforeStageMove = nil
        XCTAssertEqual(try Data(contentsOf: dir1.appendingPathComponent(setAside1)), incomingSlotBytes)
        XCTAssertEqual(try Data(contentsOf: dir1.appendingPathComponent(todayName)), oldBytes)
        XCTAssertThrowsError(try tfa.rename(todayName, to: setAside1))
        XCTAssertEqual(try Data(contentsOf: dir1.appendingPathComponent(setAside1)), incomingSlotBytes)

        // Point 2 on TestFolderAccess: temp replaced before swap -> restores old & leaves temp untouched.
        try FileManager.default.removeItem(at: dir1.appendingPathComponent(setAside1))
        tfa.onAfterStage = { _ in
            try? sub18Bytes.write(to: dir1.appendingPathComponent(tmpName), options: .atomic)
        }
        XCTAssertThrowsError(try tfa.replace(todayName, with: tmpName, expecting: oldDigest))
        tfa.onAfterStage = nil
        XCTAssertEqual(try Data(contentsOf: dir1.appendingPathComponent(tmpName)), sub18Bytes)
        XCTAssertEqual(try Data(contentsOf: dir1.appendingPathComponent(todayName)), oldBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir1.appendingPathComponent(setAside1).path))

        // 2. PathIdSwiftSafBridge
        let dir2 = tempDir.appendingPathComponent("cc-p3-path-id-bridge", isDirectory: true)
        let pid = try PathIdSwiftSafBridge(dir2)
        try oldBytes.write(to: dir2.appendingPathComponent(todayName))
        let oldDigest2 = try pid.digest(of: todayName)
        try pid.create(tmpName, contents: newBytes)
        let newDigest2 = try pid.digest(of: tmpName)
        pid.setExpectedNewCopy(digest: newDigest2, bytes: Int64(newBytes.count), setAsideNames: [setAside1])
        pid.onBeforeStageMove = { slot in
            try? incomingSlotBytes.write(to: dir2.appendingPathComponent(slot), options: .withoutOverwriting)
        }
        XCTAssertThrowsError(try pid.replace(todayName, with: tmpName, expecting: oldDigest2))
        pid.onBeforeStageMove = nil
        XCTAssertEqual(try Data(contentsOf: dir2.appendingPathComponent(setAside1)), incomingSlotBytes)
        XCTAssertEqual(try Data(contentsOf: dir2.appendingPathComponent(todayName)), oldBytes)
        XCTAssertThrowsError(try pid.rename(todayName, to: setAside1))
        XCTAssertEqual(try Data(contentsOf: dir2.appendingPathComponent(setAside1)), incomingSlotBytes)

        // Point 2 on PathIdSwiftSafBridge: temp replaced before swap -> restores old & leaves temp untouched.
        try FileManager.default.removeItem(at: dir2.appendingPathComponent(setAside1))
        pid.onAfterStage = { _ in
            try? sub18Bytes.write(to: dir2.appendingPathComponent(tmpName), options: .atomic)
        }
        XCTAssertThrowsError(try pid.replace(todayName, with: tmpName, expecting: oldDigest2))
        pid.onAfterStage = nil
        XCTAssertEqual(try Data(contentsOf: dir2.appendingPathComponent(tmpName)), sub18Bytes)
        XCTAssertEqual(try Data(contentsOf: dir2.appendingPathComponent(todayName)), oldBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir2.appendingPathComponent(setAside1).path))
    }

    // MARK: - Follow-up on Rename Path (Comment 8312843695)

    /// Follow-up Point 1 end-to-end through `AndroidBackupRuntime.runBackup` with a NEW password
    /// on the same day (`rename` path):
    /// - A file lands in slot 1 while today's file is read (same bytes AND other bytes) ->
    ///   incoming keeps its name & bytes, today's backup is back under today's name, save fails.
    /// - Moving back refused (or today occupied) -> save fails and `problemMessage` names the
    ///   REAL provider conflict file (`ring-phone-2026-11-16.set-aside-1.db (1).gz`).
    func testRenamePathPoint1NewPasswordConflictRenameRestoresOldAndReportsRealConflictName() throws {
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xA1, count: 32)
        let salt1 = Data(repeating: 0xA2, count: 16)
        let key2 = Data(repeating: 0xB1, count: 32)
        let salt2 = Data(repeating: 0xB2, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:15:00Z")
        let folderUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
        let todayName = "ring-phone-2026-11-16.db.gz"
        let setAside1 = "ring-phone-2026-11-16.set-aside-1.db.gz"
        let conflictName = "ring-phone-2026-11-16.set-aside-1.db (1).gz"
        let otherIncomingBytes = Data("incoming-other-backup-bytes".utf8)
        let blockerAtTodayBytes = Data("unrelated-blocker-at-today".utf8)
        let prefix = "primary:Documents/Raavu/"

        func runCase(
            label: String,
            sameBytesIncoming: Bool,
            refuseMoveBack: Bool = false,
            occupyTodayBeforeMoveBack: Bool = false
        ) throws {
            let storage = tempDir.appendingPathComponent("rn-p1-\(label)", isDirectory: true)
            let scratch = tempDir.appendingPathComponent("rn-p1-\(label)-scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let dbPath = storage.appendingPathComponent("ring.db").path
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            }
            let drive = FaultySwiftDrive(todayName: todayName)
            drive.pathAsIdAndConflictRename = true

            XCTAssertEqual(
                AndroidBackupRuntime.checkAndSelectFolder(
                    storageDir: storage.path, dbPath: dbPath,
                    folderUri: folderUri, folderName: "Raavu",
                    timeZoneID: "America/Chicago", now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch)
                ).data?.accepted,
                true
            )
            XCTAssertEqual(
                AndroidBackupRuntime.runBackup(
                    storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                    timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                    keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                    sealer: sealer
                ).data?.saved,
                true
            )
            let originalBackupBytes = try XCTUnwrap(drive.docs.values.first(where: { $0.name == todayName })?.bytes)
            let incomingBytes = sameBytesIncoming ? originalBackupBytes : otherIncomingBytes

            drive.renameLog.removeAll()
            drive.deleteLog.removeAll()
            var incomingLanded = false
            var blockerLanded = false
            // With a new password, rename(todayName -> setAside1) runs after the temp copy is created.
            // Wait for the LAST read inside base.rename(todayName -> setAside1): NoSpaceTrackingFolderAccess.rename
            // first calls readFileSizeAndDigest (2 reads: digest + size), then base.rename queries listing and
            // does the 3rd read of todayName right before renameDocument! Trigger on the 3rd read of todayName
            // while `.tmp` exists so slot 1 is free during the pre-rename listing and occupied during renameDocument!
            var todayReadsAfterTemp = 0
            drive.onReadDocument = { docName in
                guard docName == todayName,
                      !incomingLanded,
                      drive.docs.values.contains(where: { $0.name.hasPrefix(".") && $0.name.hasSuffix(".tmp") }) else {
                    return
                }
                todayReadsAfterTemp += 1
                if todayReadsAfterTemp == 3 {
                    incomingLanded = true
                    drive.seedDoc(id: prefix + setAside1, name: setAside1, bytes: incomingBytes, protect: true)
                }
            }
            if refuseMoveBack {
                drive.refuseRenamePair = (from: conflictName, to: todayName)
            }
            if occupyTodayBeforeMoveBack {
                drive.onAfterRenameDocument = { from, actualTo in
                    guard from == todayName, actualTo == conflictName, !blockerLanded else { return }
                    blockerLanded = true
                    drive.seedDoc(id: prefix + todayName, name: todayName, bytes: blockerAtTodayBytes, protect: true)
                }
            }

            // Backup #2 with NEW password (`key2`, `salt2`) -> goes through `rename` instead of `replace`!
            let res = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                sealer: sealer
            )
            drive.onReadDocument = nil
            drive.onAfterRenameDocument = nil
            drive.refuseRenamePair = nil

            XCTAssertTrue(incomingLanded, "\(label): incoming file must have landed in slot 1 during last read of today")
            XCTAssertEqual(res.data?.saved, false, "\(label): save MUST fail")
            XCTAssertFalse(
                drive.deleteLog.contains(setAside1),
                "\(label): incoming file at \(setAside1) must NEVER be deleted! deletes=\(drive.deleteLog)"
            )
            XCTAssertEqual(
                drive.docs.values.first(where: { $0.name == setAside1 })?.bytes,
                incomingBytes,
                "\(label): incoming file must keep its exact name and bytes"
            )
            if !refuseMoveBack && !occupyTodayBeforeMoveBack {
                XCTAssertEqual(
                    drive.docs.values.first(where: { $0.name == todayName })?.bytes,
                    originalBackupBytes,
                    "\(label): today's backup must be moved back under \(todayName)"
                )
                XCTAssertNil(drive.docs.values.first(where: { $0.name == conflictName }), "\(label): conflict file must not remain")
                XCTAssertNil(res.data?.setAsideName, "\(label): no setAsideName when moved back to today")
                XCTAssertEqual(res.data?.problemMessage, AndroidWording.backupProblem(.notSaved), "\(label): expected plain not_saved")
            } else {
                let liveConflict = try XCTUnwrap(
                    drive.docs.values.first(where: { $0.name == conflictName }),
                    "\(label): old backup must remain intact at real conflict name \(conflictName)"
                )
                XCTAssertEqual(liveConflict.bytes, originalBackupBytes)
                XCTAssertEqual(res.data?.setAsideName, conflictName, "\(label): setAsideName must name real conflict file")
                XCTAssertEqual(
                    res.data?.problemMessage,
                    AndroidWording.backupFailedKeptAs(conflictName),
                    "\(label): problemMessage must name real conflict file \(conflictName)"
                )
                if occupyTodayBeforeMoveBack {
                    XCTAssertEqual(
                        drive.docs.values.first(where: { $0.name == todayName })?.bytes,
                        blockerAtTodayBytes,
                        "\(label): blocker file at today must stay untouched"
                    )
                }
            }
        }

        try runCase(label: "same-bytes-restore", sameBytesIncoming: true)
        try runCase(label: "other-bytes-restore", sameBytesIncoming: false)
        try runCase(label: "same-bytes-refuse-back", sameBytesIncoming: true, refuseMoveBack: true)
        try runCase(label: "other-bytes-refuse-back", sameBytesIncoming: false, refuseMoveBack: true)
        try runCase(label: "same-bytes-today-occupied", sameBytesIncoming: true, occupyTodayBeforeMoveBack: true)
        try runCase(label: "other-bytes-today-occupied", sameBytesIncoming: false, occupyTodayBeforeMoveBack: true)
    }

    /// Follow-up Point 2 end-to-end through `AndroidBackupRuntime.runBackup`:
    /// - New password on the same day (`rename` path): `.tmp` is replaced in place (18-byte AND
    ///   same-size) while today's file is read -> `.tmp` keeps exact name & bytes (never renamed,
    ///   never `.aborted-*`, never deleted), old backup is back under today's name.
    /// - First backup of a day (`rename` path): `.tmp` is replaced in place (18-byte AND same-size)
    ///   before its rename to today's name -> `.tmp` keeps exact name & bytes (never renamed,
    ///   never `.aborted-*`, never deleted), today's name does not exist.
    func testRenamePathPoint2NewPasswordAndFirstCopyTempReplacedIsLeftUntouched() throws {
        let sealer = makeTestSealer()
        let key1 = Data(repeating: 0xC5, count: 32)
        let salt1 = Data(repeating: 0xC6, count: 16)
        let key2 = Data(repeating: 0xD5, count: 32)
        let salt2 = Data(repeating: 0xD6, count: 16)
        let t1 = fixedDate("2026-11-16T14:00:00Z")
        let t2 = fixedDate("2026-11-16T14:20:00Z")
        let folderUri = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRaavu"
        let todayName = "ring-phone-2026-11-16.db.gz"
        let tmpName = ".\(todayName).tmp"
        let other18Bytes = Data("other-18-byte-file".utf8)
        XCTAssertEqual(other18Bytes.count, 18)

        // Part A: New password on the same day (set-aside rename path).
        for sameSize in [false, true] {
            let label = "newpw-\(sameSize ? "same-size" : "18-bytes")"
            let storage = tempDir.appendingPathComponent("rn-p2-\(label)", isDirectory: true)
            let scratch = tempDir.appendingPathComponent("rn-p2-\(label)-scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let dbPath = storage.appendingPathComponent("ring.db").path
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            }
            let drive = FaultySwiftDrive(todayName: todayName)
            drive.pathAsIdAndConflictRename = true
            XCTAssertEqual(
                AndroidBackupRuntime.checkAndSelectFolder(
                    storageDir: storage.path, dbPath: dbPath,
                    folderUri: folderUri, folderName: "Raavu",
                    timeZoneID: "America/Chicago", now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch)
                ).data?.accepted,
                true
            )
            XCTAssertEqual(
                AndroidBackupRuntime.runBackup(
                    storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                    timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                    keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                    sealer: sealer
                ).data?.saved,
                true
            )
            let originalBackupBytes = try XCTUnwrap(drive.docs.values.first(where: { $0.name == todayName })?.bytes)

            drive.renameLog.removeAll()
            drive.deleteLog.removeAll()
            var substituted = false
            var expectedSubBytes = other18Bytes
            drive.onReadDocument = { docName in
                guard docName == todayName,
                      !substituted,
                      let tmpDoc = drive.docs.values.first(where: { $0.name == tmpName }) else {
                    return
                }
                substituted = true
                if sameSize {
                    var alt = tmpDoc.bytes
                    if !alt.isEmpty { alt[0] ^= 0xFF; alt[alt.count - 1] ^= 0x5A }
                    expectedSubBytes = alt
                } else {
                    expectedSubBytes = other18Bytes
                }
                tmpDoc.bytes = expectedSubBytes
            }

            let res = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key2, saltBytes: salt2, rounds: 600_000, now: t2,
                folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                sealer: sealer
            )
            drive.onReadDocument = nil

            XCTAssertTrue(substituted, "\(label): substitution must have fired")
            XCTAssertEqual(res.data?.saved, false, "\(label): save MUST fail")
            XCTAssertFalse(
                drive.renameLog.contains(where: { $0.from == tmpName || $0.to.contains(".aborted-") }),
                "\(label): substituted temp must NEVER be renamed! renames=\(drive.renameLog)"
            )
            XCTAssertTrue(drive.deleteLog.isEmpty, "\(label): substituted temp must NEVER be deleted! deletes=\(drive.deleteLog)")
            XCTAssertEqual(
                drive.docs.values.first(where: { $0.name == tmpName })?.bytes,
                expectedSubBytes,
                "\(label): substituted file must keep exact name and bytes"
            )
            XCTAssertEqual(
                drive.docs.values.first(where: { $0.name == todayName })?.bytes,
                originalBackupBytes,
                "\(label): today's backup must be restored under \(todayName)"
            )
            XCTAssertFalse(
                drive.docs.values.contains(where: { $0.name.contains(".set-aside-") || $0.name.contains(".aborted-") }),
                "\(label): no set-aside or aborted file may remain: \(drive.docs.values.map(\.name))"
            )
        }

        // Part B: First backup of a day (no earlier copy today).
        for sameSize in [false, true] {
            let label = "firstcopy-\(sameSize ? "same-size" : "18-bytes")"
            let storage = tempDir.appendingPathComponent("rn-p2-\(label)", isDirectory: true)
            let scratch = tempDir.appendingPathComponent("rn-p2-\(label)-scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let dbPath = storage.appendingPathComponent("ring.db").path
            do {
                let db = try RingDatabase(path: dbPath)
                try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T08:00")!, value: 60)])
            }
            let drive = FaultySwiftDrive(todayName: todayName)
            drive.pathAsIdAndConflictRename = true
            XCTAssertEqual(
                AndroidBackupRuntime.checkAndSelectFolder(
                    storageDir: storage.path, dbPath: dbPath,
                    folderUri: folderUri, folderName: "Raavu",
                    timeZoneID: "America/Chicago", now: t1,
                    folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch)
                ).data?.accepted,
                true
            )

            drive.renameLog.removeAll()
            drive.deleteLog.removeAll()
            var substituted = false
            var expectedSubBytes = other18Bytes
            var tmpReadsDone = 0
            // PhoneBackupSave reads temp twice (size + digest), then calls rename(temp -> todayName),
            // which queries queryChildren() right before the pre-rename temp check!
            drive.onReadDocument = { docName in
                if docName == tmpName { tmpReadsDone += 1 }
            }
            drive.onQueryChildren = {
                guard tmpReadsDone >= 2,
                      !substituted,
                      let tmpDoc = drive.docs.values.first(where: { $0.name == tmpName }) else {
                    return
                }
                substituted = true
                if sameSize {
                    var alt = tmpDoc.bytes
                    if !alt.isEmpty { alt[0] ^= 0xFF; alt[alt.count - 1] ^= 0x5A }
                    expectedSubBytes = alt
                } else {
                    expectedSubBytes = other18Bytes
                }
                tmpDoc.bytes = expectedSubBytes
            }

            let res = AndroidBackupRuntime.runBackup(
                storageDir: storage.path, dbPath: dbPath, expectedFolderUri: folderUri,
                timeZoneID: "America/Chicago", use24HourClock: true, localeID: "en-US",
                keyBytes: key1, saltBytes: salt1, rounds: 600_000, now: t1,
                folderAccess: FaultySwiftSafBridge(drive: drive, scratchDir: scratch),
                sealer: sealer
            )
            drive.onReadDocument = nil
            drive.onQueryChildren = nil

            XCTAssertTrue(substituted, "\(label): substitution must have fired during pre-rename listing")
            XCTAssertEqual(res.data?.saved, false, "\(label): save MUST fail")
            XCTAssertFalse(
                drive.renameLog.contains(where: { $0.from == tmpName || $0.to.contains(".aborted-") }),
                "\(label): substituted temp must NEVER be renamed! renames=\(drive.renameLog)"
            )
            XCTAssertTrue(drive.deleteLog.isEmpty, "\(label): substituted temp must NEVER be deleted! deletes=\(drive.deleteLog)")
            XCTAssertEqual(
                drive.docs.values.first(where: { $0.name == tmpName })?.bytes,
                expectedSubBytes,
                "\(label): substituted file must keep exact name and bytes"
            )
            XCTAssertNil(
                drive.docs.values.first(where: { $0.name == todayName }),
                "\(label): todayName must NOT exist on failed first copy"
            )
            XCTAssertFalse(
                drive.docs.values.contains(where: { $0.name.contains(".aborted-") }),
                "\(label): no .aborted- file may be created: \(drive.docs.values.map(\.name))"
            )
        }
    }
}
