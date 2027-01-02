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

/// Result of reading `<storageDir>/raavu-settings.json` (plus the tiny companion privacy marker
/// `<storageDir>/raavu-privacy-on`) without ever overwriting an unreadable, damaged, or
/// newer-version file.
///
/// Unified Privacy rule (Promise P2, identical in Swift and Kotlin `EarlyPrivacyModeReader`):
/// - When `raavu-settings.json` exists and contains a readable JSON boolean `"privacyMode"`, that
///   exact boolean wins.
/// - When `raavu-settings.json` exists WITHOUT a readable boolean `"privacyMode"` (missing key,
///   misspelled key, wrong type, invalid UTF-8, malformed/trailing JSON, unreadable, non-regular),
///   readings stay covered (`privacyMode = true`) even if the marker is absent, because Raavu
///   always writes `"privacyMode"` so its absence is damage.
/// - When `raavu-settings.json` is missing (`ENOENT`): if `raavu-privacy-on` is present (or
///   unstatable), readings stay covered (`.missingWhileProtected`); if both are absent, it is a
///   first start (not covered).
/// - One bad field in a schema-1 file (e.g. `"look":"oops"`) keeps all other valid fields intact
///   in `recovered` rather than resetting them to defaults.
public enum AndroidSettingsFileState: Equatable, Sendable {
    case none
    case missingWhileProtected
    case loaded(AndroidAppSettings)
    case damaged(Data, recovered: AndroidAppSettings, privacyKnown: Bool, canRecoverFields: Bool)
    case unreadable
    case newerVersion(Int, privacyMode: Bool, privacyKnown: Bool)

    public var effectiveSettings: AndroidAppSettings {
        switch self {
        case .none:
            return .defaults
        case .missingWhileProtected:
            var safe = AndroidAppSettings.defaults
            safe.privacyMode = true
            return safe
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
        case .missingWhileProtected: return "privacy_marker_only"
        case .damaged: return "damaged"
        case .unreadable: return "unreadable"
        case .newerVersion: return "newer_version"
        }
    }

