// RingProtocol: the ring's Bluetooth services and characteristics.
// Source of truth: docs/PROTOCOL.md §1 (transport) and §9 (advertising).
// These are protocol constants shared by every ring of this model. They name no particular device.

/// Service, characteristic and advertisement constants, as uppercase UUID strings
/// (the form `CBUUID(string:)` accepts).
///
/// PROTOCOL.md §1 writes each characteristic as a prefix under its service (`6E400002-…` under
/// `6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E`). The full characteristic UUIDs below complete that prefix
/// with the rest of the service's UUID, as the "…" in the table indicates.
public enum RingBLE {
    /// The UART service: 16-byte commands and replies (§1, §2).
    public static let uartService = "6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E"
    /// Host → ring, write without response: 16-byte commands.
    public static let uartWrite = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
    /// Ring → host, notify: 16-byte replies and unsolicited events.
    public static let uartNotify = "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"

    /// The V2 ("big data") service (§1, §3).
    public static let v2Service = "DE5BF728-D711-4E47-AF26-65E3012A5DC7"
    /// Host → ring, write: big-data requests.
    public static let v2Write = "DE5BF72A-D711-4E47-AF26-65E3012A5DC7"
    /// Ring → host, notify: big-data replies, possibly split across notifications.
    public static let v2Notify = "DE5BF729-D711-4E47-AF26-65E3012A5DC7"

    /// Device Information service and its two read-only strings (§1).
    public static let deviceInformationService = "180A"
    public static let hardwareRevision = "2A27"
    public static let firmwareRevision = "2A26"

    /// The services the app discovers, and no others. Discovering every service can make macOS bond
    /// the ring as a mouse (§1, §9), so the app always passes this list.
    public static let servicesToDiscover = [uartService, v2Service, deviceInformationService]

    /// Advertisement (§9): the 16-bit service UUID, the manufacturer company id and the first bytes of
    /// the manufacturer data (the device address follows them).
    public static let advertisedService = "FEE7"
    public static let manufacturerCompanyID: UInt16 = 0x1234
    public static let manufacturerDataPrefix: [UInt8] = [0xFE, 0xE7]
}

/// How the host writes to a characteristic.
public enum WriteKind: Sendable {
    case withoutResponse
    case withResponse
}

/// The characteristics RingKit knows about.
public enum RingCharacteristic: String, CaseIterable, Hashable, Sendable {
    case uartWrite, uartNotify, v2Write, v2Notify, hardwareRevision, firmwareRevision

    /// The characteristic's UUID string.
    public var uuid: String {
        switch self {
        case .uartWrite: return RingBLE.uartWrite
        case .uartNotify: return RingBLE.uartNotify
        case .v2Write: return RingBLE.v2Write
        case .v2Notify: return RingBLE.v2Notify
        case .hardwareRevision: return RingBLE.hardwareRevision
        case .firmwareRevision: return RingBLE.firmwareRevision
        }
    }

    /// The UUID string of the service that holds it.
    public var service: String {
        switch self {
        case .uartWrite, .uartNotify: return RingBLE.uartService
        case .v2Write, .v2Notify: return RingBLE.v2Service
        case .hardwareRevision, .firmwareRevision: return RingBLE.deviceInformationService
        }
    }

    /// How the host writes to it, or nil when the host never writes to it.
    /// §1: the UART command characteristic is "write without response"; the V2 one is "write".
    public var writeKind: WriteKind? {
        switch self {
        case .uartWrite: return .withoutResponse
        case .v2Write: return .withResponse
        default: return nil
        }
    }

    /// Whether `uuidString` names this characteristic (case-insensitive, full UUID).
    public func matches(uuidString: String) -> Bool {
        uuidString.uppercased() == uuid
    }
}
