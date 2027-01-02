import Foundation
import RingDiaryCore
import RingProtocol
import RingSync

/// A BLE device currently connected or bonded in Android's settings, identified only by this
/// phone's AndroidKeyStore-bound `peripheralID` (derived via HMAC-SHA256 from `BluetoothDevice.getAddress()`).
/// Never carries a raw hardware MAC across the bridge or into logs.
public struct RadioHeldDevice: Codable, Equatable, Sendable {
    public let peripheralID: UUID
    public let name: String?
    /// True when Android reports a live GATT connection (`BluetoothManager.getConnectedDevices(GATT)`).
    public let isConnected: Bool
    /// True when Android lists the device in `BluetoothAdapter.getBondedDevices()`.
    public let isBonded: Bool

    public init(peripheralID: UUID, name: String?, isConnected: Bool, isBonded: Bool) {
        self.peripheralID = peripheralID
        self.name = name
        self.isConnected = isConnected
        self.isBonded = isBonded
    }
}

/// Snapshot of Android Bluetooth readiness and phone-bound identity state, queried synchronously
/// without starting any scan, connection, or GATT read.
public struct RadioStateSnapshot: Codable, Equatable, Sendable {
    public let bluetoothSupported: Bool
    public let bluetoothOn: Bool
    public let scanPermissionGranted: Bool
    public let connectPermissionGranted: Bool
    /// Stable per-phone binding tag (`HMAC-SHA256(AndroidKeyStore key, fixed context)`).
    /// Nil when the keystore identity is temporarily unavailable; when nil, sync refuses to connect (R3)
    /// without replacing the key.
    public let phoneBindingTag: String?
    /// Non-nil when the AndroidKeyStore identity key could not be read right now (transient failure).
    public let phoneIdentityError: String?
    public let heldDevices: [RadioHeldDevice]

    public init(
        bluetoothSupported: Bool,
        bluetoothOn: Bool,
        scanPermissionGranted: Bool,
        connectPermissionGranted: Bool,
        phoneBindingTag: String?,
        phoneIdentityError: String? = nil,
        heldDevices: [RadioHeldDevice]
    ) {
        self.bluetoothSupported = bluetoothSupported
        self.bluetoothOn = bluetoothOn
        self.scanPermissionGranted = scanPermissionGranted
        self.connectPermissionGranted = connectPermissionGranted
        self.phoneBindingTag = phoneBindingTag
        self.phoneIdentityError = phoneIdentityError
        self.heldDevices = heldDevices
    }

    public var permissionsGranted: Bool {
        scanPermissionGranted && connectPermissionGranted
    }
}

/// Asynchronous radio callback events delivered from Kotlin's single-threaded `BleRadioExecutor`
/// into `AndroidRingLink`'s serial `DispatchQueue`.
public enum RadioEvent: Equatable, Sendable {
    /// One BLE scan sighting matching service UUID `FEE7`.
    /// `manufacturerData` already includes the 2 little-endian company-ID bytes (`0x34, 0x12`)
    /// prepended in Kotlin before reaching `RingAdvertisement.address(fromManufacturerData:)`.
    case scanResult(
        scanID: Int64,
        peripheralID: UUID,
        name: String?,
        rssi: Int,
        manufacturerData: [UInt8]?
    )
    case scanFailed(scanID: Int64, error: String)
    case scanThrottled(scanID: Int64, retryAfterSeconds: Int)
    case connected(connGen: Int64)
    case connectFailed(connGen: Int64, error: String)
    case discovered(connGen: Int64)
    case discoveryFailed(connGen: Int64, error: String)
    /// Android started bonding an unbonded ring on its own during our connection/discovery.
    /// Kotlin did not confirm it and immediately closed the GATT connection.
    case unexpectedBonding(connGen: Int64)
    case writeCompleted(connGen: Int64, opID: Int64, error: String?)
    case disconnected(connGen: Int64, reason: String?)
    case bluetoothStateChanged(isOn: Bool)
    case permissionRevoked
}

/// Notification channel delivered over the binary JNI fast path (`nativeOnRadioPacket`).
public enum RadioPacketChannel: Int32, Equatable, Sendable {
    case uart = 0
    case v2 = 1
}

