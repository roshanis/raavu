// RingGuardTests: parity with the Mac's guard. Golden/guard-python.json holds what ring_guard.py's
// `_verdict` says about 256 command ids x a payload set (plus wrong lengths, bad checksums, the V2 frames
// and other characteristics). It is written by tools/make_guard_golden.py from synthetic packets only.
//
// Rule: every packet Python refuses, Swift refuses too. Swift may refuse more, but only for the planned
// tightenings listed in `plannedTightening` below. The golden is read from a path next to this file, so
// the package needs no resources declaration.
import Foundation
import XCTest
@testable import RingGuard
import RingTime

struct GuardGolden: Decodable {
    struct Case: Decodable {
        let channel: String
        let hex: String
        /// -1 = allowed by Python, otherwise an index into `reasons`.
        let reason: Int

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            channel = try row.decode(String.self)
            hex = try row.decode(String.self)
            reason = try row.decode(Int.self)
        }
    }

    let now: String
    let reasons: [String]
    let cases: [Case]

    static func load() throws -> GuardGolden {
        let primary = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Golden").appendingPathComponent("guard-python.json")
        let url: URL
        if FileManager.default.fileExists(atPath: primary.path) {
            url = primary
        } else if let root = ProcessInfo.processInfo.environment["RAAVU_TEST_ROOT"], !root.isEmpty {
            url = URL(fileURLWithPath: root).appendingPathComponent("ios/RingKit/Tests/RingGuardTests/Golden/guard-python.json")
        } else {
            url = primary
        }
        return try JSONDecoder().decode(GuardGolden.self, from: Data(contentsOf: url))
    }
}

final class GuardGoldenTests: XCTestCase {
    /// The characteristic each golden channel stands for.
    func characteristic(_ channel: String) -> String {
        switch channel {
        case "uart": return GuardCharacteristic.uartWrite.uuidString
        case "v2": return GuardCharacteristic.v2Write.uuidString
        case "notify": return uartNotifyUUID
        default: return "2A4D"
        }
    }

    /// The planned tightenings (the iPhone plan, "The guard"): the only reasons Swift may refuse a packet
    /// that Python allows today. Python checks 0x01, 0x03, 0x15, 0x37, 0x39 and 0x43 by id only, and allows the
    /// Mac tools' live start `69 01 00` and keep-alive `1E 33`; the settings commands (0x16, 0x2C, 0x36, 0x38, 0x3A) and the V2 frames are checked
    /// exactly by Python already, so there Swift must agree with Python both ways.
    func plannedTightening(_ cmd: UInt8, _ kind: GuardRefusal.Kind) -> Bool {
        switch (cmd, kind) {
        case (0x1E, .forbiddenCommand): return true                      // keep-alive refused
        case (0x43, .payloadShape): return true                          // 43 [0-6] 0F 00 5F 01
        case (0x39, .payloadShape): return true                          // 39 with u32 0..6
        case (0x37, .payloadShape), (0x03, .payloadShape): return true   // empty payload
        case (0x15, .payloadShape), (0x15, .dayOutOfRange): return true  // a midnight in the last 8 days
        case (0x01, .payloadShape), (0x01, .clockOutOfRange): return true // valid BCD, within 2 minutes
        case (0x69, .payloadShape): return true   // the Mac tool's own start, 69 01 00
        default: return false
        }
    }

    func testGoldenIsWhatTheTestsExpect() throws {
        let golden = try GuardGolden.load()
        XCTAssertEqual(golden.now, testNow.iso)
        XCTAssertGreaterThan(golden.cases.count, 256 * 30)
        let ids = Set(golden.cases.filter { $0.channel == "uart" }.map { bytes(hex: $0.hex) }
            .filter { $0.count == 16 }.map { $0[0] })
        XCTAssertEqual(ids.count, 256)
    }

