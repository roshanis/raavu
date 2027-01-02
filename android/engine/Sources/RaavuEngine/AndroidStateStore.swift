import Foundation
import RingDiaryCore
import RingHealth
import RingSync
import RingTime

#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif

/// Crash-safe persistent state remembered across launches on Android (where `UserDefaults.standard`
/// does not persist between process launches).
///
/// Mirrors the device/sync keys kept in `UserDefaults` on iPhone by `RingSyncModel.swift`,
/// `PhoneRingStore.swift`, `UserDefaultsPinStore`, `RingZoneBinding`, and `ClockSetLog`.
/// Written in one atomic POSIX step (temp file + `fsync` + `rename` + directory `fsync`).
///
/// Privacy note: `pinnedRing.address` and `clockSetPin.address` store the ring's advertised address
/// inside the app's private sandbox file (as `UserDefaultsPinStore` does on iPhone), excluded from
/// Android cloud backup and device transfer (`allowBackup="false"`, `data_extraction_rules.xml`,
/// `backup_rules.xml`). Ring addresses are never logged, never included in `SyncStatusSnapshot` JSON,
/// and never exported.
public struct AndroidSyncState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    /// The chosen ring (`address` from its advertisement, `peripheralID` derived via AndroidKeyStore HMAC).
    public var pinnedRing: RingPin?
    /// Fingerprint of this phone's `AndroidKeyStore` key when `pinnedRing` was saved.
    /// If app data is copied to another phone (or the key is genuinely deleted), the tag mismatches
    /// and Raavu refuses to connect until the person chooses the ring again (Promise R3).
    public var phoneBindingTag: String?
    /// Advertised ring name, for display only.
    public var ringName: String?

    /// Mirrors `RingZoneBinding`: `zoneOpen` starts true; when false, `clockSetPin` names the ring
    /// whose clock is known to hold `clockSetOffsetSeconds`.
    public var zoneOpen: Bool
    public var clockSetPin: RingPin?

    /// Mirrors `RingClockMemory` and `ClockSetLog`.
    public var clockSetLog: [String]
    public var clockSetDay: String?
    public var clockSetOffsetSeconds: Int?
    public var clockOtherRing: Bool

    /// Mirrors `PhoneRingStore.batterySince` (`WallMinute.iso`).
    public var batterySinceISO: String?

    /// Mirrors `RingSyncModel.log` (`PhoneSyncLog`).
    public var syncLog: PhoneSyncLog
    /// Mirrors `RingSyncModel.lastSync`.
    public var lastSync: StoredLastSync?

    /// Mirrors `RingSyncModel` logging state & preferences.
    public var loggingSummary: String?
    public var loggingIsOn: Bool?
    public var loggingUnread: Bool
    public var loggingPrefs: RingLoggingPreferences

    /// Mirrors `RingSyncModel.wakeMinute` (minutes after midnight).
    public var wakeMinute: Int
    /// Mirrors `RingSyncModel.phoneHasData`.
    public var phoneHasData: Bool
    /// Mirrors `CardFolding.openKey` (`"display.open-cards"`): comma-separated open Today card keys.
    public var openCards: String
    /// Mirrors `RingSyncModel.Key.weekSettled` (`"YYYY-MM-DD"` Sunday of the latest settled week).
    public var settledWeekEnd: String?
    /// Mirrors `RingSyncModel.Key.weekSeen` (`"YYYY-MM-DD"` Sunday of the latest seen week).
    public var seenWeekEnd: String?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, pinnedRing, phoneBindingTag, ringName
        case zoneOpen, clockSetPin
        case clockSetLog, clockSetDay, clockSetOffsetSeconds, clockOtherRing
        case batterySinceISO, syncLog, lastSync
        case loggingSummary, loggingIsOn, loggingUnread, loggingPrefs
        case wakeMinute, phoneHasData, openCards
        case settledWeekEnd, seenWeekEnd
    }

    /// Forward-compatible decoder: missing fields take their defaults so older state files
    /// continue to load cleanly as later parts add fields, while invalid types or malformed
    /// JSON still fail loudly as `.corrupt`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AndroidSyncState()
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? defaults.schemaVersion
        self.pinnedRing = try c.decodeIfPresent(RingPin.self, forKey: .pinnedRing)
        self.phoneBindingTag = try c.decodeIfPresent(String.self, forKey: .phoneBindingTag)
        self.ringName = try c.decodeIfPresent(String.self, forKey: .ringName)
        self.zoneOpen = try c.decodeIfPresent(Bool.self, forKey: .zoneOpen) ?? defaults.zoneOpen
        self.clockSetPin = try c.decodeIfPresent(RingPin.self, forKey: .clockSetPin)
        self.clockSetLog = try c.decodeIfPresent([String].self, forKey: .clockSetLog) ?? defaults.clockSetLog
        self.clockSetDay = try c.decodeIfPresent(String.self, forKey: .clockSetDay)
        self.clockSetOffsetSeconds = try c.decodeIfPresent(Int.self, forKey: .clockSetOffsetSeconds)
        self.clockOtherRing = try c.decodeIfPresent(Bool.self, forKey: .clockOtherRing) ?? defaults.clockOtherRing
        self.batterySinceISO = try c.decodeIfPresent(String.self, forKey: .batterySinceISO)
        self.syncLog = try c.decodeIfPresent(PhoneSyncLog.self, forKey: .syncLog) ?? defaults.syncLog
        self.lastSync = try c.decodeIfPresent(StoredLastSync.self, forKey: .lastSync)
        self.loggingSummary = try c.decodeIfPresent(String.self, forKey: .loggingSummary)
        self.loggingIsOn = try c.decodeIfPresent(Bool.self, forKey: .loggingIsOn)
        self.loggingUnread = try c.decodeIfPresent(Bool.self, forKey: .loggingUnread) ?? defaults.loggingUnread
        self.loggingPrefs = try c.decodeIfPresent(RingLoggingPreferences.self, forKey: .loggingPrefs) ?? defaults.loggingPrefs
        let rawWake = try c.decodeIfPresent(Int.self, forKey: .wakeMinute) ?? defaults.wakeMinute
        self.wakeMinute = AutoSyncPolicy.forWake(rawWake).wakeMinute
        self.phoneHasData = try c.decodeIfPresent(Bool.self, forKey: .phoneHasData) ?? defaults.phoneHasData
        self.openCards = try c.decodeIfPresent(String.self, forKey: .openCards) ?? defaults.openCards
        self.settledWeekEnd = try c.decodeIfPresent(String.self, forKey: .settledWeekEnd)
        self.seenWeekEnd = try c.decodeIfPresent(String.self, forKey: .seenWeekEnd)
    }

    public init(
        schemaVersion: Int = AndroidSyncState.currentSchemaVersion,
        pinnedRing: RingPin? = nil,
        phoneBindingTag: String? = nil,
        ringName: String? = nil,
        zoneOpen: Bool = true,
        clockSetPin: RingPin? = nil,
        clockSetLog: [String] = [],
        clockSetDay: String? = nil,
        clockSetOffsetSeconds: Int? = nil,
        clockOtherRing: Bool = false,
        batterySinceISO: String? = nil,
        syncLog: PhoneSyncLog = PhoneSyncLog(),
        lastSync: StoredLastSync? = nil,
        loggingSummary: String? = nil,
        loggingIsOn: Bool? = nil,
        loggingUnread: Bool = false,
        loggingPrefs: RingLoggingPreferences = .standard,
        wakeMinute: Int = AutoSyncPolicy.defaultWakeMinute,
        phoneHasData: Bool = false,
        openCards: String = "",
        settledWeekEnd: String? = nil,
        seenWeekEnd: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.pinnedRing = pinnedRing
        self.phoneBindingTag = phoneBindingTag
        self.ringName = ringName
        self.zoneOpen = zoneOpen
        self.clockSetPin = clockSetPin
        self.clockSetLog = clockSetLog
        self.clockSetDay = clockSetDay
        self.clockSetOffsetSeconds = clockSetOffsetSeconds
        self.clockOtherRing = clockOtherRing
        self.batterySinceISO = batterySinceISO
        self.syncLog = syncLog
        self.lastSync = lastSync
        self.loggingSummary = loggingSummary
        self.loggingIsOn = loggingIsOn
        self.loggingUnread = loggingUnread
        self.loggingPrefs = loggingPrefs
        self.wakeMinute = AutoSyncPolicy.forWake(wakeMinute).wakeMinute
        self.phoneHasData = phoneHasData
        self.openCards = openCards
        self.settledWeekEnd = settledWeekEnd
        self.seenWeekEnd = seenWeekEnd
    }
}

