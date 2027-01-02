#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif
import CRaavuZlib
import Foundation
import RingDiaryCore
import RingKit
import RingStore
import RingTime

// MARK: - Temporary copy cleanup (D5)

/// Names and cleanup of temporary backup/restore copies on Android (`cacheDir` / `TMPDIR`),
/// mirroring `TempCopiesOnDisk` (`ios/RingDiary/RingDiary/PhoneBackupFiles.swift`).
public enum AndroidBackupTempCopies {
    public static let backupPrefix = "phone-backup-"
    public static let restorePrefix = "phone-restore-"
    public static let importGzipPrefix = "ring-import-gz-"

    private static let launchCleanupLock = NSLock()
    private static var didRunLaunchCleanup = false

    public static func isOurs(_ name: String) -> Bool {
        name.hasPrefix(backupPrefix)
            || name.hasPrefix(restorePrefix)
            || name.hasPrefix(importGzipPrefix)
    }

    public static func removeAtLaunch(in directories: [URL] = [FileManager.default.temporaryDirectory]) {
        for dir in directories {
            _ = DeleteAllData.emptyTemporary(dir, isOurs: isOurs)
        }
    }

    /// Sweeps leftover temporary backup/restore copies at most once per OS process so a later
    /// `configureSync` call can never delete a staged restore file while restore is reading it
    /// (Round 1 Point 10).
    public static func removeAtLaunchOnce(in directories: [URL] = [FileManager.default.temporaryDirectory]) {
        let shouldRun = launchCleanupLock.withLock { () -> Bool in
            guard !didRunLaunchCleanup else { return false }
            didRunLaunchCleanup = true
            return true
        }
        guard shouldRun else { return }
        removeAtLaunch(in: directories)
    }

    #if DEBUG
    public static func resetLaunchCleanupForTests() {
        launchCleanupLock.withLock {
            didRunLaunchCleanup = false
        }
    }
    #endif
}

// MARK: - Persisted backup configuration (`raavu-backups.json`)

/// Persisted Android backup metadata (`<storageDir>/raavu-backups.json`, schema 1).
/// Stores this install's random `owner` UUID, the chosen SAF folder URI & display name, and
/// shared `RingDiaryCore.PhoneBackupState` (`lastBackupAt`, `lastBackupDay`, `lastFailureAt`,
/// `chosenAt`, `written`). Never stores any password, key, ring address, or reading.
public struct AndroidBackupConfig: Codable, Equatable, Sendable {
    public static let currentSchema = 1
    public static let kindValue = "raavu-android-backups"

    public var kind: String
    public var schema: Int
    public var owner: String
    public var folderUri: String?
    public var folderName: String?
    public var state: PhoneBackupState
    /// Hex-encoded 8-byte `BackupLock.keyID` of the last successful backup, used to ensure
    /// "unchanged" skipping only happens when the day, folder, and password key are all unchanged.
    public var lastBackupKeyIdHex: String?
    /// Folder URI of the last successful backup.
    public var lastBackupFolderUri: String?
    /// Marker folder UUID of the currently selected folder (when known), so a stale folder bridge
    /// pointing at a previously chosen folder is refused even before writing (Round 1 Point 5).
    public var selectedFolderNumber: String?

    public init(
        kind: String = AndroidBackupConfig.kindValue,
        schema: Int = AndroidBackupConfig.currentSchema,
        owner: String = UUID().uuidString,
        folderUri: String? = nil,
        folderName: String? = nil,
        state: PhoneBackupState = PhoneBackupState(),
        lastBackupKeyIdHex: String? = nil,
        lastBackupFolderUri: String? = nil,
        selectedFolderNumber: String? = nil
    ) {
        self.kind = kind
        self.schema = schema
        self.owner = owner.isEmpty ? UUID().uuidString : owner
        self.folderUri = folderUri
        self.folderName = folderName
        self.state = state
        self.lastBackupKeyIdHex = lastBackupKeyIdHex
        self.lastBackupFolderUri = lastBackupFolderUri
        self.selectedFolderNumber = selectedFolderNumber
    }

    public var hasFolder: Bool {
        guard let uri = folderUri, !uri.isEmpty else { return false }
        return true
    }

    public var writtenCopies: [WrittenCopy] {
        state.written.map {
            WrittenCopy(
                folder: $0.folder,
                day: $0.day,
                bytes: $0.bytes,
                contentSHA256: $0.contentSHA256,
                fileSHA256: $0.fileSHA256,
                damage: $0.damage
            )
        }
    }
}

/// Result of reading `<storageDir>/raavu-backups.json` without silently inventing a new owner
/// when the file is damaged, unreadable, or written by a newer version of Raavu.
public enum AndroidBackupConfigReadState: Equatable, Sendable {
    case missing
    case loaded(AndroidBackupConfig)
    case newerVersion
    case damaged
    case unreadable

    public var config: AndroidBackupConfig? {
        if case .loaded(let cfg) = self { return cfg }
        return nil
    }

    public var problemCode: String? {
        switch self {
        case .missing, .loaded: return nil
        case .newerVersion: return "config_newer_version"
        case .damaged: return "config_damaged"
        case .unreadable: return "config_unreadable"
        }
    }

    public var problemMessage: String? {
        switch self {
        case .missing, .loaded: return nil
        case .newerVersion: return AndroidWording.backupConfigNewerVersion
        case .damaged, .unreadable: return AndroidWording.backupConfigUnreadable
        }
    }
}

public enum AndroidBackupConfigError: Error, Equatable, Sendable {
    case newerVersion
    case damaged
    case unreadable
    case cannotMoveOldFile
}

public enum AndroidBackupSealerError: Error, Equatable, Sendable {
    case outOfMemory
}

public enum AndroidBackupStore {
    public static let fileName = "raavu-backups.json"
    public static let minCreatePasswordRounds: UInt32 = 600_000
    public static let maxRestorePasswordRounds: UInt32 = 5_000_000
    public static let maxRestoreFileBytes: Int64 = 4 * 1024 * 1024 * 1024 + 64 * 1024 * 1024
    /// Maximum size of a locked (`"RRBK"`) backup read whole into Android JVM/native memory during
    /// sealing or unlocking. Measured on Android 16 emulator (`maxMemory = 192 MiB`): 32 MiB passes
    /// seal + open cleanly, while 48 MiB hits `OutOfMemoryError`. Unlocked streaming SQLite/gzip
    /// imports keep the 4 GiB cap above.
    public static let maxLockedBackupBytes: Int64 = 32 * 1024 * 1024
    /// Reserve room for the 34-byte `"RRBK"` header + 12-byte GCM nonce + 16-byte tag.
    public static let maxLockedPlainBackupBytes: Int64 = maxLockedBackupBytes - 1024

    private static let ioLock = NSLock()

    public static func fileURL(in storageDir: String) -> URL {
        URL(fileURLWithPath: storageDir, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    /// Reads `<storageDir>/raavu-backups.json` and classifies missing vs loaded vs newer-version
    /// vs damaged/unreadable without modifying disk.
    public static func readState(storageDir: String) -> AndroidBackupConfigReadState {
        ioLock.withLock {
            readStateLocked(storageDir: storageDir)
        }
    }

    /// Reads `<storageDir>/raavu-backups.json`, returning a fresh default config only when missing.
    /// Prefer `readState(storageDir:)` wherever damaged or newer-version files must be surfaced.
    public static func read(storageDir: String) -> AndroidBackupConfig {
        ioLock.withLock {
            readStateLocked(storageDir: storageDir).config ?? AndroidBackupConfig()
        }
    }

    private struct SchemaProbe: Decodable {
        let kind: String?
        let schema: Int?
    }

    private static func readStateLocked(storageDir: String) -> AndroidBackupConfigReadState {
        let url = fileURL(in: storageDir)
        var st = stat()
        if lstat(url.path, &st) != 0 {
            return errno == ENOENT ? .missing : .unreadable
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return .unreadable
        }
        guard let data = try? Data(contentsOf: url) else {
            return .unreadable
        }
        if let probe = try? JSONDecoder().decode(SchemaProbe.self, from: data),
           probe.kind == AndroidBackupConfig.kindValue,
           let schema = probe.schema,
           schema > AndroidBackupConfig.currentSchema {
            return .newerVersion
        }
        guard let decoded = try? JSONDecoder().decode(AndroidBackupConfig.self, from: data),
              decoded.kind == AndroidBackupConfig.kindValue,
              decoded.schema == AndroidBackupConfig.currentSchema,
              !decoded.owner.isEmpty else {
            return .damaged
        }
        return .loaded(decoded)
    }

    /// Reads (ensuring a stable persisted `owner`), mutates, and atomically writes `raavu-backups.json`.
    /// Refuses to overwrite a newer-version, damaged, or unreadable file.
    @discardableResult
    public static func update(
        storageDir: String,
        _ mutate: (inout AndroidBackupConfig) -> Void
    ) throws -> AndroidBackupConfig {
        try DataGate.shared.check()
        return try ioLock.withLock {
            try DataGate.shared.check()
            var config: AndroidBackupConfig
            switch readStateLocked(storageDir: storageDir) {
            case .missing:
                config = AndroidBackupConfig()
            case .loaded(let existing):
                config = existing
            case .newerVersion:
                throw AndroidBackupConfigError.newerVersion
            case .damaged:
                throw AndroidBackupConfigError.damaged
            case .unreadable:
                throw AndroidBackupConfigError.unreadable
            }
            mutate(&config)
            config.kind = AndroidBackupConfig.kindValue
            config.schema = AndroidBackupConfig.currentSchema
            if config.owner.isEmpty {
                config.owner = UUID().uuidString
            }
            try writeAtomic(config, to: fileURL(in: storageDir))
            return config
        }
    }

    /// Moves a damaged or unreadable `raavu-backups.json` aside (`raavu-backups.json.damaged-N`)
    /// and writes a fresh empty config with a new owner UUID (Round 1 Point 7).
    /// Explicitly refuses `.newerVersion` so a file saved by a newer app version is never replaced.
    @discardableResult
    public static func resetDamagedConfig(storageDir: String) throws -> AndroidBackupConfig {
        try DataGate.shared.check()
        return try ioLock.withLock {
            try AndroidDataGateBarrier.withAccess {
                let state = readStateLocked(storageDir: storageDir)
                switch state {
                case .newerVersion:
                    throw AndroidBackupConfigError.newerVersion
                case .missing:
                    let fresh = AndroidBackupConfig()
                    try writeAtomic(fresh, to: fileURL(in: storageDir))
                    return fresh
                case .loaded(let existing):
                    return existing
                case .damaged, .unreadable:
                    let url = fileURL(in: storageDir)
                    let dir = url.deletingLastPathComponent()
                    var movedAside: URL?
                    var st = stat()
                    if lstat(url.path, &st) == 0 {
                        var chosen: URL?
                        for n in 1...99 {
                            let candidate = dir.appendingPathComponent("\(fileName).damaged-\(n)")
                            var cst = stat()
                            if lstat(candidate.path, &cst) != 0 && errno == ENOENT {
                                chosen = candidate
                                break
                            }
                        }
                        guard let backupURL = chosen else {
                            throw AndroidBackupConfigError.cannotMoveOldFile
                        }
                        guard rename(url.path, backupURL.path) == 0 else {
                            throw AndroidBackupConfigError.cannotMoveOldFile
                        }
                        movedAside = backupURL
                        let dirFD = open(dir.path, O_RDONLY)
                        if dirFD >= 0 {
                            _ = fsync(dirFD)
                            close(dirFD)
                        }
                    }
                    let fresh = AndroidBackupConfig()
                    do {
                        try writeAtomic(fresh, to: url)
                    } catch {
                        if let backupURL = movedAside {
                            _ = rename(backupURL.path, url.path)
                        }
                        throw error
                    }
                    return fresh
                }
            }
        }
    }

    private static func writeAtomic(_ config: AndroidBackupConfig, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(config)

        try AndroidDataGateBarrier.withAccess {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var lastErrno: Int32 = EIO
            var tmpURL: URL?
            var fd: Int32 = -1
            for _ in 0..<16 {
                let candidate = dir.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
                let opened = open(candidate.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                if opened >= 0 {
                    fd = opened
                    tmpURL = candidate
                    break
                }
                lastErrno = errno
                if lastErrno != EEXIST { break }
            }
            guard fd >= 0, let tmp = tmpURL else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(lastErrno))
            }
            var committed = false
            defer {
                if fd >= 0 { close(fd) }
                if !committed { _ = unlink(tmp.path) }
            }
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = write(fd, base.advanced(by: written), raw.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    written += n
                }
            }
            if fsync(fd) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            close(fd)
            fd = -1
            if rename(tmp.path, url.path) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            committed = true
            let dirFD = open(dir.path, O_RDONLY)
            if dirFD >= 0 {
                _ = fsync(dirFD)
                close(dirFD)
            }
        }
    }
}

