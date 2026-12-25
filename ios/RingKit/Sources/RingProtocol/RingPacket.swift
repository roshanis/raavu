// RingProtocol: the 16-byte UART packet.
// Source of truth: docs/PROTOCOL.md §2 (framing), §5–§8 (command ids).
import Foundation

/// Why bytes were not accepted, or why a command could not be encoded.
public enum RingProtocolError: Error, Hashable, Sendable {
    /// A UART packet must be exactly 16 bytes (§2).
    case wrongPacketLength(Int)
    /// Byte 15 does not equal the sum of bytes 0–14 & 0xFF (§2).
    case badChecksum(expected: UInt8, found: UInt8)
    /// More than 14 payload bytes for a UART packet, or more than 65535 for a V2 frame.
    case payloadTooLong(Int)
    /// A command argument outside what PROTOCOL.md allows (the text says which).
    case argumentOutOfRange(String)
}

/// Command ids used by RingKit (PROTOCOL.md §4–§8).
public enum RingCommandID {
    public static let setTime: UInt8 = 0x01
    public static let buttonEvent: UInt8 = 0x02
    public static let battery: UInt8 = 0x03
    public static let heartRateLog: UInt8 = 0x15
    public static let packetSize: UInt8 = 0x2F
    public static let stress: UInt8 = 0x37
    public static let hrv: UInt8 = 0x39
    public static let activity: UInt8 = 0x43
    public static let liveStart: UInt8 = 0x69
    public static let liveStop: UInt8 = 0x6A
    public static let deviceEvent: UInt8 = 0x73

    /// Ids RingKit never sends: power off (08) and factory reset (FF) from §8, and the others the
    /// project refuses (C9, CA, 7F, 80, 0F, 04, A1, and 1E, the live keep-alive). No `RingCommand`
    /// encodes to any of them.
    public static let neverSent: Set<UInt8> = [0x08, 0xFF, 0xC9, 0xCA, 0x7F, 0x80, 0x0F, 0x04, 0xA1, 0x1E]
}

/// One UART packet (§2): byte 0 the command id, bytes 1–14 the payload (unused bytes 0x00),
/// byte 15 the checksum. A value of this type always has 16 bytes and a correct checksum.
///
/// Incoming notifications become packets through `init(validating:)`. Outgoing packets are built only
/// inside RingProtocol, by `RingCommand.encoded()`.
public struct RingPacket: Hashable, Sendable, CustomStringConvertible {
    public static let length = 16
    public static let maxPayloadLength = 14

    /// All 16 bytes.
    public let bytes: [UInt8]

    /// Checks the length and the checksum of a received packet.
    public init(validating bytes: [UInt8]) throws {
        guard bytes.count == RingPacket.length else { throw RingProtocolError.wrongPacketLength(bytes.count) }
        let expected = RingChecksum.uart(bytes)
        guard bytes[15] == expected else {
            throw RingProtocolError.badChecksum(expected: expected, found: bytes[15])
        }
        self.bytes = bytes
    }

    /// Checks the length and the checksum of a received notification.
    public init(validating data: Data) throws {
        try self.init(validating: [UInt8](data))
    }

    /// An outgoing packet: `id`, the payload padded with 0x00, and the checksum.
    init(id: UInt8, payload: [UInt8]) throws {
        guard payload.count <= RingPacket.maxPayloadLength else {
            throw RingProtocolError.payloadTooLong(payload.count)
        }
        var bytes = [UInt8](repeating: 0, count: RingPacket.length)
        bytes[0] = id
        for (offset, byte) in payload.enumerated() { bytes[1 + offset] = byte }
        bytes[15] = RingChecksum.uart(bytes)
        self.bytes = bytes
    }

    /// Byte 0 as received.
    public var id: UInt8 { bytes[0] }

    /// Whether this is an error reply: the request's id with the high bit set (§2).
    public var isErrorReply: Bool { bytes[0] & 0x80 != 0 }

    /// The request id this packet answers: byte 0 without the error bit.
    public var commandID: UInt8 { bytes[0] & 0x7F }

    /// Bytes 1–14.
    public var payload: [UInt8] { Array(bytes[1...14]) }

    /// The byte at `offset` (0–15). Any other offset gives 0, like an unused byte, and never traps.
    public func byte(_ offset: Int) -> UInt8 {
        offset >= 0 && offset < bytes.count ? bytes[offset] : 0
    }

    /// The u16 LE at `offset` and `offset + 1`.
    public func u16LE(_ offset: Int) -> UInt16 {
        UInt16(byte(offset)) | UInt16(byte(offset + 1)) << 8
    }

    /// The u32 LE at `offset` ... `offset + 3`.
    public func u32LE(_ offset: Int) -> UInt32 {
        UInt32(byte(offset)) | UInt32(byte(offset + 1)) << 8 | UInt32(byte(offset + 2)) << 16
            | UInt32(byte(offset + 3)) << 24
    }

    /// Whether this is one of the unsolicited packets of §8 (device event 0x73, packet size 0x2F,
    /// button 0x02), which answer no request.
    public var isUnsolicited: Bool {
        id == RingCommandID.deviceEvent || id == RingCommandID.packetSize || id == RingCommandID.buttonEvent
    }

    public var hex: String { RingHex.string(bytes) }
    public var description: String { hex }
}
