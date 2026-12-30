// RingProtocolTests: the 16-byte UART packet.
// Source of truth: docs/PROTOCOL.md §2. Hand-made packets only.
import Foundation
import XCTest
@testable import RingProtocol

final class PacketTests: XCTestCase {
    func testChecksumKeepsTheLowEightBits() {
        XCTAssertEqual(RingChecksum.uart(bytes("03")), 0x03)
        XCTAssertEqual(RingChecksum.uart([UInt8](repeating: 0xFF, count: 15)), 0xF1)   // 15 × 255 = 0xEF1
        // Byte 15 (the checksum itself) and anything later are not summed.
        XCTAssertEqual(RingChecksum.uart([UInt8](repeating: 0x01, count: 20)), 15)
        XCTAssertEqual(RingChecksum.uart([]), 0)
    }

    func testValidPacket() throws {
        let p = try RingPacket(validating: bytes("43 03 0F 00 5F 01 00 00 00 00 00 00 00 00 00 B5"))
        XCTAssertEqual(p.id, 0x43)
        XCTAssertEqual(p.commandID, 0x43)
        XCTAssertFalse(p.isErrorReply)
        XCTAssertFalse(p.isUnsolicited)
        XCTAssertEqual(p.payload, bytes("03 0F 00 5F 01 00 00 00 00 00 00 00 00 00"))
        XCTAssertEqual(p.hex, "43 03 0F 00 5F 01 00 00 00 00 00 00 00 00 00 B5")
        XCTAssertEqual(p.description, p.hex)
        XCTAssertEqual(try RingPacket(validating: Data(p.bytes)), p)
    }

    func testShortAndLongPacketsAreRejected() {
        for count in [0, 1, 15, 17, 20, 32] {
            let b = [UInt8](repeating: 0, count: count)
            XCTAssertThrowsError(try RingPacket(validating: b)) { error in
                XCTAssertEqual(error as? RingProtocolError, .wrongPacketLength(count))
            }
        }
        // A 15-byte packet whose last byte happens to equal the checksum of the rest is still short.
        XCTAssertThrowsError(try RingPacket(validating: Data(bytes("03 00 00 00 00 00 00 00 00 00 00 00 00 00 03"))))
    }

    func testBadChecksumIsRejected() {
        var b = packetBytes("03 55 01")
        b[15] = b[15] &+ 1
        XCTAssertThrowsError(try RingPacket(validating: b)) { error in
            XCTAssertEqual(error as? RingProtocolError, .badChecksum(expected: 0x59, found: 0x5A))
        }
        // A flipped payload bit is caught too.
        var c = packetBytes("15 01 02 03")
        c[9] ^= 0x10
        XCTAssertThrowsError(try RingPacket(validating: c))
    }

    func testErrorReplyHasTheHighBitSet() {
        let p = packet("C3")
        XCTAssertTrue(p.isErrorReply)
        XCTAssertEqual(p.commandID, 0x43)
        XCTAssertEqual(p.id, 0xC3)
        XCTAssertTrue(packet("83").isErrorReply)
        XCTAssertFalse(packet("73 0C 50").isErrorReply)
    }

    func testByteAccessNeverTraps() {
        let p = packet("15 01 78 56 34 12")
        XCTAssertEqual(p.byte(-1), 0)
        XCTAssertEqual(p.byte(16), 0)
        XCTAssertEqual(p.byte(Int.max), 0)
        XCTAssertEqual(p.byte(2), 0x78)
        XCTAssertEqual(p.byte(15), p.bytes[15])
    }

    func testUnsolicitedIds() {
        XCTAssertTrue(packet("73 01").isUnsolicited)
        XCTAssertTrue(packet("2F F4").isUnsolicited)
        XCTAssertTrue(packet("02 01").isUnsolicited)
        XCTAssertFalse(packet("03 50").isUnsolicited)
    }

    func testOutgoingPacketsArePaddedAndSummed() throws {
        let p = try RingPacket(id: 0x69, payload: [0x03, 0x25])
        XCTAssertEqual(p.hex, "69 03 25 00 00 00 00 00 00 00 00 00 00 00 00 91")
        XCTAssertEqual(try RingPacket(id: 0x01, payload: [UInt8](repeating: 0x11, count: 14)).bytes.count, 16)
        XCTAssertThrowsError(try RingPacket(id: 0x01, payload: [UInt8](repeating: 0, count: 15))) { error in
            XCTAssertEqual(error as? RingProtocolError, .payloadTooLong(15))
        }
    }

    func testHexText() {
        XCTAssertEqual(RingHex.string([0x00, 0xAB, 0x0F]), "00 AB 0F")
        XCTAssertEqual(RingHex.string([0xBC, 0x25], separator: ""), "BC25")
        XCTAssertEqual(RingHex.bytes("bc 25 01"), [0xBC, 0x25, 0x01])
        XCTAssertEqual(RingHex.bytes("BC2501"), [0xBC, 0x25, 0x01])
        XCTAssertEqual(RingHex.bytes(""), [])
        XCTAssertNil(RingHex.bytes("BC 2"))
        XCTAssertNil(RingHex.bytes("ZZ"))
    }
}