    public var problemMessage: String? {
        switch self {
        case .none, .loaded:
            return nil
        case .missingWhileProtected:
            return "Your settings file is missing while Privacy mode was on, so Raavu is keeping your readings hidden to be safe. Turn Privacy mode off below or start with fresh settings."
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
        case .none, .missingWhileProtected, .loaded: return true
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
        case .missingWhileProtected:
            return PrivacyCoverPayload(
                title: base.title,
                detail: "Your settings file is missing while Privacy mode was on, so Raavu is keeping your readings hidden to be safe. Open Ring tab > Settings to turn Privacy mode off or start with fresh settings.",
                symbol: base.symbol
            )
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
    public static let privacyMarkerFileName = "raavu-privacy-on"
    public static let kind = "raavu-android-settings"
    public static let schemaVersion = 1
    public static let maxBackupCopies = 99

    private static let ioLock = NSLock()

    #if DEBUG
    /// Debug/test-only hook called inside `resetPreservingOld` right AFTER moving the old settings
    /// file aside and BEFORE writing the replacement file, so tests can verify both write-failure
    /// rollback and mid-reset crash protection via `raavu-privacy-on`.
    public static var debugBeforeResetWrite: (() throws -> Void)?
    #endif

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

    public static func privacyMarkerURL(in storageDir: String) throws -> URL {
        let settingsURL = try fileURL(in: storageDir)
        return settingsURL.deletingLastPathComponent()
            .appendingPathComponent(privacyMarkerFileName, isDirectory: false)
    }

    private static func privacyMarkerActive(in storageDir: String) -> Bool {
        guard let markerURL = try? privacyMarkerURL(in: storageDir) else {
            return true
        }
        var st = stat()
        if lstat(markerURL.path, &st) != 0 {
            let err = errno
            return !(err == ENOENT || err == ENOTDIR)
        }
        return true
    }

    private static func createPrivacyMarker(at markerURL: URL) throws {
        var st = stat()
        if lstat(markerURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
            return
        }
        try writeRawAtomic(Data(), to: markerURL)
    }

    private static func removePrivacyMarker(at markerURL: URL) {
        if unlink(markerURL.path) == 0 {
            let dirFD = open(markerURL.deletingLastPathComponent().path, O_RDONLY)
            if dirFD >= 0 {
                _ = fsync(dirFD)
                close(dirFD)
            }
        }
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
        let markerActive = privacyMarkerActive(in: storageDir)
        var st = stat()
        if lstat(url.path, &st) != 0 {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                if markerActive {
                    return .missingWhileProtected
                }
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

        // Parse top-level JSON strictly per RFC 8259 (matching Kotlin EarlyPrivacyModeReader so
        // trailing commas or non-standard JSON are treated identically as damaged across macOS,
        // Linux, and Android), while remaining permissive about individual schema-1 field values.
        guard StrictRFC8259JSON.isValidObject(data),
              let rootValue = try? JSONDecoder().decode(JSONValue.self, from: data),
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
        } else {
            // Round 2 Point 1: Raavu always writes "privacyMode", so a missing or non-boolean flag
            // in an existing file is damage and keeps readings covered even without the marker.
            hadBadField = true
            settings.privacyMode = true
            privacyKnown = false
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
        do {
            try DataGate.shared.check()
        } catch {
            throw AndroidSettingsStoreError.ioFailed("Data deletion is in progress.")
        }
        return try ioLock.withLock {
            let url = try fileURL(in: storageDir)
            let markerURL = try privacyMarkerURL(in: storageDir)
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
                try writeSettingsWithPrivacyMarker(normalized, to: url, markerURL: markerURL)
                return normalized
            case .none, .missingWhileProtected, .loaded:
                var next = existing.effectiveSettings
                mutate(&next)
                let normalized = normalize(next)
                try writeSettingsWithPrivacyMarker(normalized, to: url, markerURL: markerURL)
                return normalized
            }
        }
    }

    /// Writes `raavu-settings.json` while keeping the companion `raavu-privacy-on` marker in the
    /// fail-closed order (Round 2 Point 1):
    /// - Turning Privacy mode ON: create marker FIRST, then write settings.
    /// - Turning Privacy mode OFF: write settings FIRST, then remove marker.
    private static func writeSettingsWithPrivacyMarker(
        _ settings: AndroidAppSettings,
        to url: URL,
        markerURL: URL
    ) throws {
        if settings.privacyMode {
            try createPrivacyMarker(at: markerURL)
            try writeAtomic(settings, to: url)
        } else {
            try writeAtomic(settings, to: url)
            removePrivacyMarker(at: markerURL)
        }
    }

    /// User-confirmed recovery for all trouble states (`.damaged`, `.unreadable`, `.newerVersion`,
    /// `.missingWhileProtected`):
    /// - If Privacy mode was on or unknown, creates `raavu-privacy-on` FIRST before moving the old
    ///   file aside so a crash/stop between rename and write keeps readings covered (Round 2 Point 2).
    /// - Moves the old entry aside via POSIX `rename`.
    /// - Writes fresh defaults atomically; if the write fails, moves the old file back to its
    ///   original path and leaves `raavu-privacy-on` intact so nothing is lost or uncovered.
    /// - Removes `raavu-privacy-on` ONLY AFTER the fresh settings file commits on disk.
    @discardableResult
    public static func resetPreservingOld(
        storageDir: String,
        keepSetupCompleted: Bool
    ) throws -> AndroidAppSettings {
        do {
            try DataGate.shared.check()
        } catch {
            throw AndroidSettingsStoreError.ioFailed("Data deletion is in progress.")
        }
        return try ioLock.withLock {
            let url = try fileURL(in: storageDir)
            let markerURL = try privacyMarkerURL(in: storageDir)
            let existingState = readLocked(storageDir: storageDir, migrateWakeMinute: false)
            let wasProtectedOrUnknown = existingState.effectiveSettings.privacyMode

            var movedBackupURL: URL? = nil
            var fresh = AndroidAppSettings.defaults
            if keepSetupCompleted {
                fresh.startedWithRing = true
                fresh.seenFeatures = AndroidFeatureTour.noted(seen: nil)
            }
            do {
                try AndroidDataGateBarrier.withAccess {
                    if wasProtectedOrUnknown {
                        try createPrivacyMarker(at: markerURL)
                    }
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
                            throw AndroidSettingsStoreError.cannotMoveOldFile(
                                "Raavu couldn't move the old settings file aside, so your settings were not reset. Check that storage isn't full and try again."
                            )
                        }
                        movedBackupURL = backupURL
                        let dirFD = open(url.deletingLastPathComponent().path, O_RDONLY)
                        if dirFD >= 0 {
                            _ = fsync(dirFD)
                            close(dirFD)
                        }
                    } else if errno != ENOENT && errno != ENOTDIR {
                        throw AndroidSettingsStoreError.cannotMoveOldFile(
                            "Raavu couldn't reach its settings folder on this phone, so your settings were not reset. Try again."
                        )
                    }

                    do {
                        #if DEBUG
                        try debugBeforeResetWrite?()
                        #endif
                        try writeAtomic(fresh, to: url)
                    } catch {
                        if let backupURL = movedBackupURL {
                            if rename(backupURL.path, url.path) == 0 {
                                let dirFD = open(url.deletingLastPathComponent().path, O_RDONLY)
                                if dirFD >= 0 {
                                    _ = fsync(dirFD)
                                    close(dirFD)
                                }
                            }
                        }
                        if let storeErr = error as? AndroidSettingsStoreError {
                            throw storeErr
                        }
                        throw AndroidSettingsStoreError.ioFailed(
                            "Raavu couldn't save fresh settings on this phone. Your earlier settings file was kept. Check that storage isn't full and try again."
                        )
                    }
                    removePrivacyMarker(at: markerURL)
                }
            } catch let storeErr as AndroidSettingsStoreError {
                throw storeErr
            } catch {
                throw AndroidSettingsStoreError.ioFailed("Data deletion is in progress.")
            }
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
        let plainSaveFailure = "Raavu couldn't save your settings on this phone. Check that storage isn't full and try again."
        do {
            try AndroidDataGateBarrier.withAccess {
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                } catch {
                    throw AndroidSettingsStoreError.ioFailed(plainSaveFailure)
                }
                let tmpURL = dir.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
                let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
                guard fd >= 0 else {
                    throw AndroidSettingsStoreError.ioFailed(plainSaveFailure)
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
                            _ = unlink(tmpURL.path)
                            throw AndroidSettingsStoreError.ioFailed(plainSaveFailure)
                        }
                        totalWritten += n
                    }
                }
                if fsync(fd) != 0 {
                    _ = unlink(tmpURL.path)
                    throw AndroidSettingsStoreError.ioFailed(plainSaveFailure)
                }
                if close(fd) != 0 {
                    closed = true
                    _ = unlink(tmpURL.path)
                    throw AndroidSettingsStoreError.ioFailed(plainSaveFailure)
                }
                closed = true
                if rename(tmpURL.path, url.path) != 0 {
                    _ = unlink(tmpURL.path)
                    throw AndroidSettingsStoreError.ioFailed(plainSaveFailure)
                }
                let dirFD = open(dir.path, O_RDONLY)
                if dirFD >= 0 {
                    _ = fsync(dirFD)
                    close(dirFD)
                }
            }
        } catch let storeErr as AndroidSettingsStoreError {
            throw storeErr
        } catch {
            throw AndroidSettingsStoreError.ioFailed("Data deletion is in progress.")
        }
    }
}

