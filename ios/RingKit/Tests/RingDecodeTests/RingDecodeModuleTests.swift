// RingDecodeTests: small checks of the module's pieces. The parity checks are in RingDecodeGoldenTests.
// Source of truth: parsers.py, with docs/PARSER-INTERFACE.md and docs/DECODER-NOTES.md.
import Foundation
import RingTime
import XCTest
@testable import RingDecode

final class RingDecodeModuleTests: XCTestCase {
    let day = RingDay(year: 2024, month: 3, day: 10)!

    func testStagesConstant() {
        XCTAssertEqual(RingDecoder.stages, [0x02: "light", 0x03: "deep", 0x04: "rem", 0x05: "awake"])
        XCTAssertEqual(RingDecoder.hexLabel(0x0A), "0x0A")
        XCTAssertEqual(RingDecoder.hexLabel(0xFF), "0xFF")
        XCTAssertEqual(RingDecoder.hexLabel(0x00), "0x00")
    }

    func testByteViewNeverTraps() {
        let view = ByteView([1, 2, 3])
        XCTAssertEqual(view[0], 1)
        XCTAssertNil(view[3])
        XCTAssertNil(view[-1])
        XCTAssertNil(view[Int.max])
        XCTAssertNil(view[Int.min])
        XCTAssertEqual(view.u16le(at: 1), 0x0302)
        XCTAssertNil(view.u16le(at: 2))
        XCTAssertNil(view.u16le(at: -1))
        XCTAssertNil(view.u16le(at: Int.max))
        XCTAssertEqual(view.slice(1, 99), [2, 3])
        XCTAssertEqual(view.slice(5, 9), [])
        XCTAssertEqual(view.slice(2, 1), [])
        XCTAssertEqual(view.slice(Int.min, Int.max), [1, 2, 3])
        XCTAssertNil(ByteView([UInt8]()).u16le(at: 0))
        XCTAssertNil(view.firstIndex(of: 9, from: 0))
        XCTAssertEqual(view.firstIndex(of: 3, from: -5), 2)
        XCTAssertNil(view.firstIndex(of: 1, from: Int.max))

        // A Data slice keeps its parent's indexes; the view reads it from 0.
        let parent = Data([9, 9, 7, 8])
        XCTAssertEqual(ByteView(parent[2...])[0], 7)
    }

    func testTemperatureRoundingMatchesPython() {
        // round(v / 10 + 20, 1) for a few values; the golden sweep covers all 255.
        XCTAssertEqual(RingDecoder.celsius(1), 20.1)
        XCTAssertEqual(RingDecoder.celsius(121), 32.1)
        XCTAssertEqual(RingDecoder.celsius(255), 45.5)
        XCTAssertEqual(RingDecoder.celsius(3), 20.3)
    }

    func testSpO2HalvesGoToEven() {
        func frame(_ low: UInt8, _ high: UInt8) -> Data { Data([0xBC, 0x2A, 3, 0, 0, 0, 1, low, high]) }
        XCTAssertEqual(RingDecoder.spo2(frame(96, 97), now: day).first?.value, 96)   // 96.5 -> 96
        XCTAssertEqual(RingDecoder.spo2(frame(97, 98), now: day).first?.value, 98)   // 97.5 -> 98
        XCTAssertEqual(RingDecoder.spo2(frame(95, 97), now: day).first?.time.iso, "2024-03-09T00:00")
    }

    func testPrefErrors() {
        XCTAssertThrowsError(try RingDecoder.pref(Data([0x96, 1, 1, 1]))) {
            XCTAssertEqual($0 as? PrefDecodeError, .notASettingsReply)
        }
        XCTAssertThrowsError(try RingDecoder.pref(Data([0x16, 1, 1]))) {
            XCTAssertEqual($0 as? PrefDecodeError, .tooShort)
        }
        XCTAssertEqual(try RingDecoder.pref(Data([0x2C, 1, 1])), PrefReading(kind: .spo2, enabled: true, intervalMinutes: nil))
        XCTAssertEqual(try RingDecoder.pref(Data([0x16, 1, 1, 30, 5])),
                       PrefReading(kind: .heartRate, enabled: true, intervalMinutes: 30))
        XCTAssertEqual(PrefKind.allCases.map(\.rawValue), ["heart_rate", "spo2", "stress", "hrv", "temperature"])
    }

    func testWallMinuteConveniencesUseOnlyTheDay() {
        let packets = [Data([0x37, 1, 0x1E, 50] + [UInt8](repeating: 0, count: 12))]
        let late = WallMinute(day: day, hour: 23, minute: 59)!
        XCTAssertEqual(RingDecoder.stress(packets, day: late), RingDecoder.stress(packets, day: day))
        XCTAssertEqual(RingDecoder.stress(packets, day: day).map(\.time.iso), ["2024-03-10T00:00"])
    }
}