public enum AndroidStateStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidPath(String)
    case newerVersion(Int)
    case corrupt(String)
    case ioFailed(String)
    case missingPhoneBindingTag
    case bindingTagMismatch

    public var description: String {
        switch self {
        case .invalidPath(let msg): return "Invalid state store path: \(msg)"
        case .newerVersion(let v): return "State store was written by a newer version (schema \(v))."
        case .corrupt(let msg): return "State store could not be decoded: \(msg)"
        case .ioFailed(let msg): return "State store I/O failed: \(msg)"
        case .missingPhoneBindingTag: return "Phone ring identity key is unavailable; refusing to save a ring pin without a binding tag."
        case .bindingTagMismatch: return "Phone ring identity key does not match the saved ring binding; refusing to overwrite pin."
        }
    }
}

/// Thread-safe, atomic JSON file store for `AndroidSyncState`.
/// Every mutation writes the entire state in one POSIX atomic replace so a killed process leaves
/// either the complete old file or the complete new file, never partial JSON.
public final class AndroidStateStore: @unchecked Sendable {
    public static let defaultFileName = "raavu-sync-state.json"

    public let fileURL: URL
    private let lock = NSLock()
    private var cached: AndroidSyncState

    public init(directoryURL: URL, fileName: String = AndroidStateStore.defaultFileName) throws {
        do {
            try DataGate.shared.check()
        } catch {
            throw AndroidStateStoreError.ioFailed("Data deletion is in progress.")
        }
        let dirPath = directoryURL.path
        guard !dirPath.utf8.contains(0), !fileName.utf8.contains(0),
              !dirPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !fileName.contains("/") else {
            throw AndroidStateStoreError.invalidPath("Directory or file name is invalid.")
        }
        self.fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        self.cached = try Self.readFromDisk(fileURL: self.fileURL)
    }