// MARK: - Folder & Sealer callback adapters (JNI or tests)

public enum AndroidBackupFolderError: Error, Sendable {
    case failed(String)
    case noSpace
}

private func isNoSpaceError(_ error: Error) -> Bool {
    if case AndroidBackupFolderError.noSpace = error { return true }
    if case AndroidBackupFolderError.failed(let code) = error, code == "no_space" { return true }
    var current: NSError? = error as NSError
    var depth = 0
    while let ns = current, depth < 8 {
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
        let desc = ns.localizedDescription.lowercased()
        if desc.contains("no space left") || desc.contains("enospc") { return true }
        current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        depth += 1
    }
    return false
}

/// Android extension over `PhoneBackupFolderAccess` supporting:
/// - streaming an existing backup file out of the folder into a private temporary file (Round 2 A1),
/// - passing verified new-copy metadata and shared `PhoneBackupName.setAsideNames` into `replace`
///   so `replace` stages visibly under a restorable set-aside name, verifies final bytes, and
///   re-verifies the old copy before deletion (Round 2 A2–A4, B).
public protocol AndroidVerifiedReplaceFolderAccess: PhoneBackupFolderAccess {
    func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String])
    func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws
    /// Moves ONLY the exact file handle that this run's own `rename` just placed at `name` aside
    /// to a free hidden `.<name>.aborted-N.tmp` name after a failed final verification check.
    /// Must refuse without touching anything if `name` is not provably that just-renamed handle.
    func moveOwnRenamedAside(_ name: String) throws
    /// Deletes a temporary file created by THIS run, ONLY by its own tracked handle and ONLY when
    /// its streamed bytes match `expectedDigest`. Otherwise leaves the file untouched (Round 4 B).
    func deleteOwnTemp(_ name: String, expectedDigest: String) throws
}

private final class NoSpaceTrackingFolderAccess: AndroidVerifiedReplaceFolderAccess {
    enum FailureEarlierCopyVerdict {
        case keptAt(String)
        case backAtToday
        case unconfirmed
    }

    private let base: any PhoneBackupFolderAccess
    private let lock = NSLock()
    private var _sawNoSpace = false
    private var expectedTargetName: String?
    private var expectedOldDigest: String?
    private var expectedInitialTodaySize: Int64?
    private var expectedInitialTodayDigest: String?
    private var expectedNewDigest: String?
    private var expectedNewBytes: Int64 = -1
    private var setAsideOrdered: [String] = []
    private var setAsideCandidates: Set<String> = []
    private var owner: String = ""
    private var activeFolder: String = ""
    private var recordedDigestsByFolder: [String: Set<String>] = [:]
    private var hasCapturedInitialSetAsides = false
    private var initialListedNames: Set<String> = []
    private var initialListedSetAsideNames: Set<String> = []
    private var movedOldToSetAside: String?
    private var reportedKeptAsName: String?
    private var _attemptedMoveOrReplaceOldCopy = false
    private var _todayChangedBeforeSetAside = false
    private var createdTempEntries: [(name: String, digest: String)] = []
    private var expectedMarkerDigest: String?
    private var digestWorkDir: URL?

    var sawNoSpace: Bool { lock.withLock { _sawNoSpace } }
    var attemptedMoveOrReplaceOldCopy: Bool { lock.withLock { _attemptedMoveOrReplaceOldCopy } }
    var todayChangedBeforeSetAside: Bool { lock.withLock { _todayChangedBeforeSetAside } }

    init(_ base: any PhoneBackupFolderAccess) {
        self.base = base
    }

    func configureExpectedWrite(
        targetName: String,
        oldDigest: String?,
        initialTodaySize: Int64?,
        initialTodayDigest: String?,
        newDigest: String,
        newBytes: Int64,
        setAsideNames: [String],
        owner: String,
        initialFolder: String,
        recordedTodayDigestsByFolder: [String: Set<String>],
        workDir: URL
    ) {
        lock.withLock {
            expectedTargetName = targetName
            expectedOldDigest = oldDigest
            expectedInitialTodaySize = initialTodaySize
            expectedInitialTodayDigest = initialTodayDigest
            expectedNewDigest = newDigest
            expectedNewBytes = newBytes
            setAsideOrdered = setAsideNames
            setAsideCandidates = Set(setAsideNames)
            self.owner = owner
            activeFolder = initialFolder
            recordedDigestsByFolder = recordedTodayDigestsByFolder
            hasCapturedInitialSetAsides = false
            initialListedNames = []
            initialListedSetAsideNames = []
            movedOldToSetAside = nil
            reportedKeptAsName = nil
            _attemptedMoveOrReplaceOldCopy = false
            _todayChangedBeforeSetAside = false
            createdTempEntries = []
            expectedMarkerDigest = nil
            digestWorkDir = workDir
        }
        (base as? AndroidVerifiedReplaceFolderAccess)?.setExpectedNewCopy(
            digest: newDigest,
            bytes: newBytes,
            setAsideNames: setAsideNames
        )
    }

    func setExpectedNewCopy(digest: String, bytes: Int64, setAsideNames: [String]) {
        lock.withLock {
            expectedNewDigest = digest
            expectedNewBytes = bytes
            setAsideOrdered = setAsideNames
            setAsideCandidates = Set(setAsideNames)
        }
        (base as? AndroidVerifiedReplaceFolderAccess)?.setExpectedNewCopy(
            digest: digest,
            bytes: bytes,
            setAsideNames: setAsideNames
        )
    }

    func copyToLocalFile(_ name: String, toPath destPath: String, maxBytes: Int64) throws {
        guard let readable = base as? AndroidVerifiedReplaceFolderAccess else {
            throw AndroidBackupFolderError.failed("copy_to_local_unsupported")
        }
        do {
            try readable.copyToLocalFile(name, toPath: destPath, maxBytes: maxBytes)
        } catch {
            recordIfNoSpace(error)
            throw error
        }
    }

    func moveOwnRenamedAside(_ name: String) throws {
        guard let verified = base as? AndroidVerifiedReplaceFolderAccess else {
            throw AndroidBackupFolderError.failed("move_own_renamed_aside_unsupported")
        }
        do {
            try verified.moveOwnRenamedAside(name)
        } catch {
            recordIfNoSpace(error)
            throw error
        }
    }

    func deleteOwnTemp(_ name: String, expectedDigest: String) throws {
        guard let verified = base as? AndroidVerifiedReplaceFolderAccess else {
            throw AndroidBackupFolderError.failed("delete_own_temp_unsupported")
        }
        try verified.deleteOwnTemp(name, expectedDigest: expectedDigest)
    }

    /// Round 4 Point B: After a failed save, delete any temporary file created by THIS run,
    /// strictly by its own tracked handle and ONLY when its bytes match this run's digest.
    func cleanupOwnTempFilesAfterFailure() {
        let entries = lock.withLock { () -> [(name: String, digest: String)] in
            let current = createdTempEntries
            createdTempEntries = []
            return current
        }
        guard let verified = base as? AndroidVerifiedReplaceFolderAccess else { return }
        for entry in entries {
            try? verified.deleteOwnTemp(entry.name, expectedDigest: entry.digest)
        }
    }

    private func computeDigestForData(_ data: Data) -> String? {
        guard let dir = lock.withLock({ digestWorkDir }) else { return nil }
        let tmp = dir.appendingPathComponent("tmp-digest-\(UUID().uuidString).bin", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? data.write(to: tmp, options: .atomic)) != nil else { return nil }
        return try? PhoneBackupSave.fileDigest(at: tmp)
    }

