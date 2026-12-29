#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import RingDiaryCore
import RingScores

/// Persisted Android app settings (`<storageDir>/raavu-settings.json`, schema 1).
/// Display-only preferences, morning settings, and setup/tour progress live here so they stay
/// strictly separate from `ring.db` and `raavu-sync-state.json` and can be safely inspected
/// synchronously on cold start (for Frame-1 Privacy mode `FLAG_SECURE`).
public struct AndroidAppSettings: Codable, Equatable, Sendable {
    public var wakeMinute: Int
    public var ownSleepNeedMinutes: Int?
    /// `"metric"`, `"imperial"`, or `nil` (follow phone region until explicitly picked).
    public var pickedUnits: String?
    /// `"ambient"` or `"plain"`.
    public var look: String
    public var compactDashboard: Bool
    public var foldCards: Bool
    public var sameOrderAllDay: Bool
    public var hideStress: Bool
    public var hideCalories: Bool
    public var privacyMode: Bool
    /// `nil` (question or done), `"ring"`, `"example"`, or `"tour"`.
    public var setupStep: String?
    /// `true` once the person has finished setup (or skipped the tour).
    public var startedWithRing: Bool
    public var tourPage: Int
    /// `nil` before the feature tour or "New in Raavu" has ever been shown; otherwise sorted IDs.
    public var seenFeatures: [String]?

    public init(
        wakeMinute: Int = AutoSyncPolicy.defaultWakeMinute,
        ownSleepNeedMinutes: Int? = nil,
        pickedUnits: String? = nil,
        look: String = AmbientLook.defaultLook.rawValue,
        compactDashboard: Bool = false,
        foldCards: Bool = true,
        sameOrderAllDay: Bool = false,
        hideStress: Bool = false,
        hideCalories: Bool = false,
        privacyMode: Bool = false,
        setupStep: String? = nil,
        startedWithRing: Bool = false,
        tourPage: Int = 0,
        seenFeatures: [String]? = nil
    ) {
        self.wakeMinute = AutoSyncPolicy.forWake(wakeMinute).wakeMinute
        self.ownSleepNeedMinutes = SleepBalance.ownNeed(ownSleepNeedMinutes)
        self.pickedUnits = pickedUnits.flatMap(UnitSystem.init(rawValue:))?.rawValue
        self.look = AmbientLook.look(stored: look).rawValue
        self.compactDashboard = compactDashboard
        self.foldCards = foldCards
        self.sameOrderAllDay = sameOrderAllDay
        self.hideStress = hideStress
        self.hideCalories = hideCalories
        self.privacyMode = privacyMode
        self.setupStep = FirstSetup.Step(stored: setupStep)?.rawValue
        self.startedWithRing = startedWithRing
        self.tourPage = AndroidFeatureTour.page(stored: tourPage)
        self.seenFeatures = seenFeatures
    }

    public static let defaults = AndroidAppSettings()

    public var resolvedUnitSystem: UnitSystem? {
        pickedUnits.flatMap(UnitSystem.init(rawValue:))
    }

    public func effectiveUnits(phoneUseImperial: Bool) -> UnitSystem {
        let phone: UnitSystem = phoneUseImperial ? .imperial : .metric
        return UnitSystem.from(raw: pickedUnits, phone: phone)
    }

    public var resolvedLook: AmbientLook.Look {
        AmbientLook.look(stored: look)
    }

    public var resolvedSetupStep: FirstSetup.Step? {
        FirstSetup.Step(stored: setupStep)
    }

    public var tourSeen: Bool {
        seenFeatures != nil
    }
}

/// Result of reading `<storageDir>/raavu-settings.json` without ever overwriting an unreadable,
/// damaged, or newer-version file.
public enum AndroidSettingsFileState: Equatable, Sendable {
    case none
    case loaded(AndroidAppSettings)
    case damaged(Data)
    case unreadable
    case newerVersion(Int)

    public var effectiveSettings: AndroidAppSettings {
        switch self {
        case .loaded(let s): return s
        case .none, .damaged, .unreadable, .newerVersion: return .defaults
        }
    }

    public var problemCode: String? {
        switch self {
        case .none, .loaded: return nil
        case .damaged: return "damaged"
        case .unreadable: return "unreadable"
        case .newerVersion: return "newer_version"
        }
    }

    public var problemMessage: String? {
        switch self {
        case .none, .loaded:
            return nil
        case .damaged:
            return "Earlier settings couldn't be read, so Raavu is using the defaults. The earlier file is kept on this phone; saving a change keeps a damaged copy beside it."
        case .unreadable:
            return "Raavu couldn't open its settings file on this phone, so defaults are shown and changes can't be saved right now. Your settings file was not changed."
        case .newerVersion:
            return "Your settings were saved by a newer version of Raavu. Defaults are shown and changes can't be saved here. Update Raavu to use your saved settings."
        }
    }

    public var canSave: Bool {
        switch self {
        case .none, .loaded, .damaged: return true
        case .unreadable, .newerVersion: return false
        }
    }
}

