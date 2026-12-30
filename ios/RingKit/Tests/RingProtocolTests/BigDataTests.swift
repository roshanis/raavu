// RingProtocolTests: V2 frames, CRC-16/MODBUS and reassembly.
// Source of truth: docs/PROTOCOL.md §3 and §7. Hand-made frames only.
import Foundation
import XCTest
@testable import RingProtocol

final class BigDataTests: XCTestCase {
    /// A frame built by hand: header, then payload.
    private func frameBytes(_ type: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let crc = RingChecksum.crc16Modbus(payload)
        return [0xBC, type, UInt8(payload.count & 0xFF), UInt8(payload.count >> 8), UInt8(crc & 0xFF), UInt8(crc >> 8)]
            + payload
    }

    func testCRC16Modbus() {
        XCTAssertEqual(RingChecksum.crc16Modbus(Array("123456789".utf8)), 0x4B37)   // the standard check value
        XCTAssertEqual(RingChecksum.crc16Modbus([]), 0xFFFF)
        XCTAssertEqual(RingChecksum.crc16Modbus([0xFF]), 0x00FF)    // §7: BC 2A 01 00 FF 00 FF
        XCTAssertEqual(RingChecksum.crc16Modbus([0x02]), 0x813E)    // §7: BC 25 01 00 3E 81 02
    }

    func testDocumentedRequestFramesParse() throws {
        let spo2 = try BigDataFrame(validating: bytes("BC 2A 01 00 FF 00 FF"))
        XCTAssertEqual(spo2.type, .spo2)
        XCTAssertEqual(spo2.payload, [0xFF])
        XCTAssertEqual(spo2.crc, 0x00FF)
        let temperature = try BigDataFrame(validating: bytes("BC 25 01 00 3E 81 02"))
        XCTAssertEqual(temperature.type, .temperature)
        XCTAssertEqual(temperature.bytes, bytes("BC 25 01 00 3E 81 02"))
        XCTAssertEqual(temperature.description, "BC 25 01 00 3E 81 02")
    }

    func testEmptyRepliesFromPROTOCOL() throws {
        // §7.1: an empty SpO2 reply has payload length 0.
        let spo2 = try BigDataFrame(validating: bytes("BC 2A 00 00 FF FF"))
        XCTAssertEqual(spo2.payload, [])
        // §7.3: an empty sleep reply is the 1-byte payload 00.
        let sleep = try BigDataFrame(validating: frameBytes(0x27, [0x00]))
        XCTAssertEqual(sleep.type, .sleep)
        XCTAssertEqual(sleep.payload, [0x00])
        // §7.2: the empty temperature reply observed was the 2-byte payload 00 1E.
        let temperature = try BigDataFrame(validating: frameBytes(0x25, [0x00, 0x1E]))
        XCTAssertEqual(temperature.payload, [0x00, 0x1E])
    }

    func testBadFramesAreRejected() {
        XCTAssertThrowsError(try BigDataFrame(validating: bytes("BC 2A 00 00 FF"))) {
            XCTAssertEqual($0 as? BigDataError, .tooShort(5))
        }
        XCTAssertThrowsError(try BigDataFrame(validating: [])) { XCTAssertEqual($0 as? BigDataError, .tooShort(0)) }
        XCTAssertThrowsError(try BigDataFrame(validating: bytes("BD 2A 01 00 FF 00 FF"))) {
            XCTAssertEqual($0 as? BigDataError, .badMarker(0xBD))
        }
        XCTAssertThrowsError(try BigDataFrame(validating: bytes("BC 2A 02 00 FF 00 FF"))) {
            XCTAssertEqual($0 as? BigDataError, .lengthMismatch(declared: 2, available: 1))
        }
        XCTAssertThrowsError(try BigDataFrame(validating: bytes("BC 2A 01 00 FF 00 FF 00"))) {
            XCTAssertEqual($0 as? BigDataError, .lengthMismatch(declared: 1, available: 2))
        }
        XCTAssertThrowsError(try BigDataFrame(validating: bytes("BC 2A 01 00 FF 00 FE"))) {
            XCTAssertEqual($0 as? BigDataError, .badCRC(typeByte: 0x2A, declared: 0x00FF, computed: RingChecksum.crc16Modbus([0xFE])))
        }
        XCTAssertThrowsError(try BigDataFrame(validating: bytes("BC 25 01 00 81 3E 02"))) {   // CRC bytes swapped
            XCTAssertEqual($0 as? BigDataError, .badCRC(typeByte: 0x25, declared: 0x3E81, computed: 0x813E))
        }
    }