    private func readFileSizeAndDigest(of name: String) -> (size: Int64, digest: String)? {
        guard let dg = try? base.digest(of: name), !dg.isEmpty else { return nil }
        if let sz = try? base.size(of: name), sz >= 0 {
            return (sz, dg)
        }
        guard let verified = base as? AndroidVerifiedReplaceFolderAccess,
              let dir = lock.withLock({ digestWorkDir }) else {
            return nil
        }
        let tmp = dir.appendingPathComponent("verify-today-\(UUID().uuidString).bin", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? verified.copyToLocalFile(name, toPath: tmp.path, maxBytes: AndroidBackupStore.maxLockedBackupBytes)) != nil else {
            return nil
        }
        var st = stat()
        guard stat(tmp.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              Int64(st.st_size) >= 0,
              (try? PhoneBackupSave.fileDigest(at: tmp)) == dg else {
            return nil
        }
        return (Int64(st.st_size), dg)
    }

    private func recordIfNoSpace(_ error: Error) {
        if isNoSpaceError(error) {
            lock.withLock { _sawNoSpace = true }
        }
    }

    private func recordKeptAsIfReported(_ error: Error) {
        if case AndroidBackupFolderError.failed(let code) = error,
           code.hasPrefix("kept_as:") {
            let keptName = String(code.dropFirst("kept_as:".count))
            if !keptName.isEmpty {
                lock.withLock { reportedKeptAsName = keptName }
            }
        }
    }

    func list() throws -> [ListedBackup] {
        do {
            let items = try base.list()
            lock.withLock {
                if !hasCapturedInitialSetAsides {
                    hasCapturedInitialSetAsides = true
                    initialListedNames = Set(items.map(\.name))
                    initialListedSetAsideNames = initialListedNames.intersection(setAsideCandidates)
                }
            }
            return items
        } catch {
            recordIfNoSpace(error)
            throw error
        }
    }
    func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead {
        let marker = base.readMarker(listed: listed)
        let own = lock.withLock { owner }
        if !own.isEmpty,
           case .ready(writeMarker: false, let folderNum) = PhoneBackupFolder.verdict(names: listed, marker: marker, owner: own),
           let folderNum, !folderNum.isEmpty {
            lock.withLock { activeFolder = folderNum }
        }
        return marker
    }
    func create(_ name: String, contents: Data) throws {
        // Round 5 B4 (Codex rare follow-up 1): Compute the expected marker digest BEFORE writing
        // anything to the folder; if it cannot be computed, stop immediately without creating the
        // marker temp file.
        let isTemp = name.hasPrefix(".") && name.hasSuffix(".tmp")
        let isMarkerTemp = PhoneBackupFolder.markerTempNames.contains(name)
        let precomputedDigest: String?
        if isTemp {
            precomputedDigest = computeDigestForData(contents)
            if isMarkerTemp {
                guard let digest = precomputedDigest, !digest.isEmpty else {
                    throw AndroidBackupFolderError.failed("marker_digest_unavailable")
                }
            }
        } else {
            precomputedDigest = nil
        }
        do {
            try base.create(name, contents: contents)
            if isTemp, let digest = precomputedDigest, !digest.isEmpty {
                lock.withLock {
                    createdTempEntries.append((name: name, digest: digest))
                    if isMarkerTemp {
                        expectedMarkerDigest = digest
                    }
                }
                // Round 4 table-test fix: Verify newly written marker temp bytes before renaming
                // to roshi-ring-backups.json so a 1-byte corruption during create never locks out
                // the folder as other_owner on every later backup.
                if isMarkerTemp {
                    guard (try? base.digest(of: name)) == digest else {
                        throw AndroidBackupFolderError.failed("marker_verify_failed")
                    }
                }
            }
        } catch {
            recordIfNoSpace(error)
            throw error
        }
    }
    func copy(localFile path: String, to name: String) throws {
        do {
            try base.copy(localFile: path, to: name)
            if name.hasPrefix(".") && name.hasSuffix(".tmp"),
               let wantDigest = lock.withLock({ expectedNewDigest }), !wantDigest.isEmpty {
                lock.withLock { createdTempEntries.append((name: name, digest: wantDigest)) }
            }
        } catch {
            recordIfNoSpace(error)
            throw error
        }
    }
    func rename(_ from: String, to: String) throws {
        let cfg = lock.withLock {
            (
                targetName: expectedTargetName,
                initialSize: expectedInitialTodaySize,
                initialDigest: expectedInitialTodayDigest,
                newDigest: expectedNewDigest,
                newBytes: expectedNewBytes,
                setAsides: setAsideCandidates,
                movedSetAside: movedOldToSetAside,
                recordedDigests: recordedDigestsByFolder[activeFolder] ?? []
            )
        }
        // Moving today's old copy out to a visible set-aside name (new-password / set-aside path,
        // and the fallback path after `file_changed`):
        if let target = cfg.targetName, from == target, cfg.setAsides.contains(to) {
            // Extra-round Point 1: Re-read today's file itself right before renaming it to a
            // set-aside name. Path-based IDs stay identical when another file replaces today's
            // file in place, so the bytes (size + SHA-256) decide: another size or digest (or
            // unreadable file) leaves today's file untouched and stops without saving.
            guard let wantSize = cfg.initialSize,
                  let wantDigest = cfg.initialDigest,
                  !wantDigest.isEmpty,
                  let live = readFileSizeAndDigest(of: from),
                  live.size == wantSize,
                  live.digest == wantDigest else {
                lock.withLock {
                    _attemptedMoveOrReplaceOldCopy = true
                    _todayChangedBeforeSetAside = true
                }
                throw AndroidBackupFolderError.failed("today_changed_before_set_aside")
            }
            lock.withLock { _attemptedMoveOrReplaceOldCopy = true }
            do {
                try base.rename(from, to: to)
                lock.withLock { movedOldToSetAside = to }
                return
            } catch {
                if case AndroidBackupFolderError.failed(let code) = error, code == "source_bytes_changed" {
                    lock.withLock { _todayChangedBeforeSetAside = true }
                }
                recordKeptAsIfReported(error)
                recordIfNoSpace(error)
                throw error
            }
        }
        // Final rename into today's name on first-copy or set-aside path (Round 2 A3 + Round 3 Points 2–3 + 8312843695 Point 2):
        if let target = cfg.targetName, to == target, let wantDigest = cfg.newDigest, cfg.newBytes > 0 {
            var renameSucceeded = false
            var renameErrorCode: String? = nil
            do {
                try base.rename(from, to: to)
                renameSucceeded = true
            } catch {
                recordIfNoSpace(error)
                if case AndroidBackupFolderError.failed(let code) = error {
                    renameErrorCode = code
                }
            }
            // Round 3 Point 2: Let the SHA-256 of the bytes read back decide — do NOT also ask the
            // provider for size(of:), because a matching digest proves exact length and bytes while a
            // late or failing size query would falsely fail a good save. Checking digest after a
            // lost reply (`rename_failed`) recovers cleanly when the provider moved our copy and
            // dropped its reply, while an explicit pre-rename refusal (such as `new_file_mismatch`,
            // `destination_exists`, or `rename_name_mismatch`) never adopts another file at `to`.
            let allowLostReplyDigestRecovery = (renameErrorCode == "rename_failed")
            let verified = (renameSucceeded || allowLostReplyDigestRecovery) && (try? base.digest(of: to)) == wantDigest
            if verified {
                return
            }
            // Only when this run's own last rename succeeded and the final digest check failed, ask the
            // bridge to move THAT exact just-renamed handle to a free hidden `.aborted-N.tmp` name
            // (the bridge refuses unless `to` is still its own handle).
            if renameSucceeded {
                try? (base as? AndroidVerifiedReplaceFolderAccess)?.moveOwnRenamedAside(to)
            }
            // If the set-aside path already moved today's old copy out to `setAside`, verify the
            // old copy's bytes FIRST (via tracked handle, A1), then ask the listing right BEFORE
            // moving it back (A4) so a newly arrived document at `to` is never overwritten.
            if let setAside = cfg.movedSetAside {
                let liveOldDigest = try? base.digest(of: setAside)
                if let liveOldDigest, cfg.recordedDigests.contains(liveOldDigest) {
                    let liveNames = (try? base.list()).map { Set($0.map(\.name)) }
                    if let liveNames, !liveNames.contains(to) {
                        _ = try? base.rename(setAside, to: to)
                    }
                }
            }
            throw AndroidBackupFolderError.failed(renameErrorCode == "new_file_mismatch" ? "new_file_mismatch" : "final_verify_failed")
        }
        // Round 4 table-test fix + Round 5 B4: Require an expected marker digest before renaming
        // into markerName, and verify marker bytes afterwards; if corrupted during rename, move our
        // own just-renamed handle aside so the folder is not permanently locked out as other_owner.
        if to == PhoneBackupFolder.markerName {
            guard let wantMarkerDigest = lock.withLock({ expectedMarkerDigest }), !wantMarkerDigest.isEmpty else {
                throw AndroidBackupFolderError.failed("marker_digest_unavailable")
            }
            var renameSucceeded = false
            do {
                try base.rename(from, to: to)
                renameSucceeded = true
            } catch {
                recordIfNoSpace(error)
            }
            if (try? base.digest(of: to)) == wantMarkerDigest {
                return
            }
            if renameSucceeded {
                try? (base as? AndroidVerifiedReplaceFolderAccess)?.moveOwnRenamedAside(to)
            }
            throw AndroidBackupFolderError.failed("marker_verify_failed")
        }
        do { try base.rename(from, to: to) } catch { recordIfNoSpace(error); throw error }
    }
    func replace(_ name: String, with from: String, expecting digest: String) throws {
        // Round 3 Point 4: Replace ONLY the exact file digest proven in Step 2c's trial import.
        let verifiedOld = lock.withLock { expectedOldDigest }
        guard let verifiedOld, !verifiedOld.isEmpty, digest == verifiedOld else {
            throw PhoneBackupFileChanged()
        }
        lock.withLock { _attemptedMoveOrReplaceOldCopy = true }
        do {
            try base.replace(name, with: from, expecting: digest)
        } catch {
            recordKeptAsIfReported(error)
            recordIfNoSpace(error)
            throw error
        }
        // Round 3 Point 2: Nothing may fail the save after `base.replace` deletes the old copy; the
        // bridge has already streamed and verified the final bytes before deleting anything.
    }

    func verifyEarlierCopyAfterFailure() -> FailureEarlierCopyVerdict {
        let state = lock.withLock {
            (
                targetName: expectedTargetName,
                setAsidesOrdered: setAsideOrdered,
                initialNames: initialListedNames,
                initialSetAsides: initialListedSetAsideNames,
                movedSetAside: movedOldToSetAside,
                reportedKeptAs: reportedKeptAsName,
                recordedDigests: recordedDigestsByFolder[activeFolder] ?? []
            )
        }
        guard !state.recordedDigests.isEmpty else {
            return .unconfirmed
        }
        let afterListing = try? base.list()
        let listedNames = afterListing.map { Set($0.map(\.name)) }
        // Point 1 (8311893258): When replace() explicitly reported the real file name our old
        // backup landed at (for example a provider conflict name like `...set-aside-1.db (1).gz`)
        // via `kept_as:<name>`, verify THAT exact file first and never fall through to another
        // set-aside slot (which may hold a separate incoming file with identical bytes!).
        if let reported = state.reportedKeptAs {
            if !reported.isEmpty,
               reported != state.targetName,
               listedNames?.contains(reported) == true,
               !state.initialNames.contains(reported),
               let liveDigest = try? base.digest(of: reported),
               state.recordedDigests.contains(liveDigest) {
                return .keptAt(reported)
            }
        } else {
            // Point 1 (8311893258): When we did not report a kept-as name and did not move today's
            // copy to a set-aside slot ourselves, check whether today's backup is intact under
            // today's name BEFORE scanning set-aside slots — otherwise a separate byte-identical
            // incoming file that landed in set-aside-1 (after we moved our own copy back to today's
            // name) would be misreported as our kept copy.
            if state.movedSetAside == nil,
               let target = state.targetName,
               listedNames?.contains(target) == true,
               let liveTodayDigest = try? base.digest(of: target),
               state.recordedDigests.contains(liveTodayDigest) {
                return .backAtToday
            }
            // Round 3 Point 3 + Addition + Round 4 A1: Check every new set-aside name for today in
            // the fresh listing (and the set-aside handle this run moved to, in case the listing lags)
            // and confirm its bytes against the recorded digests before ever saying "still safe as <name>".
            for candidate in state.setAsidesOrdered {
                let isListedNew = listedNames?.contains(candidate) == true && !state.initialSetAsides.contains(candidate)
                let isMovedThisRun = state.movedSetAside == candidate && !state.initialSetAsides.contains(candidate)
                guard isListedNew || isMovedThisRun else {
                    continue
                }
                if let liveDigest = try? base.digest(of: candidate),
                   state.recordedDigests.contains(liveDigest) {
                    return .keptAt(candidate)
                }
            }
        }
        // If listing failed and our moved set-aside handle could not be confirmed above, stay unconfirmed.
        guard let listedNames else {
            return .unconfirmed
        }
        // If a recorded digest is confirmed back under today's name instead (e.g. rollback moved it
        // back even with a lost reply), return normal failure wording without a set-aside name.
        if let target = state.targetName,
           listedNames.contains(target),
           let liveTodayDigest = try? base.digest(of: target),
           state.recordedDigests.contains(liveTodayDigest) {
            return .backAtToday
        }
        return .unconfirmed
    }
    func size(of name: String) throws -> Int64 {
        do { return try base.size(of: name) } catch { recordIfNoSpace(error); throw error }
    }
    func digest(of name: String) throws -> String {
        do { return try base.digest(of: name) } catch { recordIfNoSpace(error); throw error }
    }
}

/// Callback adapter connecting shared `PhoneBackupSave` to Android SAF (`DocumentsContract`) via JNI
/// or to any local/in-memory folder implementation in Swift unit tests.
public final class AndroidBackupFolderBridge: PhoneBackupFolderAccess {
    public let listFn: () throws -> [ListedBackup]
    public let readMarkerFn: ([String]) -> PhoneBackupFolder.MarkerRead
    public let createFn: (String, Data) throws -> Void
    public let copyFn: (String, String) throws -> Void
    public let renameFn: (String, String) throws -> Void
    public let replaceFn: (String, String, String) throws -> Void
    public let sizeFn: (String) throws -> Int64
    public let digestFn: (String) throws -> String

    public init(
        list: @escaping () throws -> [ListedBackup],
        readMarker: @escaping ([String]) -> PhoneBackupFolder.MarkerRead,
        create: @escaping (String, Data) throws -> Void,
        copy: @escaping (String, String) throws -> Void,
        rename: @escaping (String, String) throws -> Void,
        replace: @escaping (String, String, String) throws -> Void,
        size: @escaping (String) throws -> Int64,
        digest: @escaping (String) throws -> String
    ) {
        self.listFn = list
        self.readMarkerFn = readMarker
        self.createFn = create
        self.copyFn = copy
        self.renameFn = rename
        self.replaceFn = replace
        self.sizeFn = size
        self.digestFn = digest
    }