/// Strict RFC 8259 JSON object validator shared in semantics with Kotlin `EarlyPrivacyModeReader`
/// so non-standard syntax (such as trailing commas accepted by Darwin `JSONDecoder` or Android's
/// `org.json.JSONTokener`) is rejected identically on macOS, Linux, and Android (Round 2 Addition D).
private struct StrictRFC8259JSON {
    private let bytes: [UInt8]
    private var i: Int = 0

    static func isValidObject(_ data: Data) -> Bool {
        guard String(data: data, encoding: .utf8) != nil else { return false }
        var parser = StrictRFC8259JSON(bytes: Array(data))
        return parser.parseRootObject()
    }

    private mutating func parseRootObject() -> Bool {
        skipWs()
        guard parseObject(depth: 1) else { return false }
        skipWs()
        return i == bytes.count
    }

    private mutating func skipWs() {
        while i < bytes.count {
            switch bytes[i] {
            case 0x20, 0x09, 0x0A, 0x0D: i += 1
            default: return
            }
        }
    }

    private mutating func parseValue(depth: Int) -> Bool {
        guard depth <= 64, i < bytes.count else { return false }
        switch bytes[i] {
        case 0x7B: return parseObject(depth: depth + 1) // '{'
        case 0x5B: return parseArray(depth: depth + 1)  // '['
        case 0x22: return parseString()                 // '"'
        case 0x74: return consume([0x74, 0x72, 0x75, 0x65]) // true
        case 0x66: return consume([0x66, 0x61, 0x6C, 0x73, 0x65]) // false
        case 0x6E: return consume([0x6E, 0x75, 0x6C, 0x6C]) // null
        case 0x2D, 0x30...0x39: return parseNumber()
        default: return false
        }
    }

