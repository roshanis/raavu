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
    /// Number of readings (`samples + sleep_sessions`) in each written copy, keyed by
    /// `"\(folder)|\(day)|\(fileSHA256)"`. Used so a smaller snapshot (or an earlier copy whose
    /// reading count isn't known) never replaces today's copy and instead sets it aside.
    public var writtenReadingCounts: [String: Int]?

    public init(
        kind: String = AndroidBackupConfig.kindValue,
        schema: Int = AndroidBackupConfig.currentSchema,
        owner: String = UUID().uuidString,
        folderUri: String? = nil,
        folderName: String? = nil,
        state: PhoneBackupState = PhoneBackupState(),
        lastBackupKeyIdHex: String? = nil,
        lastBackupFolderUri: String? = nil,
        selectedFolderNumber: String? = nil,
        writtenReadingCounts: [String: Int]? = nil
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
        self.writtenReadingCounts = writtenReadingCounts
    }

    public static func readingCountKey(folder: String, day: String, fileSHA256: String) -> String {
        "\(folder)|\(day)|\(fileSHA256)"
    }

    public func readingCount(for copy: WrittenCopy) -> Int? {
        guard let sha = copy.fileSHA256, !sha.isEmpty else { return nil }
        return writtenReadingCounts?[Self.readingCountKey(folder: copy.folder, day: copy.day, fileSHA256: sha)]
    }

    public mutating func recordReadingCount(_ count: Int, for copy: PhoneBackupState.Copy) {
        guard let sha = copy.fileSHA256, !sha.isEmpty else { return }
        var counts = writtenReadingCounts ?? [:]
        counts[Self.readingCountKey(folder: copy.folder, day: copy.day, fileSHA256: sha)] = count
        // Keep only entries still referenced by `state.written` so the map never grows unbounded.
        let validKeys = Set(state.written.compactMap { entry -> String? in
            guard let s = entry.fileSHA256, !s.isEmpty else { return nil }
            return Self.readingCountKey(folder: entry.folder, day: entry.day, fileSHA256: s)
        })
        if !validKeys.isEmpty {
            counts = counts.filter { validKeys.contains($0.key) }
        }
        writtenReadingCounts = counts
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

/// Optional extension for Android folder bridges (`JNIBackupFolderAccess` and tests) so
/// `replace` also receives the verified digest and byte count of the new copy and refuses to
/// delete the staged old copy until the final file under today's name matches both (Point 3).
public protocol AndroidVerifiedReplaceFolderAccess: PhoneBackupFolderAccess {
    func setExpectedNewCopy(digest: String, bytes: Int64)
}

private final class NoSpaceTrackingFolderAccess: AndroidVerifiedReplaceFolderAccess {
    private let base: any PhoneBackupFolderAccess
    private let lock = NSLock()
    private var _sawNoSpace = false

    var sawNoSpace: Bool { lock.withLock { _sawNoSpace } }

    init(_ base: any PhoneBackupFolderAccess) {
        self.base = base
    }

    func setExpectedNewCopy(digest: String, bytes: Int64) {
        (base as? AndroidVerifiedReplaceFolderAccess)?.setExpectedNewCopy(digest: digest, bytes: bytes)
    }

    private func recordIfNoSpace(_ error: Error) {
        if isNoSpaceError(error) {
            lock.withLock { _sawNoSpace = true }
        }
    }

    func list() throws -> [ListedBackup] {
        do { return try base.list() } catch { recordIfNoSpace(error); throw error }
    }
    func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { base.readMarker(listed: listed) }
    func create(_ name: String, contents: Data) throws {
        do { try base.create(name, contents: contents) } catch { recordIfNoSpace(error); throw error }
    }
    func copy(localFile path: String, to name: String) throws {
        do { try base.copy(localFile: path, to: name) } catch { recordIfNoSpace(error); throw error }
    }
    func rename(_ from: String, to: String) throws {
        do { try base.rename(from, to: to) } catch { recordIfNoSpace(error); throw error }
    }
    func replace(_ name: String, with from: String, expecting digest: String) throws {
        do { try base.replace(name, with: from, expecting: digest) } catch { recordIfNoSpace(error); throw error }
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
        recoverInterruptedReplace(
            folderAccess: folderAccess,
            owner: config.owner,
            written: config.writtenCopies
        )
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
        // Point 3c: If an earlier replace was interrupted by an app stop/crash while today's (or an
        // earlier day's) proven copy was staged under a hidden `.replacing-N.tmp` name, rescue it
        // back to its visible name BEFORE checking whether the DB is empty or starting a new backup.
        recoverInterruptedReplace(
            folderAccess: folderAccess,
            owner: initialConfig.owner,
            written: initialConfig.writtenCopies
        )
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

        // 2b. Judge the finished snapshot itself (never trust remembered phoneHasData):
        //     count actual readings (`samples + sleep_sessions`) inside the verified `.db.gz`
        //     snapshot. An empty snapshot writes nothing, keeps Last backup unchanged, and never
        //     records a failure.
        let snapshotReadingCount: Int
        do {
            snapshotReadingCount = try inspectSnapshotReadingCount(gzipPath: copy.path, workDir: workDir)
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
        guard snapshotReadingCount > 0 else {
            return .success(BackupRunPayload(
                saved: false, skippedUnchanged: false, replacedOwnCopy: false, setAsideName: nil,
                lastBackupText: currentLastText,
                problemCode: "no_data",
                problemMessage: AndroidWording.backupProblem(.noData)
            ))
        }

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

        // 4. Write locked copy into the chosen folder with full D3 read-back verification.
        //    - Point 1: Only allow `skipIfUnchanged` when the day, folder, and password key ID
        //      match AND today's copy has a known reading count that isn't larger than this snapshot.
        //    - Point 2 (8200171535): If today's copy has more readings than this snapshot, or its
        //      reading count isn't known, mark it with a differing damage tag on the working copy
        //      list so shared `PhoneBackupSave.save` sets the old copy aside under a free restorable
        //      name instead of replacing it.
        let currentKeyIdHex = BackupLock.keyID(keyBytes).map { String(format: "%02x", $0) }.joined()
        let todayKnownCopies = initialConfig.writtenCopies.filter {
            $0.folder == checkPlan.folder && $0.day == today.iso
        }
        var anyTodayNeedsSetAside = false
        let writtenForSave: [WrittenCopy] = initialConfig.writtenCopies.map { existing in
            var copyEntry = existing
            if copyEntry.folder == checkPlan.folder && copyEntry.day == today.iso {
                let recordedCount = initialConfig.readingCount(for: copyEntry)
                if recordedCount == nil || snapshotReadingCount < recordedCount! {
                    copyEntry.damage = "preserve-fewer-readings"
                    anyTodayNeedsSetAside = true
                }
            }
            return copyEntry
        }
        let canSkipUnchanged = initialConfig.state.lastBackupDay == today.iso
            && initialConfig.lastBackupKeyIdHex == currentKeyIdHex
            && initialConfig.lastBackupFolderUri == initialConfig.folderUri
            && !todayKnownCopies.isEmpty
            && !anyTodayNeedsSetAside

        let trackedAccess = NoSpaceTrackingFolderAccess(folderAccess)
        trackedAccess.setExpectedNewCopy(digest: lockedCopy.sha256, bytes: lockedCopy.bytes)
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
                    cfg.recordReadingCount(snapshotReadingCount, for: entry)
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
                    skippedUnchanged: false,
                    replacedOwnCopy: saved.replacedOwnCopy,
                    setAsideName: saved.setAsideName,
                    lastBackupText: currentLastText,
                    problemCode: "record_save_failed",
                    problemMessage: AndroidWording.backupRecordSaveFailed
                ))
            }
            let newLastText = formatLastBackup(
                updatedConfig.state.lastBackupAt ?? now,
                now: now,
                timeZone: zone,
                use24HourClock: use24HourClock,
                locale: locale
            )
            let noteMessage = saved.setAsideName.map { AndroidWording.backupSetAsideMessage(setAsideName: $0) }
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
            recordFailure(storageDir: trimmedStorage, at: now)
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

    /// Parses a hidden staging filename created by `SafBackupFolderBridge.replace` /
    /// `LocalDirBackupFolderBridge.replace`: `".<backupName>.replacing-<n>.tmp"`.
    static func baseBackupNameFromHiddenReplaceStaging(_ hiddenName: String) -> PhoneBackupName? {
        guard hiddenName.hasPrefix("."), hiddenName.hasSuffix(".tmp") else { return nil }
        let inner = String(hiddenName.dropFirst().dropLast(4))
        guard let markerRange = inner.range(of: ".replacing-", options: .backwards) else { return nil }
        let suffixDigits = inner[markerRange.upperBound...]
        guard !suffixDigits.isEmpty, suffixDigits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        let baseName = String(inner[..<markerRange.lowerBound])
        return PhoneBackupName(baseName)
    }

    /// Rescues any proven copy of this install that was left under a hidden `.replacing-N.tmp`
    /// name after an app stop/crash during replacement (Point 3c). Operates only after verifying
    /// the folder marker belongs to this install, and never deletes any file.
    private static func recoverInterruptedReplace(
        folderAccess: any PhoneBackupFolderAccess,
        owner: String,
        written: [WrittenCopy]
    ) {
        guard !owner.isEmpty, !written.isEmpty,
              let listing = try? folderAccess.list() else { return }
        let names = listing.map(\.name)
        let marker = folderAccess.readMarker(listed: names)
        guard case .ready(writeMarker: false, let folderNumber) = PhoneBackupFolder.verdict(
            names: names,
            marker: marker,
            owner: owner
        ), let folderNumber, !folderNumber.isEmpty else {
            return
        }

        var listedNames = Set(names)
        for entry in listing {
            guard let parsed = baseBackupNameFromHiddenReplaceStaging(entry.name),
                  let stagedBytes = entry.bytes else { continue }
            let matchingKnown = written.filter {
                $0.folder == folderNumber
                    && $0.day == parsed.day.iso
                    && $0.bytes == stagedBytes
                    && $0.fileSHA256?.isEmpty == false
            }
            guard !matchingKnown.isEmpty,
                  let stagedDigest = try? folderAccess.digest(of: entry.name),
                  matchingKnown.contains(where: { $0.fileSHA256 == stagedDigest }) else {
                continue
            }

            let visibleName = parsed.fileName
            if !listedNames.contains(visibleName) && !listedNames.contains(parsed.placeholderName) {
                if (try? folderAccess.rename(entry.name, to: visibleName)) != nil {
                    listedNames.remove(entry.name)
                    listedNames.insert(visibleName)
                }
            } else if let visibleEntry = listing.first(where: { $0.name == visibleName }) {
                // If both the visible file AND our proven hidden staged copy exist, check whether
                // the visible file is already a proven copy of ours. If not, move the unproven
                // visible file to a free set-aside name (never deleting it!) and restore our proven
                // copy to the visible name.
                let visibleMatchesWritten: Bool = {
                    guard let vBytes = visibleEntry.bytes else { return false }
                    let vKnown = written.filter {
                        $0.folder == folderNumber && $0.day == parsed.day.iso && $0.bytes == vBytes && $0.fileSHA256?.isEmpty == false
                    }
                    guard !vKnown.isEmpty, let vDigest = try? folderAccess.digest(of: visibleName) else { return false }
                    return vKnown.contains(where: { $0.fileSHA256 == vDigest })
                }()
                if !visibleMatchesWritten,
                   let freeSetAside = parsed.setAsideNames.first(where: {
                       !listedNames.contains($0) && !listedNames.contains("." + $0 + ".icloud")
                   }) {
                    if (try? folderAccess.rename(visibleName, to: freeSetAside)) != nil {
                        listedNames.insert(freeSetAside)
                        listedNames.remove(visibleName)
                        if (try? folderAccess.rename(entry.name, to: visibleName)) != nil {
                            listedNames.remove(entry.name)
                            listedNames.insert(visibleName)
                        }
                    }
                }
            }
        }
    }

    private static func recordFailure(storageDir: String, at now: Date) {
        _ = try? AndroidBackupStore.update(storageDir: storageDir) { cfg in
            cfg.state = cfg.state.recordingFailure(at: now)
        }
    }

    private static func inspectSnapshotReadingCount(gzipPath: String, workDir: URL) throws -> Int {
        let extractedURL = workDir.appendingPathComponent("inspect-snapshot-\(UUID().uuidString).db", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: extractedURL) }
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
        return samplesCount + sleepCount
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
