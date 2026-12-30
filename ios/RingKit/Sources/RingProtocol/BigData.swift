// RingProtocol: V2 "big data" frames and their reassembly from notifications.
// Source of truth: docs/PROTOCOL.md §3 (framing) and §7 (the three requests).
import Foundation

/// The V2 data types (§3).
public enum BigDataType: UInt8, CaseIterable, Hashable, Sendable {
    case temperature = 0x25
    case sleep = 0x27
    case spo2 = 0x2A

    /// The one-byte request payload (§7): `FF` for SpO2 and sleep, `02` for temperature.
    var requestPayload: [UInt8] {
        switch self {
        case .spo2, .sleep: return [0xFF]
        case .temperature: return [0x02]
        }
    }

    /// The length of one day block in the payload: days_ago, then the day's values. Temperature (§7.2):
    /// days_ago, a parameter byte and 24 (hh:00, hh:30) pairs, 50 bytes. SpO2 (§7.1): days_ago and 24
    /// hourly (min, max) pairs, 49 bytes. Sleep (§7.3) has no fixed block; 0 there.
    var dayBlockLength: Int {
        switch self {
        case .temperature: return 50
        case .spo2: return 49
        case .sleep: return 0
        }
    }
}

/// Why bytes are not one valid V2 frame.
public enum BigDataError: Error, Hashable, Sendable {
    /// Fewer than the 6 header bytes.
    case tooShort(Int)
    /// Byte 0 is not 0xBC.
    case badMarker(UInt8)
    /// The header declares `declared` payload bytes but `available` follow it.
    case lengthMismatch(declared: Int, available: Int)
    /// The CRC-16/MODBUS in bytes 4–5 does not match the payload.
    case badCRC(typeByte: UInt8, declared: UInt16, computed: UInt16)
}

/// One V2 frame (§3): `BC`, data type, payload length (u16 LE), CRC-16/MODBUS of the payload (u16 LE),
/// payload. A value of this type always has a matching length and CRC.
public struct BigDataFrame: Hashable, Sendable, CustomStringConvertible {
    public static let marker: UInt8 = 0xBC
    public static let headerLength = 6
    public static let maxPayloadLength = 0xFFFF

    /// Byte 1 as received. Route replies by this byte, never by the last request (§3).
    public let typeByte: UInt8
    public let payload: [UInt8]

    /// The data type, or nil for a type byte PROTOCOL.md does not name.
    public var type: BigDataType? { BigDataType(rawValue: typeByte) }

    /// Checks exactly one whole frame: marker, length and CRC.
    public init(validating bytes: [UInt8]) throws {
        guard bytes.count >= BigDataFrame.headerLength else { throw BigDataError.tooShort(bytes.count) }
        guard bytes[0] == BigDataFrame.marker else { throw BigDataError.badMarker(bytes[0]) }
        let declared = Int(bytes[2]) | Int(bytes[3]) << 8
        let available = bytes.count - BigDataFrame.headerLength
        guard declared == available else {
            throw BigDataError.lengthMismatch(declared: declared, available: available)
        }
        let payload = Array(bytes[BigDataFrame.headerLength..<bytes.count])
        let declaredCRC = UInt16(bytes[4]) | UInt16(bytes[5]) << 8
        let computedCRC = RingChecksum.crc16Modbus(payload)
        guard declaredCRC == computedCRC else {
            throw BigDataError.badCRC(typeByte: bytes[1], declared: declaredCRC, computed: computedCRC)
        }
        self.typeByte = bytes[1]
        self.payload = payload
    }

    /// An outgoing frame. Internal: only `RingCommand.encoded()` builds frames to send.
    init(typeByte: UInt8, payload: [UInt8]) throws {
        guard payload.count <= BigDataFrame.maxPayloadLength else {
            throw RingProtocolError.payloadTooLong(payload.count)
        }
        self.typeByte = typeByte
        self.payload = payload
    }

    /// The CRC-16/MODBUS of the payload.
    public var crc: UInt16 { RingChecksum.crc16Modbus(payload) }

    /// The whole frame: header and payload.
    public var bytes: [UInt8] {
        [BigDataFrame.marker, typeByte] + LittleEndian.bytes(UInt16(truncatingIfNeeded: payload.count))
            + LittleEndian.bytes(crc) + payload
    }

    public var description: String { RingHex.string(bytes) }
}

/// What the reassembler produced from the notifications so far.
public enum BigDataEvent: Hashable, Sendable {
    /// A whole frame with a correct CRC.
    case frame(BigDataFrame)
    /// A whole frame whose CRC did not match. Its bytes are dropped; the data must be requested again.
    case corruptFrame(typeByte: UInt8, declaredCRC: UInt16, computedCRC: UInt16)
    /// Bytes that could not start a frame (no 0xBC marker), dropped.
    case discarded(byteCount: Int)
}

/// Turns V2 notifications into frames (§3).
///
/// Notifications are concatenated in arrival order. A frame is complete once 6 + N bytes have
/// arrived; any further bytes start a new frame, which again begins with 0xBC. Bytes that do not
/// begin with 0xBC are dropped up to the next 0xBC (PROTOCOL.md does not describe stray bytes; dropping
/// them and reporting `.discarded` is the conservative choice, since nothing in them can be checked).
///
/// The sync engine calls `reset()` when it connects and when a V2 request times out, so a damaged
/// length field can never hold back later frames.
public struct BigDataReassembler: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    /// Bytes received that are not yet part of a whole frame.
    public var pendingByteCount: Int { buffer.count }

    /// Whether part of a frame has arrived and the rest has not.
    public var isMidFrame: Bool { !buffer.isEmpty }

    /// Drops any partial frame.
    public mutating func reset() { buffer.removeAll() }

    /// Adds one notification and returns every frame (or problem) it completes, in order.
    public mutating func append(_ chunk: Data) -> [BigDataEvent] {
        append([UInt8](chunk))
    }

    /// Adds one notification and returns every frame (or problem) it completes, in order.
    public mutating func append(_ chunk: [UInt8]) -> [BigDataEvent] {
        buffer.append(contentsOf: chunk)
        var events: [BigDataEvent] = []
        while !buffer.isEmpty {
            if buffer[0] != BigDataFrame.marker {
                let skip = buffer.firstIndex(of: BigDataFrame.marker) ?? buffer.count
                buffer.removeFirst(skip)
                events.append(.discarded(byteCount: skip))
                continue
            }
            guard buffer.count >= BigDataFrame.headerLength else { break }
            let declared = Int(buffer[2]) | Int(buffer[3]) << 8
            let total = BigDataFrame.headerLength + declared
            guard buffer.count >= total else { break }
            let frameBytes = Array(buffer[0..<total])
            buffer.removeFirst(total)
            do {
                let frame = try BigDataFrame(validating: frameBytes)
                events.append(.frame(frame))
            } catch BigDataError.badCRC(let typeByte, let declaredCRC, let computedCRC) {
                events.append(.corruptFrame(typeByte: typeByte, declaredCRC: declaredCRC, computedCRC: computedCRC))
            } catch {
                // Unreachable: the marker and the length were checked above. Report the bytes as dropped.
                events.append(.discarded(byteCount: total))
            }
        }
        return events
    }
}