    func testUnknownTypeByteStillFrames() throws {
        let frame = try BigDataFrame(validating: frameBytes(0x31, [1, 2, 3]))
        XCTAssertNil(frame.type)
        XCTAssertEqual(frame.typeByte, 0x31)
    }

    func testLongPayloadLengthIsLittleEndian() throws {
        let payload = (0..<300).map { UInt8($0 % 251) }
        let b = frameBytes(0x27, payload)
        XCTAssertEqual(Array(b[2...3]), [0x2C, 0x01])
        XCTAssertEqual(try BigDataFrame(validating: b).payload, payload)
    }

    func testReassemblyOfASplitFrame() {
        let payload = (0..<50).map { UInt8($0) }
        let whole = frameBytes(0x2A, payload)
        var r = BigDataReassembler()
        XCTAssertEqual(r.append(Array(whole[0..<3])), [])           // header not complete
        XCTAssertTrue(r.isMidFrame)
        XCTAssertEqual(r.append(Array(whole[3..<20])), [])
        XCTAssertEqual(r.pendingByteCount, 20)
        let rest = Data(whole[20...])
        let events = r.append(rest)
        XCTAssertEqual(events, [.frame(try! BigDataFrame(validating: whole))])
        XCTAssertFalse(r.isMidFrame)
    }

    func testOneNotificationCanHoldSeveralFramesAndTheStartOfTheNext() throws {
        let a = frameBytes(0x27, [0x00])
        let b = frameBytes(0x25, [0x00, 0x1E])
        let c = frameBytes(0x2A, [1, 2, 3, 4])
        var r = BigDataReassembler()
        let chunk: [UInt8] = a + b + Array(c[0..<4])
        let first = r.append(chunk)
        XCTAssertEqual(first, [.frame(try BigDataFrame(validating: a)), .frame(try BigDataFrame(validating: b))])
        XCTAssertEqual(r.pendingByteCount, 4)
        XCTAssertEqual(r.append(Array(c[4...])), [.frame(try BigDataFrame(validating: c))])
    }

    func testCRCFailureIsReportedAndTheNextFrameStillParses() throws {
        var bad = frameBytes(0x27, [0x01, 0x02, 0x03])
        bad[7] ^= 0xFF
        let good = frameBytes(0x2A, [])
        var r = BigDataReassembler()
        let chunk: [UInt8] = bad + good
        let events = r.append(chunk)
        XCTAssertEqual(events, [
            .corruptFrame(typeByte: 0x27, declaredCRC: RingChecksum.crc16Modbus([0x01, 0x02, 0x03]),
                          computedCRC: RingChecksum.crc16Modbus([0x01, 0xFD, 0x03])),
            .frame(try BigDataFrame(validating: good)),
        ])
    }

    func testStrayBytesBeforeAFrameAreDiscarded() throws {
        let good = frameBytes(0x25, [0x00, 0x1E])
        var r = BigDataReassembler()
        let stray: [UInt8] = [0x01, 0x02]
        let strayThenFrame: [UInt8] = [0x03] + good
        XCTAssertEqual(r.append(stray), [.discarded(byteCount: 2)])
        XCTAssertEqual(r.append(strayThenFrame), [.discarded(byteCount: 1), .frame(try BigDataFrame(validating: good))])
        XCTAssertEqual(r.pendingByteCount, 0)
    }

    func testResetDropsAPartialFrame() throws {
        var r = BigDataReassembler()
        // A header that declares more bytes than will ever come.
        XCTAssertEqual(r.append(bytes("BC 27 FF FF 00 00 01 02")), [])
        XCTAssertTrue(r.isMidFrame)
        r.reset()
        XCTAssertFalse(r.isMidFrame)
        let good = frameBytes(0x27, [0x00])
        XCTAssertEqual(r.append(good), [.frame(try BigDataFrame(validating: good))])
    }

    func testEmptyNotificationDoesNothing() {
        var r = BigDataReassembler()
        XCTAssertEqual(r.append([UInt8]()), [])
        XCTAssertEqual(r.append(Data()), [])
    }
}