    public func list() throws -> [ListedBackup] { try listFn() }
    public func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { readMarkerFn(listed) }
    public func create(_ name: String, contents: Data) throws { try createFn(name, contents) }
    public func copy(localFile path: String, to name: String) throws { try copyFn(path, name) }
    public func rename(_ from: String, to: String) throws { try renameFn(from, to) }
    public func replace(_ name: String, with from: String, expecting digest: String) throws {
        try replaceFn(name, from, digest)
    }
    public func size(of name: String) throws -> Int64 { try sizeFn(name) }
    public func digest(of name: String) throws -> String { try digestFn(name) }
}

private final class OomTrackingBackupSealer: BackupSealer {
    private let base: any BackupSealer
    private let lock = NSLock()
    private var _sawOutOfMemory = false

    var sawOutOfMemory: Bool { lock.withLock { _sawOutOfMemory } }

    init(_ base: any BackupSealer) {
        self.base = base
    }

    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        do {
            return try base.seal(plain, key: key, aad: aad)
        } catch AndroidBackupSealerError.outOfMemory {
            lock.withLock { _sawOutOfMemory = true }
            throw AndroidBackupSealerError.outOfMemory
        }
    }

    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        do {
            return try base.open(sealed, key: key, aad: aad)
        } catch AndroidBackupSealerError.outOfMemory {
            lock.withLock { _sawOutOfMemory = true }
            throw AndroidBackupSealerError.outOfMemory
        }
    }
}

/// `BackupSealer` implementation backed by Kotlin JCA AES-256-GCM (or a test sealer in unit tests).
public final class CallbackBackupSealer: BackupSealer {
    private let sealFn: (Data, Data, Data) throws -> Data
    private let openFn: (Data, Data, Data) throws -> Data

    public init(
        seal: @escaping (Data, Data, Data) throws -> Data,
        open: @escaping (Data, Data, Data) throws -> Data
    ) {
        self.sealFn = seal
        self.openFn = open
    }

    public func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        try sealFn(plain, key, aad)
    }

    public func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        try openFn(sealed, key, aad)
    }
}

// MARK: - Bridge payloads

public struct BackupFolderCheckPayload: Codable, Equatable, Sendable {
    public let accepted: Bool
    public let folderName: String?
    public let problemCode: String?
    public let problemMessage: String?
    public let readyForBackup: Bool
    public let hasRingData: Bool
}

public struct BackupStopPayload: Codable, Equatable, Sendable {
    public let stopped: Bool
    public let message: String?
}

public struct BackupRunPayload: Codable, Equatable, Sendable {
    public let saved: Bool
    public let skippedUnchanged: Bool
    public let replacedOwnCopy: Bool
    public let setAsideName: String?
    public let statusMessage: String?
    public let lastBackupText: String
    public let problemCode: String?
    public let problemMessage: String?

    public init(
        saved: Bool,
        skippedUnchanged: Bool,
        replacedOwnCopy: Bool,
        setAsideName: String?,
        statusMessage: String? = nil,
        lastBackupText: String,
        problemCode: String?,
        problemMessage: String?
    ) {
        self.saved = saved
        self.skippedUnchanged = skippedUnchanged
        self.replacedOwnCopy = replacedOwnCopy
        self.setAsideName = setAsideName
        self.statusMessage = statusMessage
        self.lastBackupText = lastBackupText
        self.problemCode = problemCode
        self.problemMessage = problemMessage
    }
}

public struct BackupInspectionPayload: Codable, Equatable, Sendable {
    /// One of: `"unlocked"`, `"password_locked"`, `"iphone_key_locked"`, `"newer_version"`,
    /// `"damaged"`, `"too_large"`, `"cannot_read"`.
    public let status: String
    public let saltBase64: String?
    public let rounds: Int?
    public let keyIdHex: String?
    public let message: String?
}

public struct RestoreResultPayload: Codable, Equatable, Sendable {
    public let restored: Bool
    public let alreadyImported: Bool
    public let wrongPassword: Bool
    public let rowsAdded: Int
    public let title: String
    public let lines: [String]
    public let errorCode: String?
}

// MARK: - Runtime orchestration (Backup & Restore)

public enum AndroidBackupRuntime {
    private static let busyLock = NSLock()
    private static var busyCount = 0

    public static var isBusy: Bool {
        busyLock.withLock { busyCount > 0 }
    }

    private static func tryAcquireBusy() -> Bool {
        busyLock.withLock {
            guard busyCount == 0 else { return false }
            busyCount += 1
            return true
        }
    }

    private static func releaseBusy() {
        busyLock.withLock {
            busyCount = max(0, busyCount - 1)
        }
    }

    /// Formats a `PhoneBackupProblem` with Android-accurate wording.
    public static func problemText(_ problem: PhoneBackupProblem, folderInUse: Bool) -> String {
        let mapped: PhoneBackupWording.Problem
        switch problem {
        case .noAccess: mapped = .noAccess
        case .notReadable: mapped = .notReadable
        case .macFolder: mapped = .macFolder
        case .otherOwner: mapped = .otherOwnerLater
        case .todayTaken: mapped = .todayTaken
        case .notSaved: mapped = .notSaved
        }
        return AndroidWording.backupProblem(folderInUse ? mapped : mapped.forFolderJustPicked)
    }

    public static func problemCode(_ problem: PhoneBackupProblem) -> String {
        switch problem {
        case .noAccess: return "no_access"
        case .notReadable: return "not_readable"
        case .macFolder: return "mac_folder"
        case .otherOwner: return "other_owner"
        case .todayTaken: return "today_taken"
        case .notSaved: return "not_saved"
        }
    }

    public static func formatLastBackup(
        _ at: Date?,
        now: Date,
        timeZone: TimeZone,
        use24HourClock: Bool,
        locale: Locale
    ) -> String {
        TodayPageBuilder.formatLock.withLock {
            let prev = ClockText.style
            ClockText.style = use24HourClock ? .hours24 : .hours12
            defer { ClockText.style = prev }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            return PhoneBackupWording.lastBackup(at, now: now, calendar: cal, locale: locale)
        }
    }