/// Pure-Swift abstraction over Kotlin's radio-only BLE layer.
///
/// Threading contract (deadlock-free lock order):
/// - Every method below is invoked from `AndroidRingLink`'s serial queue (`raavu.android.ringlink`).
/// - Kotlin implementations acquire only their brief leaf `bleGattLock` and NEVER wait on Swift.
/// - `write(...)` is called right after Swift evaluates `GuardedWrite`'s `onlyIf` check (once any
///   previous radio op has finished), and Kotlin issues `BluetoothGatt.writeCharacteristic(...)`
///   inline in the same call without posting to another executor.
/// - Kotlin callbacks enter Swift via non-blocking `queue.async` onto `raavu.android.ringlink`.
/// - `timeoutMs` passes Swift's timeout budget so Kotlin never times out earlier than Swift.
public protocol AndroidRadioTransport: AnyObject, Sendable {
    func queryState() -> RadioStateSnapshot
    func startScan(scanID: Int64) -> String?
    func stopScan(scanID: Int64)
    func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String?
    func discover(connGen: Int64, timeoutMs: Int64) -> String?
    func write(
        connGen: Int64,
        opID: Int64,
        characteristicUUID: String,
        writeKind: WriteKind,
        bytes: [UInt8],
        timeoutMs: Int64
    ) -> String?
    func disconnect(connGen: Int64)
}

/// Last completed/partial whole sync summary kept in Android's atomic state store
/// (mirrors `RingSyncModel.LastSync` in `ios/RingDiary/RingDiary/RingSyncModel.swift`).
public struct StoredLastSync: Codable, Equatable, Sendable {
    public var atUnixSeconds: Double
    public var battery: Int?
    public var batteryAtUnixSeconds: Double?
    public var rows: Int

    public init(atUnixSeconds: Double, battery: Int?, batteryAtUnixSeconds: Double?, rows: Int) {
        self.atUnixSeconds = atUnixSeconds
        self.battery = battery
        self.batteryAtUnixSeconds = batteryAtUnixSeconds
        self.rows = rows
    }
}

/// Candidate row formatted in Swift using `RingDiaryCore.RingWording` and `FirstSetup`.
/// Never carries any ring address (`RingPin.address` stays strictly in private state storage).
public struct SyncCandidateSnapshot: Codable, Equatable, Sendable {
    public var peripheralID: String
    public var displayName: String
    public var rssi: Int
    public var pairedToThisPhone: Bool
    public var subtitle: String?
    public var isChosenRing: Bool?
    public var needsConfirmation: Bool
    public var mustBeAlone: Bool
    public var looksTheSameNote: String?
    public var modelNote: String?

    public init(
        peripheralID: String,
        displayName: String,
        rssi: Int,
        pairedToThisPhone: Bool,
        subtitle: String?,
        isChosenRing: Bool?,
        needsConfirmation: Bool,
        mustBeAlone: Bool,
        looksTheSameNote: String? = nil,
        modelNote: String? = nil
    ) {
        self.peripheralID = peripheralID
        self.displayName = displayName
        self.rssi = rssi
        self.pairedToThisPhone = pairedToThisPhone
        self.subtitle = subtitle
        self.isChosenRing = isChosenRing
        self.needsConfirmation = needsConfirmation
        self.mustBeAlone = mustBeAlone
        self.looksTheSameNote = looksTheSameNote
        self.modelNote = modelNote
    }
}

/// One selectable heart-rate logging interval option formatted by `RingLoggingPreferences`.
public struct LoggingIntervalOption: Codable, Equatable, Sendable {
    public var minutes: Int
    public var label: String
    public var description: String

    public init(minutes: Int, label: String, description: String) {
        self.minutes = minutes
        self.label = label
        self.description = description
    }
}