    func testSwiftRefusesEverythingPythonRefuses() throws {
        let golden = try GuardGolden.load()
        // The most permissive context: anything refused here is refused in every mode.
        let ctx = context(.live, historyPulled: true)
        var extra: [String: Int] = [:]
        var bothAllow = 0
        for c in golden.cases {
            let p = bytes(hex: c.hex)
            let verdict = PacketGuard.verdict(p, characteristic: characteristic(c.channel), context: ctx)
            if c.reason >= 0 {
                XCTAssertFalse(verdict.isAllowed, "Python refuses \(c.channel) \(c.hex) (\(golden.reasons[c.reason])), Swift allows it")
                continue
            }
            guard let refusal = verdict.refusal else { bothAllow += 1; continue }
            // Python allows it: Swift may refuse only as a planned tightening of a UART packet.
            XCTAssertEqual(c.channel, "uart", "\(c.hex): \(refusal.reason)")
            XCTAssertTrue(plannedTightening(p[0], refusal.kind),
                          "Swift refuses \(c.hex), which Python allows, for an unplanned reason: \(refusal.reason)")
            extra["\(PacketGuard.hex(p[0]))/\(refusal.kind.rawValue)", default: 0] += 1
        }
        // Each planned tightening shows up in the golden at least once.
        for key in ["1e/forbiddenCommand", "43/payloadShape", "39/payloadShape", "37/payloadShape",
                    "03/payloadShape", "15/payloadShape", "15/dayOutOfRange", "01/payloadShape",
                    "01/clockOutOfRange", "69/payloadShape"] {
            XCTAssertGreaterThan(extra[key, default: 0], 0, key)
        }
        XCTAssertGreaterThan(bothAllow, 0)
    }

    func testSettingsAndV2AgreeWithPythonBothWays() throws {
        let golden = try GuardGolden.load()
        let ctx = context(.live, historyPulled: true)
        var checked = 0
        for c in golden.cases where c.channel == "v2" || c.channel == "uart" {
            let p = bytes(hex: c.hex)
            let isSettings = c.channel == "uart" && p.count == 16 && PacketGuard.isSettings(p[0])
            guard c.channel == "v2" || isSettings else { continue }
            let verdict = PacketGuard.verdict(p, characteristic: characteristic(c.channel), context: ctx)
            XCTAssertEqual(verdict.isAllowed, c.reason < 0, "\(c.channel) \(c.hex)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 200)
    }

    func testDocumentedPacketsPythonAllowsAreAllowedHere() throws {
        // The exact packets docs/PROTOCOL.md records, as the golden holds them: allowed by both guards.
        let golden = try GuardGolden.load()
        let allowedByPython = Set(golden.cases.filter { $0.reason < 0 }.map { $0.channel + ":" + $0.hex })
        let documented: [[UInt8]] = [
            packet(0x03), packet(0x37),
            packet(0x43, [0x00, 0x0F, 0x00, 0x5F, 0x01]), packet(0x43, [0x06, 0x0F, 0x00, 0x5F, 0x01]),
            packet(0x39, le32(3)), packet(0x15, dayStamp(2)), packet(0x15, dayStamp(7)),
            packet(0x16, [0x01]), packet(0x16, [0x02, 0x01, 0x0A]), packet(0x16, [0x02, 0x02, 0x3C]),
            packet(0x2C, [0x02, 0x01]), packet(0x36, [0x02, 0x00]), packet(0x38, [0x01]),
            packet(0x3A, [0x03, 0x01]), packet(0x3A, [0x03, 0x02, 0x01]),
            packet(0x01, clockPayload(testNow)), packet(0x01, clockPayload(testNow, language: 0)),
            packet(0x69, [0x01, 0x01]), packet(0x69, [0x03, 0x25]),
            packet(0x6A, [0x01, 0x00, 0x00]), packet(0x6A, [0x03, 0x00, 0x00]),
        ]
        let ctx = context(.live, historyPulled: true)
        for p in documented {
            let key = "uart:" + p.map { PacketGuard.hex($0) }.joined()
            XCTAssertTrue(allowedByPython.contains(key), "golden lacks \(key)")
            XCTAssertEqual(PacketGuard.verdict(p, on: .uartWrite, context: ctx), .allow, key)
        }
        for f in PacketGuard.v2Frames {
            XCTAssertTrue(allowedByPython.contains("v2:" + f.map { PacketGuard.hex($0) }.joined()))
        }
    }
}