public enum AndroidSettingsStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidPath(String)
    case unreadableAtLoad
    case newerVersion(Int)
    case noRoomForDamagedCopy
    case ioFailed(String)

    public var description: String {
        switch self {
        case .invalidPath(let msg): return msg
        case .unreadableAtLoad: return "Settings file could not be read; refusing to overwrite."
        case .newerVersion(let v): return "Settings file uses newer schema version \(v); refusing to overwrite."
        case .noRoomForDamagedCopy: return "Could not preserve a copy of the damaged settings file."
        case .ioFailed(let msg): return msg
        }
    }
}

/// Atomic file store for `<storageDir>/raavu-settings.json`.
///
/// Safety guarantees:
/// - Never overwrites an `.unreadable` or `.newerVersion` file.
/// - Leaves a `.damaged` file untouched on read; only when the user explicitly saves a change
///   copies the damaged bytes to `raavu-settings.json.damaged` (`-2`..`-99`) before atomic write.
/// - Writes via POSIX `O_CREAT | O_EXCL` temp file + `fsync` + `rename` + directory `fsync`.
public enum AndroidSettingsStore {
    public static let fileName = "raavu-settings.json"
    public static let kind = "raavu-android-settings"
    public static let schemaVersion = 1
    public static let maxDamagedCopies = 99

    private static let ioLock = NSLock()

    private struct FileEnvelope: Codable {
        var kind: String
        var schema: Int
        var wakeMinute: Int?
        var ownSleepNeedMinutes: Int?
        var pickedUnits: String?
        var look: String?
        var compactDashboard: Bool?
        var foldCards: Bool?
        var sameOrderAllDay: Bool?
        var hideStress: Bool?
        var hideCalories: Bool?
        var privacyMode: Bool?
        var setupStep: String?
        var startedWithRing: Bool?
        var tourPage: Int?
        var seenFeatures: [String]?
    }

    private struct SchemaHeader: Decodable {
        let kind: String?
        let schema: Int?
    }

    public static func fileURL(in storageDir: String) throws -> URL {
        guard !storageDir.utf8.contains(0) else {
            throw AndroidSettingsStoreError.invalidPath("Storage directory path contains an embedded NUL byte.")
        }
        let trimmed = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AndroidSettingsStoreError.invalidPath("Storage directory path is empty.")
        }
        return URL(fileURLWithPath: trimmed, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        let suffix = number <= 1 ? ".damaged" : ".damaged-\(number)"
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
    }

    /// Reads the current settings file state without mutating disk.
    /// If `raavu-settings.json` does not yet exist and `migrateWakeMinute` is true, migrates
    /// `wakeMinute` in memory from `AndroidStateStore` so upgraded 3b users keep their wake time.
    public static func read(storageDir: String, migrateWakeMinute: Bool = true) -> AndroidSettingsFileState {
        ioLock.withLock {
            readLocked(storageDir: storageDir, migrateWakeMinute: migrateWakeMinute)
        }
    }