/// Battery header data formatted in Swift (`RingScreen.swift` + `BatteryReadingDisplay` + `BatteryWording`)
/// so Kotlin renders the Ring tab status card with zero battery math or formatting of its own.
public struct RingBatteryPayload: Codable, Equatable, Sendable {
    public var hasReadings: Bool
    public var emptyMessage: String
    public var levelLabel: String
    public var levelValue: String
    public var levelUnit: String
    public var batterySymbol: String?
    public var drainLabel: String
    public var drainValue: String
    public var drainUnit: String
    public var timeLeftLabel: String
    public var timeLeftValue: String
    public var timeLeftUnit: String
    public var projectionLine: String?
    public var warn: Bool
    public var chargeSoonLabel: String
    public var lastSyncedText: String
    /// `true` when backed by a live database read (with drain/projection), `false` when built
    /// from an empty/transient fallback (`first_sync_running`, `cannot_open_data`, etc.).
    public var fromDatabase: Bool

    public init(
        hasReadings: Bool,
        emptyMessage: String,
        levelLabel: String,
        levelValue: String,
        levelUnit: String,
        batterySymbol: String?,
        drainLabel: String,
        drainValue: String,
        drainUnit: String,
        timeLeftLabel: String,
        timeLeftValue: String,
        timeLeftUnit: String,
        projectionLine: String?,
        warn: Bool,
        chargeSoonLabel: String,
        lastSyncedText: String = "Not synced from this phone yet",
        fromDatabase: Bool = true
    ) {
        self.hasReadings = hasReadings
        self.emptyMessage = emptyMessage
        self.levelLabel = levelLabel
        self.levelValue = levelValue
        self.levelUnit = levelUnit
        self.batterySymbol = batterySymbol
        self.drainLabel = drainLabel
        self.drainValue = drainValue
        self.drainUnit = drainUnit
        self.timeLeftLabel = timeLeftLabel
        self.timeLeftValue = timeLeftValue
        self.timeLeftUnit = timeLeftUnit
        self.projectionLine = projectionLine
        self.warn = warn
        self.chargeSoonLabel = chargeSoonLabel
        self.lastSyncedText = lastSyncedText
        self.fromDatabase = fromDatabase
    }
}

/// Immutable UI snapshot returned from Swift to Kotlin so Kotlin keeps zero wording,
/// scoring, decoding, or sync-policy rules of its own. Never carries any ring address.
public struct SyncStatusSnapshot: Codable, Equatable, Sendable {
    /// Strictly increasing process-wide revision assigned under `AndroidSyncController`'s lock.
    /// Hosts and UI drop any snapshot whose `revision` is older than what they already hold.
    public var revision: Int64
    public var hasRing: Bool
    public var ringName: String?
    public var pairedToThisPhone: Bool
    public var isFinding: Bool
    public var connectingToName: String?
    public var connectingMessage: String?
    public var isSyncing: Bool
    public var syncFraction: Double?
    public var syncStageLabel: String?
    public var syncProblemCode: String?
    public var syncProblemText: String?
    public var searched: Bool
    public var nothingFoundText: String?
    public var tapYourRingText: String
    public var candidates: [SyncCandidateSnapshot]
    public var confirmingPeripheralID: String?
    public var confirmTitle: String?
    public var confirmMessage: String?
    public var confirmActionLabel: String?
    public var choiceMessage: String?
    public var message: String?
    public var lastSync: StoredLastSync?
    public var loggingSummary: String?
    public var loggingIsOn: Bool?
    public var loggingPrefs: RingLoggingPreferences
    public var hasData: Bool
    public var dataGeneration: Int
    public var pretendRingEnabled: Bool
    // Part 3b Ring screen wording fields formatted in Swift (`RingScreen.swift` + `RingSettingsSection.swift`).
    public var canSync: Bool
    public var showsSyncProblem: Bool
    public var pairedToThisPhoneText: String
    public var sameNamesNote: String?
    public var lastSyncedText: String
    public var readingsReceivedText: String
    public var loggingButtonLabel: String
    public var loggingNotReadText: String
    public var loggingConfirmTitle: String
    public var loggingConfirmMessage: String
    public var loggingIntervalLabel: String
    public var loggingIntervalDescription: String
    public var loggingIntervalChoices: [LoggingIntervalOption]
    public var loggingSettingsNote: String
    public var footerText: String
    public var wakeCopyMatchesSettings: Bool