    private mutating func parseObject(depth: Int) -> Bool {
        guard depth <= 64, i < bytes.count, bytes[i] == 0x7B else { return false }
        i += 1
        skipWs()
        if i < bytes.count, bytes[i] == 0x7D {
            i += 1
            return true
        }
        var seenPrivacyModeKey = false
        while true {
            if depth == 1 {
                guard let key = parseDecodedString() else { return false }
                if key == "privacyMode" {
                    // Round 3 Point 6: Duplicate "privacyMode" key counts as unreadable/damaged
                    // (covered) in both Swift and Kotlin readers.
                    if seenPrivacyModeKey { return false }
                    seenPrivacyModeKey = true
                }
            } else {
                guard parseString() else { return false }
            }
            skipWs()
            guard i < bytes.count, bytes[i] == 0x3A else { return false } // ':'
            i += 1
            skipWs()
            guard parseValue(depth: depth + 1) else { return false }
            skipWs()
            guard i < bytes.count else { return false }
            if bytes[i] == 0x2C { // ','
                i += 1
                skipWs()
            } else if bytes[i] == 0x7D { // '}'
                i += 1
                return true
            } else {
                return false
            }
        }
    }

    private mutating func parseDecodedString() -> String? {
        guard i < bytes.count, bytes[i] == 0x22 else { return nil }
        i += 1
        var scalars: [UInt8] = []
        while i < bytes.count {
            let b = bytes[i]
            i += 1
            if b == 0x22 {
                return String(bytes: scalars, encoding: .utf8)
            }
            if b < 0x20 { return nil }
            if b == 0x5C { // '\\'
                guard i < bytes.count else { return nil }
                let esc = bytes[i]
                i += 1
                switch esc {
                case 0x22: scalars.append(0x22)
                case 0x5C: scalars.append(0x5C)
                case 0x2F: scalars.append(0x2F)
                case 0x62: scalars.append(0x08)
                case 0x66: scalars.append(0x0C)
                case 0x6E: scalars.append(0x0A)
                case 0x72: scalars.append(0x0D)
                case 0x74: scalars.append(0x09)
                case 0x75: // 'u'
                    guard let code = readHex4() else { return nil }
                    let scalarValue: UInt32
                    if code >= 0xD800 && code <= 0xDBFF {
                        guard i + 6 <= bytes.count, bytes[i] == 0x5C, bytes[i + 1] == 0x75 else { return nil }
                        i += 2
                        guard let low = readHex4(), low >= 0xDC00 && low <= 0xDFFF else { return nil }
                        scalarValue = 0x10000 + ((UInt32(code - 0xD800) << 10) | UInt32(low - 0xDC00))
                    } else if code >= 0xDC00 && code <= 0xDFFF {
                        return nil
                    } else {
                        scalarValue = UInt32(code)
                    }
                    guard let scalar = UnicodeScalar(scalarValue) else { return nil }
                    scalars.append(contentsOf: String(scalar).utf8)
                default:
                    return nil
                }
            } else {
                scalars.append(b)
            }
        }
        return nil
    }