    /// Checks a newly picked folder using shared `PhoneBackupSave.check` and persists the folder
    /// choice only when `PhoneBackupProblem.keepsChosenFolder` (or `.success`).
    public static func checkAndSelectFolder(
        storageDir: String,
        dbPath: String,
        folderUri: String,
        folderName: String,
        timeZoneID: String,
        now: Date = Date(),
        folderAccess: any PhoneBackupFolderAccess,
        liveController: AndroidSyncController? = nil
    ) -> EngineEnvelope<BackupFolderCheckPayload> {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0), !folderUri.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUri = folderUri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty, !trimmedUri.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage path or folder URI is empty.")
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return .failure(code: "invalid_timezone", message: "A valid IANA or GMT offset time zone identifier is required.")
        }
        guard (try? DataGate.shared.check()) != nil else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        guard tryAcquireBusy() else {
            return .success(BackupFolderCheckPayload(
                accepted: false,
                folderName: nil,
                problemCode: "busy",
                problemMessage: AndroidWording.backupProblem(.busy),
                readyForBackup: false,
                hasRingData: false
            ))
        }
        defer { releaseBusy() }

        // Refuse to overwrite a damaged, unreadable, or newer-version backup config file.
        let initialConfigState = AndroidBackupStore.readState(storageDir: trimmedStorage)
        if let code = initialConfigState.problemCode, let msg = initialConfigState.problemMessage {
            return .success(BackupFolderCheckPayload(
                accepted: false,
                folderName: nil,
                problemCode: code,
                problemMessage: msg,
                readyForBackup: false,
                hasRingData: false
            ))
        }

        // Ensure an owner UUID exists on disk so the check is consistent with future runs.
        let config: AndroidBackupConfig
        do {
            config = try AndroidBackupStore.update(storageDir: trimmedStorage) { _ in }
        } catch let cfgErr as AndroidBackupConfigError {
            let msg = (cfgErr == .newerVersion)
                ? AndroidWording.backupConfigNewerVersion
                : AndroidWording.backupConfigUnreadable
            let code = (cfgErr == .newerVersion) ? "config_newer_version" : "config_unreadable"
            return .success(BackupFolderCheckPayload(
                accepted: false,
                folderName: nil,
                problemCode: code,
                problemMessage: msg,
                readyForBackup: false,
                hasRingData: false
            ))
        } catch {
            return .failure(code: "backup_config_error", message: AndroidWording.backupProblem(.notSaved))
        }

        let today = (WallMinute(instant: now, timeZone: zone)
            ?? AndroidRingStore.phoneNow(at: now, timeZone: zone).wall.minute).ringDay
        let checkResult = PhoneBackupSave.check(
            folderAccess,
            owner: config.owner,
            written: config.writtenCopies,
            day: today
        )
        let cleanName = folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Backups"
            : folderName.trimmingCharacters(in: .whitespacesAndNewlines)

        if case .failure(let problem) = checkResult, !problem.keepsChosenFolder {
            return .success(BackupFolderCheckPayload(
                accepted: false,
                folderName: nil,
                problemCode: problemCode(problem),
                problemMessage: problemText(problem, folderInUse: false),
                readyForBackup: false,
                hasRingData: false
            ))
        }

        var selectedFolderNumber: String? = nil
        if case .success(let plan) = checkResult, plan.markerToWrite == nil {
            selectedFolderNumber = plan.folder
        }
        do {
            try AndroidBackupStore.update(storageDir: trimmedStorage) { cfg in
                cfg.folderUri = trimmedUri
                cfg.folderName = cleanName
                cfg.selectedFolderNumber = selectedFolderNumber
                cfg.state = cfg.state.recordingChosen(at: now)
            }
        } catch {
            return .failure(code: "backup_config_error", message: AndroidWording.backupProblem(.notSaved))
        }

        let hasData = probeHasRingData(dbPath: dbPath, liveController: liveController)
        if case .failure(let problem) = checkResult {
            return .success(BackupFolderCheckPayload(
                accepted: true,
                folderName: cleanName,
                problemCode: problemCode(problem),
                problemMessage: problemText(problem, folderInUse: true),
                readyForBackup: false,
                hasRingData: hasData
            ))
        }
        return .success(BackupFolderCheckPayload(
            accepted: true,
            folderName: cleanName,
            problemCode: nil,
            problemMessage: nil,
            readyForBackup: true,
            hasRingData: hasData
        ))
    }

    /// Forgets the chosen folder while keeping `owner` and `written` history intact and leaving all
    /// backup files in the folder untouched.
    public static func stopBackups(storageDir: String) -> EngineEnvelope<BackupStopPayload> {
        guard !storageDir.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Storage path contains an embedded NUL byte.")
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage path is empty.")
        }
        guard (try? DataGate.shared.check()) != nil else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        guard tryAcquireBusy() else {
            return .success(BackupStopPayload(stopped: false, message: AndroidWording.backupProblem(.busy)))
        }
        defer { releaseBusy() }
        let cfgState = AndroidBackupStore.readState(storageDir: trimmedStorage)
        if let msg = cfgState.problemMessage {
            return .success(BackupStopPayload(stopped: false, message: msg))
        }
        do {
            try AndroidBackupStore.update(storageDir: trimmedStorage) { cfg in
                cfg.folderUri = nil
                cfg.folderName = nil
                cfg.selectedFolderNumber = nil
            }
            return .success(BackupStopPayload(stopped: true, message: nil))
        } catch let cfgErr as AndroidBackupConfigError {
            let msg = (cfgErr == .newerVersion)
                ? AndroidWording.backupConfigNewerVersion
                : AndroidWording.backupConfigUnreadable
            return .success(BackupStopPayload(stopped: false, message: msg))
        } catch {
            return .failure(code: "backup_config_error", message: AndroidWording.backupProblem(.notSaved))
        }
    }

    /// Starts backup settings again after `raavu-backups.json` became damaged or unreadable,
    /// moving the old file aside and leaving copies in any folder untouched (Round 1 Point 7).
    /// Refuses files written by a newer version of Raavu.
    public static func resetDamagedConfig(storageDir: String) -> EngineEnvelope<BackupStopPayload> {
        guard !storageDir.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Storage path contains an embedded NUL byte.")
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage path is empty.")
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        guard tryAcquireBusy() else {
            return .success(BackupStopPayload(stopped: false, message: AndroidWording.backupProblem(.busy)))
        }
        defer { releaseBusy() }
        do {
            _ = try AndroidBackupStore.resetDamagedConfig(storageDir: trimmedStorage)
            return .success(BackupStopPayload(stopped: true, message: nil))
        } catch AndroidBackupConfigError.newerVersion {
            return .failure(code: "config_newer_version", message: AndroidWording.backupConfigNewerVersion)
        } catch {
            return .failure(code: "backup_config_reset_failed", message: AndroidWording.backupResetConfigFailed)
        }
    }

    /// Saves one password-locked (key kind 2) backup into the chosen folder, using shared
    /// `PhoneBackupSave.check`, `RingDatabase.writeBackup`, `BackupLock.lock(..., kind: .password)`,
    /// and `PhoneBackupSave.save` (with D3 read-back size & SHA-256 verification and D5 temp cleanup).
    public static func runBackup(
        storageDir: String,
        dbPath: String,
        expectedFolderUri: String? = nil,
        timeZoneID: String,
        use24HourClock: Bool,
        localeID: String,
        keyBytes: Data,
        saltBytes: Data,
        rounds: UInt32,
        now: Date = Date(),
        folderAccess: any PhoneBackupFolderAccess,
        sealer: any BackupSealer,
        liveController: AndroidSyncController? = nil,
        writeLockedFile: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) },
        beforeFolderWrite: (() -> Void)? = nil,
        afterFolderSaveBeforeRecordUpdate: (() -> Void)? = nil
    ) -> EngineEnvelope<BackupRunPayload> {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        if let expectedFolderUri, expectedFolderUri.utf8.contains(0) {
            return .failure(code: "invalid_path", message: "Folder URI contains an embedded NUL byte.")
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExpectedUri = expectedFolderUri?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty, !trimmedDB.isEmpty else {
            return .failure(code: "invalid_path", message: "Storage or database path is empty.")
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return .failure(code: "invalid_timezone", message: "A valid IANA or GMT offset time zone identifier is required.")
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        let locale = AndroidWording.resolveLocale(localeID)
        let configReadState = AndroidBackupStore.readState(storageDir: trimmedStorage)
        if let code = configReadState.problemCode, let msg = configReadState.problemMessage {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: AndroidWording.backupNotYet,
                problemCode: code,
                problemMessage: msg
            ))
        }
        let initialConfig = configReadState.config ?? AndroidBackupConfig()
        let currentLastText = formatLastBackup(
            initialConfig.state.lastBackupAt,
            now: now,
            timeZone: zone,
            use24HourClock: use24HourClock,
            locale: locale
        )

        guard initialConfig.hasFolder else {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "no_folder",
                problemMessage: AndroidWording.backupProblem(.noAccess)
            ))
        }
        // Point 5: Verify the destination URI matches the currently saved folder before touching it.
        if let expected = trimmedExpectedUri, initialConfig.folderUri != expected {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "folder_changed",
                problemMessage: AndroidWording.backupFolderChanged
            ))
        }
        guard tryAcquireBusy() else {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "busy",
                problemMessage: AndroidWording.backupProblem(.busy)
            ))
        }
        defer { releaseBusy() }

        let matchingController: AndroidSyncController? = {
            guard let liveController, liveController.dbPath == trimmedDB else { return nil }
            return liveController
        }()
        if let ctrl = matchingController, ctrl.busyForDataOperations {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "busy",
                problemMessage: AndroidWording.backupProblem(.busy)
            ))
        }
        if let ctrl = matchingController, let blockedLine = ctrl.backupUnavailableLine() {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "store_unavailable",
                problemMessage: blockedLine
            ))
        }
        guard probeHasRingData(dbPath: trimmedDB, liveController: matchingController) else {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "no_data",
                problemMessage: AndroidWording.backupProblem(.noData)
            ))
        }
        guard keyBytes.count == 32,
              saltBytes.count == 16,
              rounds >= AndroidBackupStore.minCreatePasswordRounds,
              rounds <= AndroidBackupStore.maxRestorePasswordRounds else {
            recordFailure(storageDir: trimmedStorage, at: now)
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "no_key",
                problemMessage: AndroidWording.backupProblem(.noKey)
            ))
        }

        let today = (WallMinute(instant: now, timeZone: zone)
            ?? AndroidRingStore.phoneNow(at: now, timeZone: zone).wall.minute).ringDay

        // 1. Check folder BEFORE snapshotting the database.
        let checkResult = PhoneBackupSave.check(
            folderAccess,
            owner: initialConfig.owner,
            written: initialConfig.writtenCopies,
            day: today
        )
        let checkPlan: PhoneBackupPlan
        switch checkResult {
        case .success(let p):
            checkPlan = p
        case .failure(let problem):
            recordFailure(storageDir: trimmedStorage, at: now)
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: problemCode(problem),
                problemMessage: problemText(problem, folderInUse: true)
            ))
        }
        // Point 5 & Pre-Round-2 Point 1: If the folder URI matches the saved choice and the marker
        // is missing (for example, the person emptied the folder in their file manager), save as
        // into a fresh folder with a new marker and a new folder number. Only refuse when a marker
        // WITH another folder number is present, and tell the person to choose the folder again.
        if let expectedFolderNumber = initialConfig.selectedFolderNumber,
           !expectedFolderNumber.isEmpty,
           checkPlan.markerToWrite == nil,
           checkPlan.folder != expectedFolderNumber {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "folder_changed",
                problemMessage: AndroidWording.backupFolderNumberMismatch
            ))
        }

        // 2. Clean leftover backup temp folders, create a private temp directory removed in defer (D5).
        _ = DeleteAllData.emptyTemporary(
            FileManager.default.temporaryDirectory,
            isOurs: { $0.hasPrefix(AndroidBackupTempCopies.backupPrefix) }
        )
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(AndroidBackupTempCopies.backupPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch {
            recordFailure(storageDir: trimmedStorage, at: now)
            let noSpace = isNoSpaceError(error)
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: noSpace ? "no_space_phone" : "not_saved",
                problemMessage: noSpace ? AndroidWording.backupNoSpaceOnPhone : AndroidWording.backupProblem(.notSaved)
            ))
        }
        defer { try? FileManager.default.removeItem(at: workDir) }

        // 2a. Extra-round Point 1: When today's file exists at the start of a backup, keep its
        //     size and SHA-256 as read from the file itself. Path-based IDs stay identical when
        //     another file replaces today's file in place, so right before any set-aside rename
        //     we compare against these bytes and leave a changed file untouched.
        var initialTodaySize: Int64? = nil
        var initialTodayDigest: String? = nil
        if checkPlan.replacesOwnCopy {
            do {
                let dg = try folderAccess.digest(of: checkPlan.name.fileName)
                guard !dg.isEmpty else {
                    throw AndroidBackupFolderError.failed("digest_empty")
                }
                let sz: Int64
                do {
                    sz = try folderAccess.size(of: checkPlan.name.fileName)
                } catch {
                    if isNoSpaceError(error) { throw error }
                    guard let readable = folderAccess as? AndroidVerifiedReplaceFolderAccess else {
                        throw error
                    }
                    let probeURL = workDir.appendingPathComponent("initial-today-\(UUID().uuidString).bin", isDirectory: false)
                    defer { try? FileManager.default.removeItem(at: probeURL) }
                    try readable.copyToLocalFile(
                        checkPlan.name.fileName,
                        toPath: probeURL.path,
                        maxBytes: AndroidBackupStore.maxLockedBackupBytes
                    )
                    var st = stat()
                    guard stat(probeURL.path, &st) == 0,
                          (st.st_mode & S_IFMT) == S_IFREG,
                          (try? PhoneBackupSave.fileDigest(at: probeURL)) == dg else {
                        throw error
                    }
                    sz = Int64(st.st_size)
                }
                guard sz >= 0 else {
                    throw AndroidBackupFolderError.failed("size_invalid")
                }
                initialTodaySize = sz
                initialTodayDigest = dg
            } catch {
                recordFailure(storageDir: trimmedStorage, at: now)
                let noSpace = isNoSpaceError(error)
                return .success(BackupRunPayload(
                    saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                    lastBackupText: currentLastText,
                    problemCode: noSpace ? "no_space_folder" : "not_saved",
                    problemMessage: noSpace ? AndroidWording.backupNoSpaceInFolder : AndroidWording.backupProblem(.notSaved)
                ))
            }
        }

        let plainPath = workDir.appendingPathComponent(PhoneBackupName(day: today).fileName, isDirectory: false).path
        let copy: PhoneBackupCopy
        do {
            if let ctrl = matchingController {
                copy = try ctrl.writeBackupSync(toPath: plainPath)
            } else {
                copy = try EngineBridge.dbLock.withLock {
                    try AndroidDataGateBarrier.withAccess {
                        let db = try RingDatabase(path: trimmedDB)
                        return try db.writeBackup(toPath: plainPath)
                    }
                }
            }
        } catch AndroidRingStore.StoreError.busy, PhoneBackupError.storeBusy {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "busy",
                problemMessage: AndroidWording.backupProblem(.busy)
            ))
        } catch {
            recordFailure(storageDir: trimmedStorage, at: now)
            let noSpace = isNoSpaceError(error)
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: noSpace ? "no_space_phone" : "not_saved",
                problemMessage: noSpace ? AndroidWording.backupNoSpaceOnPhone : AndroidWording.backupProblem(.notSaved)
            ))
        }

        // 2b. Unpack the finished snapshot into a throwaway SQLite file inside workDir and verify
        //     it holds real readings (never trusting remembered phoneHasData). An empty snapshot
        //     writes nothing, leaves Last backup unchanged, and records no failure.
        let newUnpackedURL = workDir.appendingPathComponent("new-snapshot-\(UUID().uuidString).db", isDirectory: false)
        let removeNewUnpacked: () -> Void = {
            for suffix in ["", "-wal", "-shm", "-journal"] {
                try? FileManager.default.removeItem(atPath: newUnpackedURL.path + suffix)
            }
        }
        defer { removeNewUnpacked() }
        let snapshotHasReadings: Bool
        do {
            snapshotHasReadings = try unpackAndCheckSnapshotHasReadings(gzipPath: copy.path, to: newUnpackedURL)
        } catch {
            recordFailure(storageDir: trimmedStorage, at: now)
            let noSpace = isNoSpaceError(error)
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: noSpace ? "no_space_phone" : "not_saved",
                problemMessage: noSpace ? AndroidWording.backupNoSpaceOnPhone : AndroidWording.backupProblem(.notSaved)
            ))
        }
        guard snapshotHasReadings else {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "no_data",
                problemMessage: AndroidWording.backupProblem(.noData)
            ))
        }

        // 2c. Round 2 A1: If today's copy already exists in the folder, prove BEFORE loading the
        //     new locked copy into memory (so old and new locked copies NEVER coexist in RAM) that
        //     the new snapshot holds every reading and night in today's earlier copy with no night
        //     conflicts, using shared `importHistory` on the throwaway unpacked snapshot. In every
        //     other case (adds a reading/night, night conflict, different password, unreadable, or
        //     OOM), set the old copy aside instead of replacing it.
        var mustSetAsideToday = false
        var verifiedOldDigest: String? = nil
        if checkPlan.replacesOwnCopy {
            let verdict = evaluateCanReplaceTodayCopy(
                folderAccess: folderAccess,
                folderNumber: checkPlan.folder,
                today: today,
                written: initialConfig.writtenCopies,
                newUnpackedDBPath: newUnpackedURL.path,
                keyBytes: keyBytes,
                now: now,
                timeZone: zone,
                sealer: sealer,
                workDir: workDir
            )
            mustSetAsideToday = !verdict.canReplace
            verifiedOldDigest = verdict.verifiedOldDigest
        }
        // Release the throwaway unpacked SQLite file immediately before Step 3b/3c loads RAM.
        removeNewUnpacked()

        // 3a. Enforce the measured Android locked-backup memory cap BEFORE reading into RAM (Point 9).
        if copy.bytes > AndroidBackupStore.maxLockedPlainBackupBytes {
            recordFailure(storageDir: trimmedStorage, at: now)
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "too_large",
                problemMessage: AndroidWording.backupLockedTooLarge
            ))
        }

        // 3b. Read and verify the temporary snapshot on disk (disk errors are NOT key problems!).
        let plainData: Data
        do {
            let plainURL = URL(fileURLWithPath: copy.path)
            let plainDigest = try PhoneBackupSave.fileDigest(at: plainURL)
            let loaded = try Data(contentsOf: plainURL)
            guard Int64(loaded.count) == copy.bytes,
                  plainDigest == copy.sha256 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
            plainData = loaded
        } catch {
            recordFailure(storageDir: trimmedStorage, at: now)
            let noSpace = isNoSpaceError(error)
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: noSpace ? "no_space_phone" : "not_saved",
                problemMessage: noSpace ? AndroidWording.backupNoSpaceOnPhone : AndroidWording.backupProblem(.notSaved)
            ))
        }

        // 3c. Lock the verified gzip snapshot with key kind 2 (password, salt, rounds) via Android crypto.
        let trackedSealer = OomTrackingBackupSealer(sealer)
        let lockedData: Data
        do {
            lockedData = try BackupLock.lock(
                plainData,
                key: keyBytes,
                kind: .password,
                salt: saltBytes,
                rounds: rounds,
                sealer: trackedSealer
            )
        } catch {
            recordFailure(storageDir: trimmedStorage, at: now)
            if trackedSealer.sawOutOfMemory {
                return .success(BackupRunPayload(
                    saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                    lastBackupText: currentLastText,
                    problemCode: "out_of_memory",
                    problemMessage: AndroidWording.backupOutOfMemory
                ))
            }
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "no_key",
                problemMessage: AndroidWording.backupProblem(.noKey)
            ))
        }

        // 3d. Write the locked copy to temp disk and verify every byte and exact length on disk
        //     directly against `lockedData` in memory (streaming in 64 KiB chunks so no second
        //     32 MiB buffer is allocated, and never trusting a corrupted file's own digest — Point 3a).
        let lockedCopy: PhoneBackupCopy
        do {
            let lockedPath = copy.path + ".locked"
            let lockedURL = URL(fileURLWithPath: lockedPath)
            try AndroidDataGateBarrier.withAccess {
                try writeLockedFile(lockedData, lockedURL)
            }
            guard verifyFileMatchesData(at: lockedURL, expected: lockedData) else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
            let lockedDigest = try PhoneBackupSave.fileDigest(at: lockedURL)
            guard verifyFileMatchesData(at: lockedURL, expected: lockedData) else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
            // Remove the unencrypted snapshot immediately before touching the chosen folder.
            try? FileManager.default.removeItem(atPath: copy.path)
            lockedCopy = PhoneBackupCopy(
                path: lockedPath,
                bytes: Int64(lockedData.count),
                sha256: lockedDigest,
                contentSHA256: copy.contentSHA256
            )
        } catch {
            recordFailure(storageDir: trimmedStorage, at: now)
            let noSpace = isNoSpaceError(error)
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: noSpace ? "no_space_phone" : "not_saved",
                problemMessage: noSpace ? AndroidWording.backupNoSpaceOnPhone : AndroidWording.backupProblem(.notSaved)
            ))
        }

        // Point 5: Re-verify the saved folder selection right before writing into the folder.
        beforeFolderWrite?()
        let latestBeforeWriteState = AndroidBackupStore.readState(storageDir: trimmedStorage)
        guard case .loaded(let latestBeforeWrite) = latestBeforeWriteState,
              latestBeforeWrite.folderUri == initialConfig.folderUri,
              (trimmedExpectedUri == nil || latestBeforeWrite.folderUri == trimmedExpectedUri) else {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "folder_changed",
                problemMessage: AndroidWording.backupFolderChanged
            ))
        }

        // 4. Write locked copy into the chosen folder with full D3 + Round 2 A1–A4, D1 checks:
        //    - A1: Replace today's copy ONLY when Step 2c proved the exact file (`verifiedOldDigest`)
        //      is fully contained in this snapshot under the current password. Otherwise mark today's
        //      entries with a differing damage tag on the working copy list so shared `PhoneBackupSave`
        //      keeps the earlier copy visibly under a free `set-aside` name.
        //    - D1: Allow `skipIfUnchanged` ONLY when the newest copy in the folder IS today's own
        //      (so a date going back across time zones can never skip onto a later date's copy) and
        //      day, folder, password key ID, and A1 continuity all match.
        let currentKeyIdHex = BackupLock.keyID(keyBytes).map { String(format: "%02x", $0) }.joined()
        let writtenForSave: [WrittenCopy] = initialConfig.writtenCopies.map { existing in
            var copyEntry = existing
            let isVerifiedTrialEntry = !mustSetAsideToday
                && copyEntry.folder == checkPlan.folder
                && copyEntry.day == today.iso
                && verifiedOldDigest != nil
                && copyEntry.fileSHA256 == verifiedOldDigest
            // Round 4 Point D: Empty contentSHA256 on every entry except the exact folder &
            // verifiedOldDigest checked in Step 2c, so shared unchanged skip can never select
            // another folder's copy if the folder contents changed between trial and write.
            if !isVerifiedTrialEntry {
                copyEntry.contentSHA256 = ""
            }
            if copyEntry.folder == checkPlan.folder && copyEntry.day == today.iso && !isVerifiedTrialEntry {
                copyEntry.damage = "preserve-earlier-copy"
            }
            return copyEntry
        }
        let latestInFolder = initialConfig.writtenCopies
            .filter { $0.folder == checkPlan.folder }
            .max(by: { $0.day < $1.day })
        let canSkipUnchanged = latestInFolder?.day == today.iso
            && initialConfig.state.lastBackupDay == today.iso
            && initialConfig.lastBackupKeyIdHex == currentKeyIdHex
            && initialConfig.lastBackupFolderUri == initialConfig.folderUri
            && !mustSetAsideToday
            && verifiedOldDigest != nil

        var recordedTodayDigestsByFolder: [String: Set<String>] = [:]
        for existing in initialConfig.writtenCopies where existing.day == today.iso {
            if let sha = existing.fileSHA256, !sha.isEmpty {
                recordedTodayDigestsByFolder[existing.folder, default: []].insert(sha)
            }
        }
        let trackedAccess = NoSpaceTrackingFolderAccess(folderAccess)
        let setAsideNames = PhoneBackupName(day: today).setAsideNames
        trackedAccess.configureExpectedWrite(
            targetName: checkPlan.name.fileName,
            oldDigest: verifiedOldDigest,
            initialTodaySize: initialTodaySize,
            initialTodayDigest: initialTodayDigest,
            newDigest: lockedCopy.sha256,
            newBytes: lockedCopy.bytes,
            setAsideNames: setAsideNames,
            owner: initialConfig.owner,
            initialFolder: checkPlan.folder,
            recordedTodayDigestsByFolder: recordedTodayDigestsByFolder,
            workDir: workDir
        )
        let saveResult = PhoneBackupSave.save(
            lockedCopy,
            day: today,
            into: trackedAccess,
            owner: initialConfig.owner,
            written: writtenForSave,
            newFolder: UUID().uuidString,
            damage: "",
            skipIfUnchanged: canSkipUnchanged
        )
        switch saveResult {
        case .success(let saved):
            let entry = PhoneBackupState.Copy(
                folder: saved.written.folder,
                day: saved.written.day,
                bytes: saved.written.bytes,
                contentSHA256: saved.written.contentSHA256,
                fileSHA256: saved.written.fileSHA256,
                damage: saved.written.damage
            )
            afterFolderSaveBeforeRecordUpdate?()
            // Point 11b: Never swallow failure to save the ownership record in raavu-backups.json.
            let updatedConfig: AndroidBackupConfig
            do {
                var folderChangedDuringWrite = false
                updatedConfig = try AndroidBackupStore.update(storageDir: trimmedStorage) { cfg in
                    if cfg.folderUri != initialConfig.folderUri ||
                        (trimmedExpectedUri != nil && cfg.folderUri != trimmedExpectedUri) {
                        folderChangedDuringWrite = true
                        return
                    }
                    cfg.state = cfg.state.recordingSuccess(at: now, day: saved.written.day, copy: entry)
                    cfg.lastBackupKeyIdHex = currentKeyIdHex
                    cfg.lastBackupFolderUri = cfg.folderUri
                    cfg.selectedFolderNumber = saved.written.folder
                }
                if folderChangedDuringWrite {
                    return .success(BackupRunPayload(
                        saved: false,
                        skippedUnchanged: false,
                        replacedOwnCopy: saved.replacedOwnCopy,
                        setAsideName: saved.setAsideName,
                        lastBackupText: currentLastText,
                        problemCode: "folder_changed",
                        problemMessage: AndroidWording.backupFolderChanged
                    ))
                }
            } catch {
                return .success(BackupRunPayload(
                    saved: false,
                    skippedUnchanged: saved.skippedUnchanged,
                    replacedOwnCopy: saved.replacedOwnCopy,
                    setAsideName: saved.setAsideName,
                    lastBackupText: currentLastText,
                    problemCode: "record_save_failed",
                    problemMessage: saved.skippedUnchanged
                        ? AndroidWording.backupRecordSaveFailedSkipped
                        : AndroidWording.backupRecordSaveFailed
                ))
            }
            let newLastText = formatLastBackup(
                updatedConfig.state.lastBackupAt ?? now,
                now: now,
                timeZone: zone,
                use24HourClock: use24HourClock,
                locale: locale
            )
            // Round 3 Point 3: Before saying "kept", read the set-aside file once and confirm its
            // digest matches a digest recorded for today in this folder. The new copy is still saved
            // even if the moved earlier copy was damaged or unreadable.
            var noteMessage: String? = nil
            if let setAsideName = saved.setAsideName {
                let recordedDigests = recordedTodayDigestsByFolder[saved.written.folder] ?? []
                let liveSetAsideDigest = try? trackedAccess.digest(of: setAsideName)
                if let liveSetAsideDigest, recordedDigests.contains(liveSetAsideDigest) {
                    noteMessage = AndroidWording.backupSetAsideMessage(setAsideName: setAsideName)
                } else {
                    noteMessage = AndroidWording.backupSetAsideUncheckedMessage(setAsideName: setAsideName)
                }
            }
            return .success(BackupRunPayload(
                saved: true,
                skippedUnchanged: saved.skippedUnchanged,
                replacedOwnCopy: saved.replacedOwnCopy,
                setAsideName: saved.setAsideName,
                statusMessage: noteMessage,
                lastBackupText: newLastText,
                problemCode: nil,
                problemMessage: nil
            ))
        case .failure(let problem):
            trackedAccess.cleanupOwnTempFilesAfterFailure()
            recordFailure(storageDir: trimmedStorage, at: now)
            if problem == .notSaved && trackedAccess.todayChangedBeforeSetAside {
                return .success(BackupRunPayload(
                    saved: false,
                    skippedUnchanged: false,
                    replacedOwnCopy: false,
                    setAsideName: nil,
                    lastBackupText: currentLastText,
                    problemCode: "not_saved",
                    problemMessage: AndroidWording.backupFailedEarlierCopyUnchecked
                ))
            }
            if problem == .notSaved && trackedAccess.attemptedMoveOrReplaceOldCopy {
                switch trackedAccess.verifyEarlierCopyAfterFailure() {
                case .keptAt(let confirmedSetAside):
                    return .success(BackupRunPayload(
                        saved: false,
                        skippedUnchanged: false,
                        replacedOwnCopy: false,
                        setAsideName: confirmedSetAside,
                        lastBackupText: currentLastText,
                        problemCode: "not_saved",
                        problemMessage: AndroidWording.backupFailedKeptAs(confirmedSetAside)
                    ))
                case .backAtToday:
                    if trackedAccess.sawNoSpace {
                        return .success(BackupRunPayload(
                            saved: false,
                            skippedUnchanged: false,
                            replacedOwnCopy: false,
                            setAsideName: nil,
                            lastBackupText: currentLastText,
                            problemCode: "no_space_folder",
                            problemMessage: AndroidWording.backupNoSpaceInFolder
                        ))
                    }
                    return .success(BackupRunPayload(
                        saved: false,
                        skippedUnchanged: false,
                        replacedOwnCopy: false,
                        setAsideName: nil,
                        lastBackupText: currentLastText,
                        problemCode: "not_saved",
                        problemMessage: AndroidWording.backupProblem(.notSaved)
                    ))
                case .unconfirmed:
                    return .success(BackupRunPayload(
                        saved: false,
                        skippedUnchanged: false,
                        replacedOwnCopy: false,
                        setAsideName: nil,
                        lastBackupText: currentLastText,
                        problemCode: "not_saved",
                        problemMessage: AndroidWording.backupFailedEarlierCopyUnchecked
                    ))
                }
            }
            if problem == .notSaved && trackedAccess.sawNoSpace {
                return .success(BackupRunPayload(
                    saved: false,
                    skippedUnchanged: false,
                    replacedOwnCopy: false,
                    setAsideName: nil,
                    lastBackupText: currentLastText,
                    problemCode: "no_space_folder",
                    problemMessage: AndroidWording.backupNoSpaceInFolder
                ))
            }
            return .success(BackupRunPayload(
                saved: false,
                skippedUnchanged: false,
                replacedOwnCopy: false,
                setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: problemCode(problem),
                problemMessage: problemText(problem, folderInUse: true)
            ))
        }
    }

    /// Inspects a copied backup file BEFORE asking for a password, classifying:
    /// - `"password_locked"` (key kind 2 with `1 <= rounds <= 5_000_000`)
    /// - `"iphone_key_locked"` (key kind 1 — Apple Keychain key Android cannot have)
    /// - `"newer_version"` (unknown header version or unknown key kind)
    /// - `"damaged"` (starts with `"RRBK"` but truncated, or `rounds` out of range)
    /// - `"unlocked"` (does not start with `"RRBK"` — plain `.db.gz` or `.db` or non-backup file)
    public static func inspectBackupFile(atPath path: String) -> EngineEnvelope<BackupInspectionPayload> {
        guard !path.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(code: "invalid_path", message: "Backup file path is empty.")
        }
        var st = stat()
        guard stat(trimmed, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return .success(BackupInspectionPayload(
                status: "cannot_read",
                saltBase64: nil,
                rounds: nil,
                keyIdHex: nil,
                message: AndroidWording.restoreCopyFailed
            ))
        }
        let size = Int64(st.st_size)
        if size > AndroidBackupStore.maxRestoreFileBytes {
            return .success(BackupInspectionPayload(
                status: "too_large",
                saltBase64: nil,
                rounds: nil,
                keyIdHex: nil,
                message: AndroidWording.restoreTooLarge
            ))
        }
        guard let handle = FileHandle(forReadingAtPath: trimmed) else {
            return .success(BackupInspectionPayload(
                status: "cannot_read",
                saltBase64: nil,
                rounds: nil,
                keyIdHex: nil,
                message: AndroidWording.restoreCopyFailed
            ))
        }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: BackupLockHeader.size)) ?? Data()
        guard BackupLock.isLocked(prefix) else {
            return .success(BackupInspectionPayload(
                status: "unlocked",
                saltBase64: nil,
                rounds: nil,
                keyIdHex: nil,
                message: nil
            ))
        }
        do {
            let header = try BackupLockHeader.read(prefix)
            switch header.kind {
            case .appKey:
                return .success(BackupInspectionPayload(
                    status: "iphone_key_locked",
                    saltBase64: nil,
                    rounds: nil,
                    keyIdHex: nil,
                    message: AndroidWording.restoreIPhoneKeyLocked
                ))
            case .password:
                if size > AndroidBackupStore.maxLockedBackupBytes {
                    return .success(BackupInspectionPayload(
                        status: "too_large",
                        saltBase64: nil,
                        rounds: nil,
                        keyIdHex: nil,
                        message: AndroidWording.restoreLockedTooLarge
                    ))
                }
                guard header.rounds >= 1,
                      header.rounds <= AndroidBackupStore.maxRestorePasswordRounds,
                      size > Int64(BackupLockHeader.size + 12 + 16) else {
                    return .success(BackupInspectionPayload(
                        status: "damaged",
                        saltBase64: nil,
                        rounds: nil,
                        keyIdHex: nil,
                        message: AndroidWording.restoreDamaged
                    ))
                }
                let keyIdHex = header.keyID.map { String(format: "%02x", $0) }.joined()
                return .success(BackupInspectionPayload(
                    status: "password_locked",
                    saltBase64: header.salt.base64EncodedString(),
                    rounds: Int(header.rounds),
                    keyIdHex: keyIdHex,
                    message: nil
                ))
            }
        } catch BackupLockError.newerVersion {
            return .success(BackupInspectionPayload(
                status: "newer_version",
                saltBase64: nil,
                rounds: nil,
                keyIdHex: nil,
                message: AndroidWording.restoreNewerVersion
            ))
        } catch {
            return .success(BackupInspectionPayload(
                status: "damaged",
                saltBase64: nil,
                rounds: nil,
                keyIdHex: nil,
                message: AndroidWording.restoreDamaged
            ))
        }
    }

    /// Restores history from a copied backup file (password-locked or plain `.db.gz`/`.db`),
    /// add-only under `withNoDeletes` (D2, D7), never overwriting existing rows and never restoring
    /// a saved ring.
    public static func restoreBackup(
        storageDir: String,
        dbPath: String,
        sourcePath: String,
        timeZoneID: String,
        keyBytes: Data?,
        now: Date = Date(),
        sealer: (any BackupSealer)?,
        liveController: AndroidSyncController? = nil
    ) -> EngineEnvelope<RestoreResultPayload> {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0), !sourcePath.utf8.contains(0) else {
            return .failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSource = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty, !trimmedDB.isEmpty, !trimmedSource.isEmpty else {
            return .failure(code: "invalid_path", message: "Path is empty.")
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return .failure(code: "invalid_timezone", message: "A valid IANA or GMT offset time zone identifier is required.")
        }
        guard (try? DataGate.shared.check()) != nil else {
            return .failure(code: "deleting", message: AndroidWording.deleteAllWorking)
        }
        guard tryAcquireBusy() else {
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.backupProblem(.busy), lines: [], errorCode: "busy"
            ))
        }
        defer { releaseBusy() }

        let matchingController: AndroidSyncController? = {
            guard let liveController, liveController.dbPath == trimmedDB else { return nil }
            return liveController
        }()
        if let ctrl = matchingController, ctrl.busyForDataOperations {
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.backupProblem(.busy), lines: [], errorCode: "busy"
            ))
        }

        let inspected = inspectBackupFile(atPath: trimmedSource)
        guard inspected.ok, let info = inspected.data else {
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.restoreCopyFailed, lines: [], errorCode: "cannot_read"
            ))
        }
        switch info.status {
        case "iphone_key_locked":
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.restoreIPhoneKeyLocked, lines: [], errorCode: "iphone_key_locked"
            ))
        case "newer_version":
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.restoreNewerVersion, lines: [], errorCode: "newer_version"
            ))
        case "damaged":
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.restoreDamaged, lines: [], errorCode: "damaged"
            ))
        case "too_large":
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: info.message ?? AndroidWording.restoreTooLarge, lines: [], errorCode: "too_large"
            ))
        case "cannot_read":
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.restoreCopyFailed, lines: [], errorCode: "cannot_read"
            ))
        case "password_locked", "unlocked":
            break
        default:
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.restoreFailed, lines: [], errorCode: "restore_failed"
            ))
        }

        var unlockedTempDir: URL?
        defer {
            if let dir = unlockedTempDir {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        let importPath: String
        if info.status == "password_locked" {
            guard let keyBytes, keyBytes.count == 32, let sealer else {
                return .success(RestoreResultPayload(
                    restored: false, alreadyImported: false, wrongPassword: true, rowsAdded: 0,
                    title: AndroidWording.restoreWrongPassword, lines: [], errorCode: "wrong_password"
                ))
            }
            let lockedBytes: Data
            do {
                lockedBytes = try Data(contentsOf: URL(fileURLWithPath: trimmedSource))
            } catch {
                return .success(RestoreResultPayload(
                    restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                    title: AndroidWording.restoreCopyFailed, lines: [], errorCode: "cannot_read"
                ))
            }
            let trackedRestoreSealer = OomTrackingBackupSealer(sealer)
            let unlockedBytes: Data
            do {
                unlockedBytes = try BackupLock.unlock(lockedBytes, key: keyBytes, sealer: trackedRestoreSealer)
            } catch BackupLockError.wrongKey {
                return .success(RestoreResultPayload(
                    restored: false, alreadyImported: false, wrongPassword: true, rowsAdded: 0,
                    title: AndroidWording.restoreWrongPassword, lines: [], errorCode: "wrong_password"
                ))
            } catch BackupLockError.newerVersion {
                return .success(RestoreResultPayload(
                    restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                    title: AndroidWording.restoreNewerVersion, lines: [], errorCode: "newer_version"
                ))
            } catch {
                if trackedRestoreSealer.sawOutOfMemory {
                    return .success(RestoreResultPayload(
                        restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                        title: AndroidWording.restoreOutOfMemory, lines: [], errorCode: "out_of_memory"
                    ))
                }
                return .success(RestoreResultPayload(
                    restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                    title: AndroidWording.restoreDamaged, lines: [], errorCode: "damaged"
                ))
            }
            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent(AndroidBackupTempCopies.restorePrefix + UUID().uuidString, isDirectory: true)
            do {
                try AndroidDataGateBarrier.withAccess {
                    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                    unlockedTempDir = workDir
                    let isGzip = unlockedBytes.count >= 2 && unlockedBytes[0] == 0x1F && unlockedBytes[1] == 0x8B
                    let outName = isGzip ? "backup.db.gz" : "backup.db"
                    let outURL = workDir.appendingPathComponent(outName, isDirectory: false)
                    try unlockedBytes.write(to: outURL, options: .atomic)
                }
                let isGzip = unlockedBytes.count >= 2 && unlockedBytes[0] == 0x1F && unlockedBytes[1] == 0x8B
                importPath = workDir.appendingPathComponent(isGzip ? "backup.db.gz" : "backup.db", isDirectory: false).path
            } catch {
                return .success(RestoreResultPayload(
                    restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                    title: AndroidWording.restoreFailed, lines: [], errorCode: "restore_failed"
                ))
            }
        } else {
            importPath = trimmedSource
        }

        do {
            let outcome: (report: HistoryImportReport, hasReadings: Bool)
            if let ctrl = matchingController {
                outcome = try ctrl.importPhoneBackupSync(atPath: importPath, now: now, timeZone: zone)
            } else {
                outcome = try EngineBridge.dbLock.withLock {
                    try AndroidDataGateBarrier.withAccess {
                        let db = try RingDatabase(path: trimmedDB)
                        let minute = WallMinute(instant: now, timeZone: zone)
                            ?? AndroidRingStore.phoneNow(at: now, timeZone: zone).wall.minute
                        let report = try db.importHistory(
                            fromBackupAt: importPath,
                            now: minute,
                            kind: HistoryImport.phoneBackupKind
                        )
                        let hasData = (try? db.hasReadings()) ?? false
                        if hasData, let stateStore = try? AndroidStateStore(storageDir: trimmedStorage) {
                            _ = try? stateStore.update { $0.phoneHasData = true }
                        }
                        return (report, hasData)
                    }
                }
            }
            let summary = formatRestoreSummary(outcome.report)
            return .success(RestoreResultPayload(
                restored: true,
                alreadyImported: outcome.report.alreadyImported,
                wrongPassword: false,
                rowsAdded: outcome.report.rowsAdded,
                title: summary.title,
                lines: summary.lines,
                errorCode: nil
            ))
        } catch AndroidRingStore.StoreError.busy {
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.backupProblem(.busy), lines: [], errorCode: "busy"
            ))
        } catch AndroidRingStore.StoreError.newerVersion {
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: RingWording.dataFromNewerVersion, lines: [], errorCode: "newer_format"
            ))
        } catch let importErr as HistoryImportError {
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: restoreErrorText(for: importErr),
                lines: [],
                errorCode: restoreErrorCode(for: importErr)
            ))
        } catch {
            return .success(RestoreResultPayload(
                restored: false, alreadyImported: false, wrongPassword: false, rowsAdded: 0,
                title: AndroidWording.restoreFailed, lines: [], errorCode: "restore_failed"
            ))
        }
    }

    // MARK: - Helpers

    /// Streams `url` from disk in 64 KiB chunks and verifies exact byte-for-byte and length
    /// equality against `expected` in memory without allocating a duplicate whole-file buffer.
    private static func verifyFileMatchesData(at url: URL, expected: Data) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              Int64(st.st_size) == Int64(expected.count) else {
            return false
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let chunkSize = 64 * 1024
        var offset = 0
        while offset < expected.count {
            let remaining = expected.count - offset
            let want = min(chunkSize, remaining)
            guard let chunk = try? handle.read(upToCount: want), chunk.count == want else {
                return false
            }
            let expectedSlice = expected.subdata(in: offset..<(offset + want))
            if chunk != expectedSlice {
                return false
            }
            offset += want
        }
        let trailing = (try? handle.read(upToCount: 1)) ?? Data()
        return trailing.isEmpty
    }

    private static func recordFailure(storageDir: String, at now: Date) {
        _ = try? AndroidBackupStore.update(storageDir: storageDir) { cfg in
            cfg.state = cfg.state.recordingFailure(at: now)
        }
    }

    /// Unpacks the finished `.db.gz` snapshot to `extractedURL` and checks whether it contains
    /// at least one sample or sleep session.
    private static func unpackAndCheckSnapshotHasReadings(gzipPath: String, to extractedURL: URL) throws -> Bool {
        let rc = gzipPath.withCString { src in
            extractedURL.path.withCString { dst in
                raavu_gunzip_file(src, dst, AndroidBackupStore.maxRestoreFileBytes)
            }
        }
        guard rc == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
        }
        let conn = try SQLiteConnection.openReadOnly(path: extractedURL.path)
        let samplesCount = try conn.scalar("SELECT COUNT(*) FROM samples")?.int ?? 0
        let sleepCount = try conn.scalar("SELECT COUNT(*) FROM sleep_sessions")?.int ?? 0
        return (samplesCount + sleepCount) > 0
    }

    /// Round 2 A1 (+ Addition 1): Checks whether today's existing copy in `folderAccess` can safely
    /// be replaced by importing it into the throwaway unpacked copy of the new snapshot
    /// (`newUnpackedDBPath`, NEVER the live database). Replaces ONLY when:
    /// - today's copy is readable, matches a recorded `WrittenCopy` size & SHA-256, and opens with
    ///   the current `keyBytes`, AND
    /// - `RingDatabase.importHistory` adds 0 rows in ANY table (`report.rowsAdded == 0` — covering
    ///   `samples`, `sleep_sessions`, `sleep_stages`, `raw_packets`, `sync_runs`, and `battery_log`),
    ///   AND reports 0 night conflicts (`sleep_sessions.conflicts == 0`).
    /// In every other case (adds any row in any table, night conflict, different password,
    /// unreadable, or OOM), returns `canReplace: false` so today's old copy is kept visibly under
    /// a `set-aside` name.
    private static func evaluateCanReplaceTodayCopy(
        folderAccess: any PhoneBackupFolderAccess,
        folderNumber: String,
        today: RingDay,
        written: [WrittenCopy],
        newUnpackedDBPath: String,
        keyBytes: Data,
        now: Date,
        timeZone: TimeZone,
        sealer: any BackupSealer,
        workDir: URL
    ) -> (canReplace: Bool, verifiedOldDigest: String?) {
        guard let readable = folderAccess as? AndroidVerifiedReplaceFolderAccess else {
            return (false, nil)
        }
        let knownToday = written.filter {
            $0.folder == folderNumber && $0.day == today.iso && $0.fileSHA256?.isEmpty == false
        }
        guard !knownToday.isEmpty else { return (false, nil) }

        let todayFileName = PhoneBackupName(day: today).fileName
        let oldLockedURL = workDir.appendingPathComponent("old-copy-\(UUID().uuidString).locked", isDirectory: false)
        var oldPlainURL: URL? = nil
        defer {
            try? FileManager.default.removeItem(at: oldLockedURL)
            if let plain = oldPlainURL {
                try? FileManager.default.removeItem(at: plain)
            }
        }

        // 1. Copy today's existing locked file out of the folder and verify recorded size + digest.
        do {
            try readable.copyToLocalFile(
                todayFileName,
                toPath: oldLockedURL.path,
                maxBytes: AndroidBackupStore.maxLockedBackupBytes
            )
        } catch {
            return (false, nil)
        }
        var st = stat()
        guard stat(oldLockedURL.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            return (false, nil)
        }
        let oldSize = Int64(st.st_size)
        guard oldSize > 0,
              oldSize <= AndroidBackupStore.maxLockedBackupBytes,
              let oldDigest = try? PhoneBackupSave.fileDigest(at: oldLockedURL),
              knownToday.contains(where: { $0.bytes == oldSize && $0.fileSHA256 == oldDigest }) else {
            return (false, nil)
        }

        // 2. Unlock the old copy inside a narrow scope so all large `Data` buffers are freed
        //    before `importHistory` or Step 3b/3c loads the new snapshot.
        let unlockedToDisk: Bool = {
            guard let lockedBytes = try? Data(contentsOf: oldLockedURL) else { return false }
            guard BackupLock.isLocked(lockedBytes),
                  let header = try? BackupLockHeader.read(lockedBytes),
                  header.kind == .password else {
                return false
            }
            let trackedOldSealer = OomTrackingBackupSealer(sealer)
            guard let plainBytes = try? BackupLock.unlock(lockedBytes, key: keyBytes, sealer: trackedOldSealer) else {
                return false
            }
            let isGzip = plainBytes.count >= 2 && plainBytes[0] == 0x1F && plainBytes[1] == 0x8B
            let outURL = workDir.appendingPathComponent(
                isGzip ? "old-plain-\(UUID().uuidString).db.gz" : "old-plain-\(UUID().uuidString).db",
                isDirectory: false
            )
            do {
                try AndroidDataGateBarrier.withAccess {
                    try plainBytes.write(to: outURL, options: .atomic)
                }
                oldPlainURL = outURL
                return true
            } catch {
                return false
            }
        }()
        // Remove the locked old temp file right away before SQLite import opens anything.
        try? FileManager.default.removeItem(at: oldLockedURL)
        guard unlockedToDisk, let plainPath = oldPlainURL?.path else {
            return (false, nil)
        }

        // 3. Import the unlocked old copy into the THROWAWAY unpacked new snapshot (never live DB!).
        do {
            let throwawayDB = try RingDatabase(path: newUnpackedDBPath)
            // Clear any prior import ledger rows on the throwaway copy ONLY so `importHistory`
            // always inspects actual `samples` and `sleep_sessions` rows rather than short-circuiting.
            if (try? throwawayDB.connection.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='phone_imports'")?.int) == 1 {
                try? throwawayDB.connection.execute("DELETE FROM phone_imports")
            }
            let minute = WallMinute(instant: now, timeZone: timeZone)
                ?? AndroidRingStore.phoneNow(at: now, timeZone: timeZone).wall.minute
            let report = try throwawayDB.importHistory(
                fromBackupAt: plainPath,
                now: minute,
                kind: HistoryImport.phoneBackupKind
            )
            let nightsConflicts = report.tables["sleep_sessions"]?.conflicts ?? 0
            let stagesConflicts = report.tables["sleep_stages"]?.conflicts ?? 0
            let canReplace = !report.alreadyImported
                && report.rowsAdded == 0
                && nightsConflicts == 0
                && stagesConflicts == 0
            return (canReplace, canReplace ? oldDigest : nil)
        } catch {
            return (false, nil)
        }
    }

    private static func probeHasRingData(dbPath: String, liveController: AndroidSyncController?) -> Bool {
        if let liveController, liveController.dbPath == dbPath {
            return liveController.dbHasReadingsSync()
        }
        return EngineBridge.dbLock.withLock {
            (try? AndroidDataGateBarrier.withAccess {
                var st = stat()
                guard stat(dbPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
                let history = try RingHistory(path: dbPath)
                return try history.hasReadings()
            }) ?? false
        }
    }

    /// Mirrors `RingSyncModel.summary(of:from:)` (`ios/RingDiary/RingDiary/RingSyncModel.swift:1895-1910`).
    public static func formatRestoreSummary(_ report: HistoryImportReport) -> (title: String, lines: [String]) {
        if report.alreadyImported {
            return (
                HistoryImportWording.title(added: "0", alreadyImported: true, from: .phoneBackup),
                []
            )
        }
        let added = Wording.steps(report.rowsAdded) ?? "\(report.rowsAdded)"
        var lines: [String] = []
        for (table, label) in [
            ("samples", "Readings"),
            ("sleep_sessions", "Nights"),
            ("raw_packets", "Raw ring data"),
            ("sync_runs", "Syncs"),
            ("battery_log", "Battery readings"),
        ] {
            guard let c = report.tables[table], c.source > 0 else { continue }
            var line = "\(label): \(Wording.steps(c.added) ?? "0") new, \(Wording.steps(c.present) ?? "0") already here"
            if c.conflicts > 0 {
                line += ", \(Wording.steps(c.conflicts) ?? "0") kept as they are on this phone"
            }
            lines.append(line)
        }
        return (
            HistoryImportWording.title(added: added, alreadyImported: false, from: .phoneBackup),
            lines
        )
    }

    private static func restoreErrorText(for error: HistoryImportError) -> String {
        switch error {
        case .notSQLite, .notRingDatabase: return AndroidWording.restoreNotABackup
        case .damaged: return AndroidWording.restoreDamaged
        case .tooLarge: return AndroidWording.restoreTooLarge
        case .cannotRead: return AndroidWording.restoreCopyFailed
        case .sameDatabase: return AndroidWording.restoreSameDatabase
        case .newerFormat: return AndroidWording.restoreNewerVersion
        }
    }

    private static func restoreErrorCode(for error: HistoryImportError) -> String {
        switch error {
        case .notSQLite, .notRingDatabase: return "not_a_backup"
        case .damaged: return "damaged"
        case .tooLarge: return "too_large"
        case .cannotRead: return "cannot_read"
        case .sameDatabase: return "same_database"
        case .newerFormat: return "newer_version"
        }
    }
}