    private static func readLocked(storageDir: String, migrateWakeMinute: Bool) -> AndroidSettingsFileState {
        guard let url = try? fileURL(in: storageDir) else {
            return .unreadable
        }
        var st = stat()
        if lstat(url.path, &st) != 0 {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                if migrateWakeMinute,
                   let legacyStore = try? AndroidStateStore(storageDir: storageDir),
                   legacyStore.state.wakeMinute != AutoSyncPolicy.defaultWakeMinute {
                    var migrated = AndroidAppSettings.defaults
                    migrated.wakeMinute = AutoSyncPolicy.forWake(legacyStore.state.wakeMinute).wakeMinute
                    return .loaded(migrated)
                }
                return .none
            }
            return .unreadable
        }
        // Refuse non-regular files (directories, symlinks, etc.) as unreadable.
        if (st.st_mode & S_IFMT) != S_IFREG {
            return .unreadable
        }
        guard let data = try? Data(contentsOf: url) else {
            return .unreadable
        }
        guard let header = try? JSONDecoder().decode(SchemaHeader.self, from: data),
              header.kind == kind,
              let schema = header.schema else {
            return .damaged(data)
        }
        if schema > schemaVersion {
            return .newerVersion(schema)
        }
        if schema < 1 {
            return .damaged(data)
        }
        guard let env = try? JSONDecoder().decode(FileEnvelope.self, from: data) else {
            return .damaged(data)
        }
        if let rawUnits = env.pickedUnits, UnitSystem(rawValue: rawUnits) == nil {
            return .damaged(data)
        }
        if let rawLook = env.look, AmbientLook.Look(rawValue: rawLook) == nil {
            return .damaged(data)
        }
        if let rawStep = env.setupStep, FirstSetup.Step(stored: rawStep) == nil {
            return .damaged(data)
        }
        let loaded = AndroidAppSettings(
            wakeMinute: env.wakeMinute ?? AutoSyncPolicy.defaultWakeMinute,
            ownSleepNeedMinutes: env.ownSleepNeedMinutes,
            pickedUnits: env.pickedUnits,
            look: env.look ?? AmbientLook.defaultLook.rawValue,
            compactDashboard: env.compactDashboard ?? false,
            foldCards: env.foldCards ?? true,
            sameOrderAllDay: env.sameOrderAllDay ?? false,
            hideStress: env.hideStress ?? false,
            hideCalories: env.hideCalories ?? false,
            privacyMode: env.privacyMode ?? false,
            setupStep: env.setupStep,
            startedWithRing: env.startedWithRing ?? false,
            tourPage: env.tourPage ?? 0,
            seenFeatures: env.seenFeatures
        )
        return .loaded(loaded)
    }

    /// Reads, mutates, and atomically saves `raavu-settings.json`.
    /// Refuses `.unreadable` and `.newerVersion` without touching disk.
    /// For `.damaged`, preserves a `.damaged` copy beside the file before writing.
    @discardableResult
    public static func update(
        storageDir: String,
        _ mutate: (inout AndroidAppSettings) -> Void
    ) throws -> AndroidAppSettings {
        try ioLock.withLock {
            let url = try fileURL(in: storageDir)
            let existing = readLocked(storageDir: storageDir, migrateWakeMinute: true)
            switch existing {
            case .unreadable:
                throw AndroidSettingsStoreError.unreadableAtLoad
            case .newerVersion(let v):
                throw AndroidSettingsStoreError.newerVersion(v)
            case .damaged(let oldBytes):
                var next = AndroidAppSettings.defaults
                mutate(&next)
                let normalized = normalize(next)
                try keepDamagedCopy(oldBytes, of: url)
                try writeAtomic(normalized, to: url)
                return normalized
            case .none, .loaded:
                var next = existing.effectiveSettings
                mutate(&next)
                let normalized = normalize(next)
                try writeAtomic(normalized, to: url)
                return normalized
            }
        }
    }

    private static func normalize(_ s: AndroidAppSettings) -> AndroidAppSettings {
        AndroidAppSettings(
            wakeMinute: s.wakeMinute,
            ownSleepNeedMinutes: s.ownSleepNeedMinutes,
            pickedUnits: s.pickedUnits,
            look: s.look,
            compactDashboard: s.compactDashboard,
            foldCards: s.foldCards,
            sameOrderAllDay: s.sameOrderAllDay,
            hideStress: s.hideStress,
            hideCalories: s.hideCalories,
            privacyMode: s.privacyMode,
            setupStep: s.setupStep,
            startedWithRing: s.startedWithRing,
            tourPage: s.tourPage,
            seenFeatures: s.seenFeatures
        )
    }

    private static func keepDamagedCopy(_ bytes: Data, of url: URL) throws {
        for number in 1...maxDamagedCopies {
            let copy = damagedCopyURL(for: url, number: number)
            if let existing = try? Data(contentsOf: copy) {
                if existing == bytes { return }
                continue
            }
            if FileManager.default.fileExists(atPath: copy.path) { continue }
            try writeRawAtomic(bytes, to: copy)
            return
        }
        throw AndroidSettingsStoreError.noRoomForDamagedCopy
    }

    private static func writeAtomic(_ settings: AndroidAppSettings, to url: URL) throws {
        let env = FileEnvelope(
            kind: kind,
            schema: schemaVersion,
            wakeMinute: settings.wakeMinute,
            ownSleepNeedMinutes: settings.ownSleepNeedMinutes,
            pickedUnits: settings.pickedUnits,
            look: settings.look,
            compactDashboard: settings.compactDashboard,
            foldCards: settings.foldCards,
            sameOrderAllDay: settings.sameOrderAllDay,
            hideStress: settings.hideStress,
            hideCalories: settings.hideCalories,
            privacyMode: settings.privacyMode,
            setupStep: settings.setupStep,
            startedWithRing: settings.startedWithRing,
            tourPage: settings.tourPage,
            seenFeatures: settings.seenFeatures
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(env)
        try writeRawAtomic(data, to: url)
    }

    private static func writeRawAtomic(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmpURL = dir.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw AndroidSettingsStoreError.ioFailed("open failed (errno \(errno))")
        }
        var closed = false
        defer {
            if !closed { close(fd) }
        }
        var totalWritten = 0
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while totalWritten < data.count {
                let n = write(fd, base.advanced(by: totalWritten), data.count - totalWritten)
                if n < 0 {
                    if errno == EINTR { continue }
                    let err = errno
                    _ = unlink(tmpURL.path)
                    throw AndroidSettingsStoreError.ioFailed("write failed (errno \(err))")
                }
                totalWritten += n
            }
        }
        if fsync(fd) != 0 {
            let err = errno
            _ = unlink(tmpURL.path)
            throw AndroidSettingsStoreError.ioFailed("fsync failed (errno \(err))")
        }
        if close(fd) != 0 {
            let err = errno
            closed = true
            _ = unlink(tmpURL.path)
            throw AndroidSettingsStoreError.ioFailed("close failed (errno \(err))")
        }
        closed = true
        if rename(tmpURL.path, url.path) != 0 {
            let err = errno
            _ = unlink(tmpURL.path)
            throw AndroidSettingsStoreError.ioFailed("rename failed (errno \(err))")
        }
        let dirFD = open(dir.path, O_RDONLY)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            close(dirFD)
        }
    }
}