    private mutating func parseArray(depth: Int) -> Bool {
        guard depth <= 64, i < bytes.count, bytes[i] == 0x5B else { return false }
        i += 1
        skipWs()
        if i < bytes.count, bytes[i] == 0x5D {
            i += 1
            return true
        }
        while true {
            guard parseValue(depth: depth + 1) else { return false }
            skipWs()
            guard i < bytes.count else { return false }
            if bytes[i] == 0x2C { // ','
                i += 1
                skipWs()
            } else if bytes[i] == 0x5D { // ']'
                i += 1
                return true
            } else {
                return false
            }
        }
    }

    private mutating func parseString() -> Bool {
        guard i < bytes.count, bytes[i] == 0x22 else { return false }
        i += 1
        while i < bytes.count {
            let b = bytes[i]
            i += 1
            if b == 0x22 { return true }
            if b < 0x20 { return false }
            if b == 0x5C { // '\\'
                guard i < bytes.count else { return false }
                let esc = bytes[i]
                i += 1
                switch esc {
                case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                    break
                case 0x75: // 'u'
                    guard let code = readHex4() else { return false }
                    if code >= 0xD800 && code <= 0xDBFF {
                        guard i + 6 <= bytes.count, bytes[i] == 0x5C, bytes[i + 1] == 0x75 else { return false }
                        i += 2
                        guard let low = readHex4(), low >= 0xDC00 && low <= 0xDFFF else { return false }
                    } else if code >= 0xDC00 && code <= 0xDFFF {
                        return false
                    }
                default:
                    return false
                }
            }
        }
        return false
    }

    private mutating func readHex4() -> UInt16? {
        guard i + 4 <= bytes.count else { return nil }
        var val: UInt16 = 0
        for k in 0..<4 {
            let b = bytes[i + k]
            let digit: UInt16
            if b >= 0x30 && b <= 0x39 { digit = UInt16(b - 0x30) }
            else if b >= 0x61 && b <= 0x66 { digit = UInt16(b - 0x61 + 10) }
            else if b >= 0x41 && b <= 0x46 { digit = UInt16(b - 0x41 + 10) }
            else { return nil }
            val = (val << 4) | digit
        }
        i += 4
        return val
    }

    private mutating func parseNumber() -> Bool {
        if i < bytes.count, bytes[i] == 0x2D { i += 1 }
        guard i < bytes.count else { return false }
        if bytes[i] == 0x30 {
            i += 1
            if i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 { return false }
        } else if bytes[i] >= 0x31 && bytes[i] <= 0x39 {
            while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
        } else {
            return false
        }
        if i < bytes.count, bytes[i] == 0x2E {
            i += 1
            guard i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 else { return false }
            while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
        }
        if i < bytes.count, (bytes[i] == 0x65 || bytes[i] == 0x45) {
            i += 1
            if i < bytes.count, (bytes[i] == 0x2B || bytes[i] == 0x2D) { i += 1 }
            guard i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 else { return false }
            while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
        }
        return true
    }

    private mutating func consume(_ lit: [UInt8]) -> Bool {
        guard i + lit.count <= bytes.count else { return false }
        for k in 0..<lit.count {
            if bytes[i + k] != lit[k] { return false }
        }
        i += lit.count
        return true
    }
}