    public init(
        revision: Int64 = 0,
        hasRing: Bool,
        ringName: String?,
        pairedToThisPhone: Bool,
        isFinding: Bool,
        connectingToName: String?,
        connectingMessage: String? = nil,
        isSyncing: Bool,
        syncFraction: Double?,
        syncStageLabel: String?,
        syncProblemCode: String?,
        syncProblemText: String?,
        searched: Bool,
        nothingFoundText: String? = nil,
        tapYourRingText: String = "",
        candidates: [SyncCandidateSnapshot],
        confirmingPeripheralID: String?,
        confirmTitle: String?,
        confirmMessage: String?,
        confirmActionLabel: String?,
        choiceMessage: String?,
        message: String?,
        lastSync: StoredLastSync?,
        loggingSummary: String?,
        loggingIsOn: Bool?,
        loggingPrefs: RingLoggingPreferences,
        hasData: Bool,
        dataGeneration: Int = 0,
        pretendRingEnabled: Bool,
        canSync: Bool = false,
        showsSyncProblem: Bool = false,
        pairedToThisPhoneText: String = AndroidWording.pairedToThisPhone,
        sameNamesNote: String? = nil,
        lastSyncedText: String = "Not synced from this phone yet",
        readingsReceivedText: String = "–",
        loggingButtonLabel: String = "Turn on overnight logging",
        loggingNotReadText: String = "Not read yet. Sync now to see it.",
        loggingConfirmTitle: String = AndroidWording.loggingConfirmTitle,
        loggingConfirmMessage: String = RingLoggingPreferences.standard.confirmationMessage,
        loggingIntervalLabel: String = RingLoggingPreferences.intervalShortLabel(RingLoggingPreferences.defaultHRInterval),
        loggingIntervalDescription: String = RingLoggingPreferences.intervalDescription(RingLoggingPreferences.defaultHRInterval),
        loggingIntervalChoices: [LoggingIntervalOption] = RingLoggingPreferences.hrIntervalChoices.map {
            LoggingIntervalOption(
                minutes: $0,
                label: RingLoggingPreferences.intervalShortLabel($0),
                description: RingLoggingPreferences.intervalDescription($0)
            )
        },
        loggingSettingsNote: String = AndroidWording.loggingSettingsNote,
        footerText: String = AndroidWording.ringFooter,
        wakeCopyMatchesSettings: Bool = true
    ) {
        self.revision = revision
        self.hasRing = hasRing
        self.ringName = ringName
        self.pairedToThisPhone = pairedToThisPhone
        self.isFinding = isFinding
        self.connectingToName = connectingToName
        self.connectingMessage = connectingMessage
        self.isSyncing = isSyncing
        self.syncFraction = syncFraction
        self.syncStageLabel = syncStageLabel
        self.syncProblemCode = syncProblemCode
        self.syncProblemText = syncProblemText
        self.searched = searched
        self.nothingFoundText = nothingFoundText
        self.tapYourRingText = tapYourRingText
        self.candidates = candidates
        self.confirmingPeripheralID = confirmingPeripheralID
        self.confirmTitle = confirmTitle
        self.confirmMessage = confirmMessage
        self.confirmActionLabel = confirmActionLabel
        self.choiceMessage = choiceMessage
        self.message = message
        self.lastSync = lastSync
        self.loggingSummary = loggingSummary
        self.loggingIsOn = loggingIsOn
        self.loggingPrefs = loggingPrefs
        self.hasData = hasData
        self.dataGeneration = dataGeneration
        self.pretendRingEnabled = pretendRingEnabled
        self.canSync = canSync
        self.showsSyncProblem = showsSyncProblem
        self.pairedToThisPhoneText = pairedToThisPhoneText
        self.sameNamesNote = sameNamesNote
        self.lastSyncedText = lastSyncedText
        self.readingsReceivedText = readingsReceivedText
        self.loggingButtonLabel = loggingButtonLabel
        self.loggingNotReadText = loggingNotReadText
        self.loggingConfirmTitle = loggingConfirmTitle
        self.loggingConfirmMessage = loggingConfirmMessage
        self.loggingIntervalLabel = loggingIntervalLabel
        self.loggingIntervalDescription = loggingIntervalDescription
        self.loggingIntervalChoices = loggingIntervalChoices
        self.loggingSettingsNote = loggingSettingsNote
        self.footerText = footerText
        self.wakeCopyMatchesSettings = wakeCopyMatchesSettings
    }
}