    public convenience init(storageDir: String, fileName: String = AndroidStateStore.defaultFileName) throws {
        guard !storageDir.utf8.contains(0) else {
            throw AndroidStateStoreError.invalidPath("Storage directory contains embedded NUL.")
        }
        let trimmed = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AndroidStateStoreError.invalidPath("Storage directory is empty.")
        }
        try self.init(directoryURL: URL(fileURLWithPath: trimmed, isDirectory: true), fileName: fileName)
    }

    /// Returns a snapshot of the current persisted state.
    public var state: AndroidSyncState {
        lock.withLock { cached }
    }

    /// Re-reads the state file from disk (useful after another component or test modifies it).
    @discardableResult
    public func reload() throws -> AndroidSyncState {
        let loaded = try Self.readFromDisk(fileURL: fileURL)
        lock.withLock { cached = loaded }
        return loaded
    }

    /// Atomically applies `transform` and persists the resulting state to disk in one step.
    /// If disk persistence fails, the in-memory cached state is NOT modified.
    @discardableResult
    public func update(_ transform: (inout AndroidSyncState) -> Void) throws -> AndroidSyncState {
        do {
            try DataGate.shared.check()
        } catch {
            throw AndroidStateStoreError.ioFailed("Data deletion is in progress.")
        }
        return try lock.withLock {
            var next = cached
            transform(&next)
            next.schemaVersion = AndroidSyncState.currentSchemaVersion
            try Self.writeAtomic(next, to: fileURL)
            cached = next
            return next
        }
    }

    // MARK: - Promise R3 phone-binding helpers

    /// Whether `state.pinnedRing` was bound to the phone identified by `currentPhoneBindingTag`.
    /// Returns false if `currentPhoneBindingTag` is nil (keystore unavailable) or differs from the
    /// stored `phoneBindingTag` (app data copied to another phone, or keystore key genuinely gone).
    public func isPinnedRingBoundToCurrentPhone(_ currentPhoneBindingTag: String?) -> Bool {
        let current = state
        guard current.pinnedRing != nil else { return true }
        guard let liveTag = currentPhoneBindingTag, !liveTag.isEmpty,
              let storedTag = current.phoneBindingTag, !storedTag.isEmpty else {
            return false
        }
        return liveTag == storedTag
    }

    /// Returns the effective `RingPin` for this phone:
    /// - If no ring is saved, returns `nil`.
    /// - If the pin was bound to THIS phone (`storedTag == currentPhoneBindingTag`), returns the
    ///   full `RingPin(address, peripheralID)`.
    /// - If app data moved to another phone (or the key is gone), strips `peripheralID` (leaving
    ///   `RingPin(address: pin.address, peripheralID: nil)` when an address exists, or an unmatchable
    ///   random sentinel UUID when only a peripheralID existed), so `RingPin.sighting` returns
    ///   `.lookalike` / `.ringNotRecognised`, `SystemHold.classify` never treats a bonded ring on
    ///   the new phone as `.pinned`, and `RingPin.needsConfirmation` asks before replacing!
    public func effectivePin(currentPhoneBindingTag: String?) -> RingPin? {
        let current = state
        guard let pin = current.pinnedRing else { return nil }
        if isPinnedRingBoundToCurrentPhone(currentPhoneBindingTag) {
            return pin
        }
        if let address = pin.address {
            return RingPin(address: address, peripheralID: nil)
        }
        return RingPin(address: nil, peripheralID: UUID())
    }

    /// Saves a new pinned ring along with this phone's `phoneBindingTag` atomically.
    /// Refuses to write a non-nil pin without a non-empty `phoneBindingTag` (Promise R3).
    public func savePinnedRing(_ pin: RingPin?, phoneBindingTag: String?, ringName: String? = nil) throws {
        if pin != nil {
            guard let tag = phoneBindingTag, !tag.isEmpty else {
                throw AndroidStateStoreError.missingPhoneBindingTag
            }
        }
        try update { s in
            s.pinnedRing = pin
            s.phoneBindingTag = pin == nil ? nil : phoneBindingTag
            if let ringName {
                s.ringName = ringName
            } else if pin == nil {
                s.ringName = nil
            }
        }
    }

    /// Commits a newly reached ring AND its device-sync reset (when switching rings) or sync-log
    /// cleanup (when re-selecting the same ring) in **one** atomic POSIX write.
    /// If writing fails or `phoneBindingTag` is missing/empty, neither the old pin nor the old
    /// sync state changes on disk or in memory.
    public func commitReachedRing(
        _ pin: RingPin,
        phoneBindingTag: String?,
        ringName: String?,
        switchedRing: Bool,
        wallNow: WallSecond
    ) throws {
        guard let tag = phoneBindingTag, !tag.isEmpty else {
            throw AndroidStateStoreError.missingPhoneBindingTag
        }
        let nextMinute = (wallNow.minute.adding(minutes: 1) ?? wallNow.minute).iso
        try update { s in
            if switchedRing {
                Self.applyDeviceSyncReset(to: &s, nextBatterySinceISO: nextMinute)
            } else {
                if s.pinnedRing == nil {
                    s.zoneOpen = true
                    s.clockSetPin = nil
                    s.clockOtherRing = true
                }
                let currentLog = s.syncLog
                s.syncLog = PhoneSyncLog(
                    lastGoodSync: currentLog.lastGoodSync,
                    lastFullSync: currentLog.lastFullSync,
                    stepsReadAt: currentLog.stepsReadAt,
                    yesterdaysStepsReadAt: currentLog.yesterdaysStepsReadAt,
                    nightRereads: currentLog.nightRereads,
                    nightTriedAt: currentLog.nightTriedAt,
                    nightEndBeforeReread: currentLog.nightEndBeforeReread
                )
            }
            s.pinnedRing = pin
            s.phoneBindingTag = tag
            if let ringName {
                s.ringName = ringName
            }
        }
    }

    // MARK: - Device state reset (mirrors RingSyncModel.resetDeviceSyncState)

    /// Clears everything kept about the previous ring itself when switching to another ring
    /// (mirrors `RingSyncModel.resetDeviceSyncState` in `ios/RingDiary/RingDiary/RingSyncModel.swift`).
    /// Leaves `clockSetLog`, `clockSetDay`, `clockSetOffsetSeconds` (provenance for past readings),
    /// `loggingPrefs`, `wakeMinute`, and `ring.db` untouched.
    public func resetDeviceSyncState(wallNow: WallSecond) throws {
        let nextMinute = (wallNow.minute.adding(minutes: 1) ?? wallNow.minute).iso
        try update { s in
            Self.applyDeviceSyncReset(to: &s, nextBatterySinceISO: nextMinute)
        }
    }

    /// Forgets the saved ring AND runs `resetDeviceSyncState` in one atomic step.
    /// Readings in `ring.db` are untouched.
    public func forgetRing(wallNow: WallSecond) throws {
        let nextMinute = (wallNow.minute.adding(minutes: 1) ?? wallNow.minute).iso
        try update { s in
            s.pinnedRing = nil
            s.phoneBindingTag = nil
            s.ringName = nil
            Self.applyDeviceSyncReset(to: &s, nextBatterySinceISO: nextMinute)
        }
    }

    private static func applyDeviceSyncReset(to s: inout AndroidSyncState, nextBatterySinceISO: String) {
        s.syncLog = PhoneSyncLog()
        s.lastSync = nil
        s.loggingSummary = nil
        s.loggingIsOn = nil
        s.loggingUnread = false
        s.zoneOpen = true
        s.clockSetPin = nil
        s.clockOtherRing = true
        s.batterySinceISO = nextBatterySinceISO
    }

    // MARK: - Clock memory & RingZoneBinding (mirrors PhoneRingStore.swift)

    public func isRingZoneOpen(for pin: RingPin?, currentPhoneBindingTag: String?) -> Bool {
        let s = state
        guard isPinnedRingBoundToCurrentPhone(currentPhoneBindingTag) else { return true }
        guard !s.zoneOpen, let pin, let bound = s.clockSetPin else { return true }
        return pin != bound && !bound.isSurely(pin)
    }

    public func clockPolicy() -> RingClockPolicy {
        let s = state
        return RingClockPolicy(
            lastSetDay: s.clockSetDay,
            lastSetOffset: s.clockSetOffsetSeconds,
            anotherRing: s.clockOtherRing
        )
    }

    public func clockMemory(for pin: RingPin?, currentPhoneBindingTag: String?) -> RingClockMemory {
        let s = state
        return RingClockMemory(
            log: s.clockSetLog,
            day: s.clockSetDay,
            offsetSeconds: s.clockSetOffsetSeconds,
            zoneOpen: isRingZoneOpen(for: pin, currentPhoneBindingTag: currentPhoneBindingTag),
            anotherRing: s.clockOtherRing
        )
    }

    public func clockDue(now: Date, timeZone: TimeZone, pin: RingPin?, currentPhoneBindingTag: String?) -> Bool {
        if isRingZoneOpen(for: pin, currentPhoneBindingTag: currentPhoneBindingTag) { return true }
        return clockPolicy().shouldSet(
            full: true,
            today: RingClockPolicy.dayText(now, timeZone: timeZone),
            offset: timeZone.secondsFromGMT(for: now)
        )
    }

    /// Persists a clock write immediately as it happens (`SyncEngine`'s `onClockWrite`), mirroring
    /// `PhoneRingStore.recordClockWrite` so it survives a mid-sync process stop.
    public func recordClockWrite(
        _ write: ClockWrite,
        before: RingClockMemory,
        pin: RingPin?,
        currentPhoneBindingTag: String?
    ) throws {
        if write.outcome == .sending {
            try update { s in
                s.zoneOpen = true
                s.clockSetPin = nil
            }
            return
        }
        let updated = before.applying(wall: write.wall, offset: write.offsetSeconds, kept: write.kept)
        try update { s in
            s.clockSetLog = updated.log
            s.clockSetDay = updated.day
            s.clockSetOffsetSeconds = updated.offsetSeconds
            s.clockOtherRing = updated.anotherRing
            if updated.zoneOpen || pin == nil || !Self.bindingMatches(stored: s.phoneBindingTag, live: currentPhoneBindingTag) {
                s.zoneOpen = true
                s.clockSetPin = nil
            } else {
                s.zoneOpen = false
                s.clockSetPin = pin
            }
        }
    }

    public func forgetRingZone() throws {
        try update { s in
            s.zoneOpen = true
            s.clockSetPin = nil
        }
    }

    public func forgetClockSet() throws {
        try update { s in
            s.clockOtherRing = true
        }
    }

    public var batterySince: WallMinute? {
        state.batterySinceISO.flatMap(WallMinute.init(iso:))
    }

    public func setBatterySince(_ minute: WallMinute) throws {
        try update { s in
            s.batterySinceISO = minute.iso
        }
    }

    /// Toggles `cardKey` using `RingDiaryCore.CardFolding.toggled` and persists the resulting
    /// open-card list atomically so folded/open Today cards survive process restart.
    @discardableResult
    public func toggleCardFold(_ cardKey: String) throws -> String {
        let updated = try update { s in
            s.openCards = CardFolding.toggled(cardKey, stored: s.openCards)
        }
        return updated.openCards
    }

    /// Creates a `RingPinStore` backed by this `AndroidStateStore`, binding pins to the phone
    /// tag returned by `bindingTagProvider`.
    public func makePinStore(
        bindingTagProvider: @escaping @Sendable () -> String?
    ) -> AndroidStatePinStore {
        AndroidStatePinStore(store: self, bindingTagProvider: bindingTagProvider)
    }

    private static func bindingMatches(stored: String?, live: String?) -> Bool {
        guard let live, !live.isEmpty else { return false }
        guard let stored, !stored.isEmpty else { return true }
        return stored == live
    }

    // MARK: - POSIX atomic file I/O

    private static func readFromDisk(fileURL: URL) throws -> AndroidSyncState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            return AndroidSyncState()
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw AndroidStateStoreError.ioFailed(error.localizedDescription)
        }
        struct VersionProbe: Decodable {
            let schemaVersion: Int?
        }
        if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
           let v = probe.schemaVersion, v > AndroidSyncState.currentSchemaVersion {
            throw AndroidStateStoreError.newerVersion(v)
        }
        do {
            return try JSONDecoder().decode(AndroidSyncState.self, from: data)
        } catch {
            throw AndroidStateStoreError.corrupt(error.localizedDescription)
        }
    }

    private static func writeAtomic(_ state: AndroidSyncState, to targetURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(state)
        } catch {
            throw AndroidStateStoreError.ioFailed("JSON encode failed: \(error.localizedDescription)")
        }

        do {
            try AndroidDataGateBarrier.withAccess {
                let dirURL = targetURL.deletingLastPathComponent()
                do {
                    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                } catch {
                    throw AndroidStateStoreError.ioFailed("Could not create directory: \(error.localizedDescription)")
                }

                let tempName = ".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)"
                let tempURL = dirURL.appendingPathComponent(tempName, isDirectory: false)
                let tempPath = tempURL.path
                let targetPath = targetURL.path

                let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
                guard fd >= 0 else {
                    throw AndroidStateStoreError.ioFailed("open(\(tempName)) failed with errno \(errno)")
                }

                var cleanupTemp = true
                defer {
                    if cleanupTemp {
                        _ = unlink(tempPath)
                    }
                }

                do {
                    try writeAll(fd: fd, data: data)
                    try fsyncFD(fd)
                } catch {
                    _ = close(fd)
                    throw error
                }

                guard close(fd) == 0 else {
                    throw AndroidStateStoreError.ioFailed("close(\(tempName)) failed with errno \(errno)")
                }

                guard rename(tempPath, targetPath) == 0 else {
                    throw AndroidStateStoreError.ioFailed("rename failed with errno \(errno)")
                }
                cleanupTemp = false

                // Fsync parent directory so the renamed directory entry survives sudden power loss.
                let dirFD = open(dirURL.path, O_RDONLY | O_DIRECTORY)
                if dirFD >= 0 {
                    _ = fsync(dirFD)
                    _ = close(dirFD)
                }
            }
        } catch let storeErr as AndroidStateStoreError {
            throw storeErr
        } catch {
            throw AndroidStateStoreError.ioFailed("Data deletion is in progress.")
        }
    }

    private static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var writtenTotal = 0
            while writtenTotal < rawBuffer.count {
                let n = write(fd, base.advanced(by: writtenTotal), rawBuffer.count - writtenTotal)
                if n > 0 {
                    writtenTotal += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw AndroidStateStoreError.ioFailed("write failed with errno \(errno)")
                }
            }
        }
    }

    private static func fsyncFD(_ fd: Int32) throws {
        while true {
            if fsync(fd) == 0 { return }
            if errno == EINTR { continue }
            throw AndroidStateStoreError.ioFailed("fsync failed with errno \(errno)")
        }
    }
}

