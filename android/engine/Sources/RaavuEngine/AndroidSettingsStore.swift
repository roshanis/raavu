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
///
/// Privacy fail-closed guarantee (Promise P2):
/// - When the file does not exist (`.none`), `privacyMode` is `false`.
/// - When the file exists, if `privacyMode` can be read as a JSON boolean (`true` or `false`),
///   that exact value is used. If it cannot be read (malformed JSON, unreadable file, non-regular
///   entry, wrong type, or absent in a wrong-kind/newer-version file), `privacyMode` stays `true`
///   so readings never silently uncover themselves.
/// - One bad field in a schema-1 file (e.g. `"look":"oops"`) keeps all other valid fields intact
///   in `recovered` rather than resetting them to defaults.
public enum AndroidSettingsFileState: Equatable, Sendable {
    case none
    case loaded(AndroidAppSettings)
    case damaged(Data, recovered: AndroidAppSettings, privacyKnown: Bool, canRecoverFields: Bool)
    case unreadable
    case newerVersion(Int, privacyMode: Bool, privacyKnown: Bool)

    public var effectiveSettings: AndroidAppSettings {
        switch self {
        case .none:
            return .defaults
        case .loaded(let s):
            return s
        case .damaged(_, let recovered, _, _):
            return recovered
        case .unreadable:
            var safe = AndroidAppSettings.defaults
            safe.privacyMode = true
            return safe
        case .newerVersion(_, let privacy, _):
            var safe = AndroidAppSettings.defaults
            safe.privacyMode = privacy
            return safe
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
        case .damaged(_, _, let privacyKnown, let canRecoverFields):
            if canRecoverFields && privacyKnown {
                return "Some earlier settings couldn't be read, so Raavu kept the rest and used defaults for what was damaged. Your earlier file is still on this phone; saving a change or starting with fresh settings keeps a copy beside the new one."
            }
            if canRecoverFields {
                return "Some earlier settings couldn't be read, so Raavu is keeping your readings hidden to be safe. Your earlier file is still on this phone; saving a change or starting with fresh settings keeps a copy beside the new one."
            }
            return "Earlier settings couldn't be read, so changes can't be saved until you reset them. Your earlier file is still on this phone. Start with fresh settings to keep a copy of the earlier file beside the new one."
        case .unreadable:
            return "Raavu couldn't open its settings file on this phone, so changes can't be saved right now and your readings stay hidden to be safe. Your settings file was not changed. You can start with fresh settings while keeping the old file beside the new one."
        case .newerVersion:
            return "Your settings were saved by a newer version of Raavu, so changes can't be saved here. Update Raavu to use your saved settings, or start with fresh settings while keeping the old file beside the new one."
        }
    }

    public var canSave: Bool {
        switch self {
        case .none, .loaded: return true
        case .damaged(_, _, _, let canRecoverFields): return canRecoverFields
        case .unreadable, .newerVersion: return false
        }
    }

    /// Cover shown on Today and Trends when Privacy mode is active, explaining why the cover is up
    /// when it was triggered or accompanied by an untrusted settings file.
    public func privacyCoverPayload() -> PrivacyCoverPayload {
        let base = PrivacyCover()
        switch self {
        case .none, .loaded:
            return PrivacyCoverPayload(title: base.title, detail: base.detail, symbol: base.symbol)
        case .damaged(_, _, let privacyKnown, let canRecoverFields):
            let detail: String
            if privacyKnown && canRecoverFields {
                detail = "Privacy mode is on, and part of your settings file couldn't be read. Open Ring tab > Settings to turn it off or start with fresh settings."
            } else {
                detail = "Your settings file couldn't be read, so Raavu is keeping your readings hidden to be safe. Open Ring tab > Settings to start with fresh settings."
            }
            return PrivacyCoverPayload(title: base.title, detail: detail, symbol: base.symbol)
        case .unreadable:
            return PrivacyCoverPayload(
                title: base.title,
                detail: "Raavu couldn't open its settings file on this phone, so your readings stay hidden to be safe. Open Ring tab > Settings to start with fresh settings.",
                symbol: base.symbol
            )
        case .newerVersion(_, _, let privacyKnown):
            let detail = privacyKnown
                ? "Privacy mode is on in settings saved by a newer version of Raavu. Update Raavu, or open Ring tab > Settings to start with fresh settings."
                : "Your settings were saved by a newer version of Raavu, so Raavu is keeping your readings hidden to be safe. Update Raavu, or open Ring tab > Settings to start with fresh settings."
            return PrivacyCoverPayload(title: base.title, detail: detail, symbol: base.symbol)
        }
    }
}

