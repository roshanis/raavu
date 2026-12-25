// RingGuard: modes, the two writable characteristics, the context a verdict needs, and the verdict.
// Source of truth: ring_guard.py and the iPhone plan's "The guard" section; UUIDs from docs/PROTOCOL.md §1.
import RingTime

/// How much the guard lets through. Ordered: `.probe` < `.readOnly` < `.owner` < `.live`.
public enum GuardMode: Int, Comparable, CaseIterable, Sendable, CustomStringConvertible {
    /// Battery only (0x03). For first contact with a ring.
    case probe = 0
    /// History, battery, settings reads and the V2 history frames. No clock set (0x01), no settings
    /// writes, no live readings (0x69).
    case readOnly = 1
    /// Everything the Mac sends today except live readings: adds the clock set (after the history pull)
    /// and the recorded settings writes.
    case owner = 2
    /// The owner set plus live readings (0x69 start).
    case live = 3

    public static func < (lhs: GuardMode, rhs: GuardMode) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String {
        switch self {
        case .probe: return "probe"
        case .readOnly: return "read-only"
        case .owner: return "owner"
        case .live: return "live"
        }
    }
}

/// The only two characteristics anything may be written to (docs/PROTOCOL.md §1).
public enum GuardCharacteristic: Sendable, Equatable, CaseIterable {
    /// UART RX `6E400002`: 16-byte commands, write without response.
    case uartWrite
    /// V2 `DE5BF72A`: the big-data history requests.
    case v2Write

    /// The tail every characteristic of each service shares (docs/PROTOCOL.md §1: the UART service is
    /// `6E40FFF0-…`, the V2 service `DE5BF728-…`; their characteristics differ only in the first part).
    static let uartBase = "-B5A3-F393-E0A9-E50E24DCCA9E"
    static let v2Base = "-D711-4E47-AF26-65E3012A5DC7"

    /// The full 128-bit UUID text, upper case, as CoreBluetooth's `CBUUID.uuidString` gives it.
    public var uuidString: String {
        switch self {
        case .uartWrite: return "6E400002" + GuardCharacteristic.uartBase
        case .v2Write: return "DE5BF72A" + GuardCharacteristic.v2Base
        }
    }

    /// The characteristic with exactly this full UUID (any letter case), or nil for every other one,
    /// including the UART notify `6E400003`, the V2 notify `DE5BF729` and short or partial forms.
    public init?(uuidString text: String) {
        let upper = text.uppercased()   // the standard library's, independent of the device's locale
        guard let match = GuardCharacteristic.allCases.first(where: { $0.uuidString == upper }) else { return nil }
        self = match
    }
}

/// What the guard needs to know besides the packet.
public struct GuardContext: Sendable, Equatable {
    /// The mode this build of the app was approved for.
    public var buildMode: GuardMode
    /// The mode the owner's marker allows right now. Lowering the marker lowers the guard at once.
    public var markerMode: GuardMode
    /// The host's naive wall clock now (local wall time, the clock the ring is set to).
    public var hostNow: WallSecond
    /// True once this sync has pulled the history. The clock set (0x01) is refused before that.
    public var historyPulled: Bool

    public init(buildMode: GuardMode, markerMode: GuardMode, hostNow: WallSecond, historyPulled: Bool = false) {
        self.buildMode = buildMode
        self.markerMode = markerMode
        self.hostNow = hostNow
        self.historyPulled = historyPulled
    }

    /// `min(buildMode, markerMode)`: the guard never lets through more than either allows.
    public var effectiveMode: GuardMode { min(buildMode, markerMode) }
}

/// Why a packet was refused.
public struct GuardRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, CaseIterable, Sendable {
        /// Not the UART write or the V2 write characteristic.
        case characteristic
        /// A UART packet that is not exactly 16 bytes.
        case length
        /// Byte 15 is not the sum of bytes 0-14 (low 8 bits).
        case checksum
        /// A command id that is never sent (0x08 power off, 0xFF factory reset, ...).
        case forbiddenCommand
        /// A command id (or V2 frame) not on the allow-list.
        case notOnAllowList
        /// A settings delete operation.
        case settingsDelete
        /// The payload is not one of the exact recorded shapes for its command.
        case payloadShape
        /// The command is not allowed in the effective mode.
        case mode
        /// A clock set before this sync pulled the history.
        case needsHistoryFirst
        /// A clock set more than 2 minutes away from the host's clock.
        case clockOutOfRange
        /// A heart-rate log request for a day outside the last 8 days.
        case dayOutOfRange
    }

    public let kind: Kind
    /// A short reason for the transmit log. Never contains packet bytes beyond the command id.
    public let reason: String

    public init(_ kind: Kind, _ reason: String) {
        self.kind = kind
        self.reason = reason
    }

    public var description: String { reason }
}

/// The guard's answer.
public enum GuardVerdict: Equatable, Sendable {
    case allow
    case refuse(GuardRefusal)

    public var isAllowed: Bool { self == .allow }

    public var refusal: GuardRefusal? {
        if case .refuse(let refusal) = self { return refusal }
        return nil
    }
}