/// Extension of `RingPinStore` whose `saveChecked` validates phone binding and surfaces disk
/// write errors instead of silently ignoring them (Promise R3).
public protocol CheckedRingPinStore: RingPinStore {
    func saveChecked(_ pin: RingPin) throws
}

/// `RingPinStore` adapter backed by `AndroidStateStore` so `TrialPinStore`, `RingTryout`, and
/// `AndroidRingLink` read/write the pinned ring through the atomic store with R3 phone binding.
public final class AndroidStatePinStore: CheckedRingPinStore, @unchecked Sendable {
    private let store: AndroidStateStore
    private let bindingTagProvider: @Sendable () -> String?

    public init(store: AndroidStateStore, bindingTagProvider: @escaping @Sendable () -> String?) {
        self.store = store
        self.bindingTagProvider = bindingTagProvider
    }

    public func load() -> RingPin? {
        store.effectivePin(currentPhoneBindingTag: bindingTagProvider())
    }

    /// Validates that a live phone binding tag is present and matches any existing saved binding,
    /// then persists `pin` atomically. Throws on missing/mismatched tag or disk write failure.
    public func saveChecked(_ pin: RingPin) throws {
        guard let tag = bindingTagProvider(), !tag.isEmpty else {
            throw AndroidStateStoreError.missingPhoneBindingTag
        }
        guard store.isPinnedRingBoundToCurrentPhone(tag) else {
            throw AndroidStateStoreError.bindingTagMismatch
        }
        try store.savePinnedRing(pin, phoneBindingTag: tag)
    }

    public func save(_ pin: RingPin?) {
        if let pin {
            _ = try? saveChecked(pin)
        } else {
            try? store.savePinnedRing(nil, phoneBindingTag: nil)
        }
    }
}