public enum AndroidSettingsStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidPath(String)
    case unreadableAtLoad
    case newerVersion(Int)
    case damagedRequiresReset
    case noRoomForDamagedCopy
    case cannotMoveOldFile(String)
    case ioFailed(String)

    public var description: String {
        switch self {
        case .invalidPath(let msg): return msg
        case .unreadableAtLoad: return "Raavu couldn't open its settings file, so that change wasn't saved."
        case .newerVersion(let v): return "Your settings were saved by a newer version of Raavu (version \(v)), so that change wasn't saved."
        case .damagedRequiresReset: return "Earlier settings couldn't be read, so that change wasn't saved. Start with fresh settings first."
        case .noRoomForDamagedCopy: return "Raavu couldn't keep a copy of the earlier settings file, so nothing was changed."
        case .cannotMoveOldFile(let msg): return msg
        case .ioFailed(let msg): return msg
        }
    }
}

/// Atomic file store for `<storageDir>/raavu-settings.json`.
///
/// Safety guarantees:
/// - Never overwrites an `.unreadable` or `.newerVersion` file on normal `update`.
/// - Leaves a `.damaged` file untouched on read; on explicit `update`, preserves valid fields from
///   `recovered` and copies the damaged bytes to `raavu-settings.json.damaged` (`-2`..`-99`) before
///   atomic write.
/// - `resetPreservingOld` works for all three trouble states (`.damaged`, `.unreadable`,
///   `.newerVersion`) by moving the old entry aside via POSIX `rename` before writing fresh defaults.
/// - Writes via POSIX `O_CREAT | O_EXCL` temp file + `fsync` + `rename` + directory `fsync`.
public enum AndroidSettingsStore {
    public static let fileName = "raavu-settings.json"
    public static let kind = "raavu-android-settings"
    public static let schemaVersion = 1
    public static let maxBackupCopies = 99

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

    /// Strict portable JSON AST decoded via `JSONDecoder` so booleans and integers are never
    /// conflated across Darwin, Linux, and Android.
    private enum JSONValue: Decodable {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
        case array([JSONValue])
        case object([String: JSONValue])
        case null

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null; return }
            if let b = try? c.decode(Bool.self) { self = .bool(b); return }
            if let i = try? c.decode(Int.self) { self = .int(i); return }
            if let d = try? c.decode(Double.self) { self = .double(d); return }
            if let s = try? c.decode(String.self) { self = .string(s); return }
            if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
            if let o = try? c.decode([String: JSONValue].self) { self = .object(o); return }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
        }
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
        backupCopyURL(for: url, suffixBase: ".damaged", number: number)
    }

    public static func previousCopyURL(for url: URL, number: Int = 1) -> URL {
        backupCopyURL(for: url, suffixBase: ".previous", number: number)
    }

    private static func backupCopyURL(for url: URL, suffixBase: String, number: Int) -> URL {
        let suffix = number <= 1 ? suffixBase : "\(suffixBase)-\(number)"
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
        // Refuse non-regular files (directories, symlinks, FIFOs, etc.) as unreadable -> fail-closed privacyMode=true.
        if (st.st_mode & S_IFMT) != S_IFREG {
            return .unreadable
        }
        guard let data = try? Data(contentsOf: url) else {
            return .unreadable
        }

        // Parse top-level JSON permissively so one bad field never drops valid fields or privacyMode.
        guard let rootValue = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let dict) = rootValue else {
            var safe = AndroidAppSettings.defaults
            safe.privacyMode = true
            return .damaged(data, recovered: safe, privacyKnown: false, canRecoverFields: false)
        }

        // Read explicit boolean `privacyMode` if present (same rule as Kotlin EarlyPrivacyModeReader).
        let explicitPrivacy: Bool?
        let privacyBadType: Bool
        if let rawPrivacy = dict["privacyMode"] {
            if case .bool(let b) = rawPrivacy {
                explicitPrivacy = b
                privacyBadType = false
            } else {
                explicitPrivacy = nil
                privacyBadType = true
            }
        } else {
            explicitPrivacy = nil
            privacyBadType = false
        }

        let validKind: Bool
        if case .string(let k)? = dict["kind"], k == kind {
            validKind = true
        } else {
            validKind = false
        }
        let parsedSchema: Int?
        if case .int(let s)? = dict["schema"] {
            parsedSchema = s
        } else {
            parsedSchema = nil
        }

        if validKind, let schema = parsedSchema, schema > schemaVersion {
            let privacyVal = explicitPrivacy ?? true
            return .newerVersion(schema, privacyMode: privacyVal, privacyKnown: explicitPrivacy != nil)
        }

        guard validKind, let schema = parsedSchema, schema == schemaVersion else {
            var safe = AndroidAppSettings.defaults
            safe.privacyMode = explicitPrivacy ?? true
            return .damaged(data, recovered: safe, privacyKnown: explicitPrivacy != nil, canRecoverFields: false)
        }

        // Schema 1 object with matching kind: parse every field individually so one bad field
        // falls back only for that field while preserving every other setting (including privacyMode).
        var hadBadField = privacyBadType
        var settings = AndroidAppSettings.defaults
        let privacyKnown: Bool
        if let explicitPrivacy {
            settings.privacyMode = explicitPrivacy
            privacyKnown = true
        } else if privacyBadType {
            settings.privacyMode = true
            privacyKnown = false
        } else {
            // Absent `privacyMode` in a trusted schema-1 object means false.
            settings.privacyMode = false
            privacyKnown = true
        }

        if let v = dict["wakeMinute"] {
            switch v {
            case .int(let m): settings.wakeMinute = AutoSyncPolicy.forWake(m).wakeMinute
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["ownSleepNeedMinutes"] {
            switch v {
            case .int(let m): settings.ownSleepNeedMinutes = SleepBalance.ownNeed(m)
            case .null: settings.ownSleepNeedMinutes = nil
            default: hadBadField = true
            }
        }
        if let v = dict["pickedUnits"] {
            switch v {
            case .string(let s):
                if let valid = UnitSystem(rawValue: s) {
                    settings.pickedUnits = valid.rawValue
                } else {
                    hadBadField = true
                }
            case .null: settings.pickedUnits = nil
            default: hadBadField = true
            }
        }
        if let v = dict["look"] {
            switch v {
            case .string(let s):
                if let valid = AmbientLook.Look(rawValue: s) {
                    settings.look = valid.rawValue
                } else {
                    hadBadField = true
                }
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["compactDashboard"] {
            switch v {
            case .bool(let b): settings.compactDashboard = b
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["foldCards"] {
            switch v {
            case .bool(let b): settings.foldCards = b
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["sameOrderAllDay"] {
            switch v {
            case .bool(let b): settings.sameOrderAllDay = b
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["hideStress"] {
            switch v {
            case .bool(let b): settings.hideStress = b
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["hideCalories"] {
            switch v {
            case .bool(let b): settings.hideCalories = b
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["setupStep"] {
            switch v {
            case .string(let s):
                if let valid = FirstSetup.Step(stored: s) {
                    settings.setupStep = valid.rawValue
                } else {
                    hadBadField = true
                }
            case .null: settings.setupStep = nil
            default: hadBadField = true
            }
        }
        if let v = dict["startedWithRing"] {
            switch v {
            case .bool(let b): settings.startedWithRing = b
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["tourPage"] {
            switch v {
            case .int(let p): settings.tourPage = AndroidFeatureTour.page(stored: p)
            case .null: break
            default: hadBadField = true
            }
        }
        if let v = dict["seenFeatures"] {
            switch v {
            case .array(let arr):
                var ids: [String] = []
                var ok = true
                for item in arr {
                    if case .string(let id) = item {
                        ids.append(id)
                    } else {
                        ok = false
                        break
                    }
                }
                if ok {
                    settings.seenFeatures = ids
                } else {
                    hadBadField = true
                }
            case .null: settings.seenFeatures = nil
            default: hadBadField = true
            }
        }

        if hadBadField {
            return .damaged(data, recovered: settings, privacyKnown: privacyKnown, canRecoverFields: true)
        }
        return .loaded(settings)
    }

    /// Reads, mutates, and atomically saves `raavu-settings.json`.
    /// Refuses `.unreadable`, `.newerVersion`, and unparseable `.damaged` without touching disk.
    /// For partially damaged schema-1 files (`canRecoverFields == true`), preserves a `.damaged`
    /// copy beside the file before writing and starts from `recovered` so valid fields survive.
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
            case .newerVersion(let v, _, _):
                throw AndroidSettingsStoreError.newerVersion(v)
            case .damaged(_, _, _, let canRecoverFields) where !canRecoverFields:
                throw AndroidSettingsStoreError.damagedRequiresReset
            case .damaged(let oldBytes, let recovered, _, _):
                var next = recovered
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

    /// User-confirmed recovery for all three trouble states (`.damaged`, `.unreadable`,
    /// `.newerVersion`): moves the existing entry at `raavu-settings.json` aside beside the new
    /// file using POSIX `rename` (which works even for `chmod 000` files, directories, and
    /// symlinks) and writes fresh defaults atomically. If the old file cannot be moved, throws
    /// `cannotMoveOldFile` and leaves disk untouched.
    @discardableResult
    public static func resetPreservingOld(
        storageDir: String,
        keepSetupCompleted: Bool
    ) throws -> AndroidAppSettings {
        try ioLock.withLock {
            let url = try fileURL(in: storageDir)
            let existingState = readLocked(storageDir: storageDir, migrateWakeMinute: false)
            var st = stat()
            if lstat(url.path, &st) == 0 {
                let suffixBase: String
                switch existingState {
                case .damaged: suffixBase = ".damaged"
                default: suffixBase = ".previous"
                }
                guard let backupURL = nextFreeBackupURL(for: url, suffixBase: suffixBase) else {
                    throw AndroidSettingsStoreError.cannotMoveOldFile(
                        "Raavu couldn't move the old settings file aside because too many saved copies already exist. Nothing was changed."
                    )
                }
                if rename(url.path, backupURL.path) != 0 {
                    let err = errno
                    throw AndroidSettingsStoreError.cannotMoveOldFile(
                        "Raavu couldn't move the old settings file aside (error \(err)), so your settings were not reset."
                    )
                }
                let dirFD = open(url.deletingLastPathComponent().path, O_RDONLY)
                if dirFD >= 0 {
                    _ = fsync(dirFD)
                    close(dirFD)
                }
            } else if errno != ENOENT && errno != ENOTDIR {
                let err = errno
                throw AndroidSettingsStoreError.cannotMoveOldFile(
                    "Raavu couldn't reach its settings folder (error \(err)), so your settings were not reset."
                )
            }

            var fresh = AndroidAppSettings.defaults
            if keepSetupCompleted {
                fresh.startedWithRing = true
                fresh.seenFeatures = AndroidFeatureTour.noted(seen: nil)
            }
            try writeAtomic(fresh, to: url)
            return fresh
        }
    }

    private static func nextFreeBackupURL(for url: URL, suffixBase: String) -> URL? {
        for number in 1...maxBackupCopies {
            let candidate = backupCopyURL(for: url, suffixBase: suffixBase, number: number)
            var st = stat()
            if lstat(candidate.path, &st) != 0 && errno == ENOENT {
                return candidate
            }
        }
        return nil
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
        for number in 1...maxBackupCopies {
            let copy = damagedCopyURL(for: url, number: number)
            var st = stat()
            if lstat(copy.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFREG,
                   let existing = try? Data(contentsOf: copy),
                   existing == bytes {
                    return
                }
                continue
            }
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
