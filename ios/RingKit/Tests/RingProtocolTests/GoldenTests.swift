// RingProtocolTests: compares RingProtocol with the golden file that tools/make_protocol_golden.py
// writes from docs/PROTOCOL.md (a second, separate reading of the document). Synthetic values only.
// The file is read through #filePath, so the package needs no resource declaration.
import Foundation
import XCTest
@testable import RingProtocol
import RingTime

private struct Golden: Decodable {
    struct Command: Decodable {
        let command: String
        let daysAgo: Int?
        let day: String?
        let kind: String?
        let enabled: Bool?
        let interval: Int?
        let time: String?
        let language: String?
        let type: String?
        let characteristic: String
        let hex: String?
    }

    struct CRC: Decodable {
        let payload: String
        let crc: Int
    }

    struct Reassembly: Decodable {
        struct Frame: Decodable {
            let corrupt: Bool
            let type: Int
            let payload: String?
            let declaredCrc: Int?
            let computedCrc: Int?
        }
        let chunks: [String]
        let discarded: Int
        let frames: [Frame]
    }

    let seed: Int
    let commands: [Command]
    let checksums: [String]
    let crc16: [CRC]
    let reassembly: [Reassembly]

    static func load() throws -> Golden {
        let primary = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // RingProtocolTests
            .deletingLastPathComponent()      // Tests
            .appendingPathComponent("Golden")
            .appendingPathComponent("protocol.json")
        let url: URL
        if FileManager.default.fileExists(atPath: primary.path) {
            url = primary
        } else if let root = ProcessInfo.processInfo.environment["RAAVU_TEST_ROOT"], !root.isEmpty {
            url = URL(fileURLWithPath: root).appendingPathComponent("ios/RingKit/Tests/Golden/protocol.json")
        } else {
            url = primary
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Golden.self, from: Data(contentsOf: url))
    }
}

final class GoldenTests: XCTestCase {
    private func hexBytes(_ text: String) -> [UInt8] {
        text.isEmpty ? [] : bytes(text)
    }

    private func command(_ g: Golden.Command) -> RingCommand? {
        let settingKinds: [String: SettingKind] = [
            "heartRate": .heartRate, "spo2": .spo2, "stress": .stress, "hrv": .hrv, "temperature": .temperature,
        ]
        let types: [String: BigDataType] = ["temperature": .temperature, "sleep": .sleep, "spo2": .spo2]
        let live: [String: LiveKind] = ["heartRate": .heartRate, "spo2": .spo2]
        switch g.command {
        case "battery": return .battery
        case "stress": return .stress
        case "activity": return g.daysAgo.map { .activity(daysAgo: $0) }
        case "hrv": return g.daysAgo.map { .hrv(daysAgo: $0) }
        case "hrLog": return g.day.flatMap { RingDay(iso: $0) }.map { .hrLog(day: $0) }
        case "settingsRead": return g.kind.flatMap { settingKinds[$0] }.map { .settingsRead($0) }
        case "settingsWrite":
            guard let kindName = g.kind, let kind = settingKinds[kindName], let on = g.enabled else { return nil }
            switch kind {
            case .heartRate:
                guard let minutes = g.interval else { return nil }
                return .settingsWrite(.heartRate(enabled: on, intervalMinutes: minutes))
            case .spo2: return .settingsWrite(.spo2(enabled: on))
            case .stress: return .settingsWrite(.stress(enabled: on))
            case .hrv: return .settingsWrite(.hrv(enabled: on))
            case .temperature: return .settingsWrite(.temperature(enabled: on))
            }
        case "setTime":
            guard let text = g.time, let time = WallSecond(iso: text) else { return nil }
            return .setTime(time, language: g.language == "english" ? .english : .chinese)
        case "v2": return g.type.flatMap { types[$0] }.map { .v2($0) }
        case "liveStart": return g.kind.flatMap { live[$0] }.map { .liveStart($0) }
        case "liveStop": return g.kind.flatMap { live[$0] }.map { .liveStop($0) }
        default: return nil
        }
    }

    func testCommandsMatchTheGolden() throws {
        let golden = try Golden.load()
        XCTAssertEqual(golden.seed, 7)
        XCTAssertGreaterThan(golden.commands.count, 50)
        var refused = 0
        for g in golden.commands {
            guard let cmd = command(g) else {
                XCTFail("golden entry not understood: \(g.command)")
                continue
            }
            if let hex = g.hex {
                let encoded = try cmd.encoded()
                XCTAssertEqual(encoded.hex, hex, "\(cmd)")
                XCTAssertEqual(encoded.characteristic.rawValue, g.characteristic, "\(cmd)")
            } else {
                refused += 1
                XCTAssertThrowsError(try cmd.encoded(), "\(cmd) should be refused")
            }
        }
        XCTAssertGreaterThan(refused, 5)
    }

    func testChecksumsMatchTheGolden() throws {
        let golden = try Golden.load()
        XCTAssertFalse(golden.checksums.isEmpty)
        for hex in golden.checksums {
            let b = bytes(hex)
            XCTAssertEqual(try RingPacket(validating: b).hex, hex)
            var broken = b
            broken[15] = broken[15] &+ 1
            XCTAssertThrowsError(try RingPacket(validating: broken))
            XCTAssertThrowsError(try RingPacket(validating: Array(b.dropLast())))
        }
    }

    func testCRCsMatchTheGolden() throws {
        let golden = try Golden.load()
        XCTAssertFalse(golden.crc16.isEmpty)
        for entry in golden.crc16 {
            XCTAssertEqual(Int(RingChecksum.crc16Modbus(hexBytes(entry.payload))), entry.crc, entry.payload)
        }
    }

    func testReassemblyMatchesTheGolden() throws {
        let golden = try Golden.load()
        XCTAssertFalse(golden.reassembly.isEmpty)
        for (index, scenario) in golden.reassembly.enumerated() {
            var r = BigDataReassembler()
            var events: [BigDataEvent] = []
            for chunk in scenario.chunks {
                let chunkBytes: [UInt8] = hexBytes(chunk)
                events += r.append(chunkBytes)
            }
            XCTAssertEqual(r.pendingByteCount, 0, "scenario \(index)")
            var discarded = 0
            var frames: [BigDataEvent] = []
            for event in events {
                if case .discarded(let count) = event { discarded += count } else { frames.append(event) }
            }
            XCTAssertEqual(discarded, scenario.discarded, "scenario \(index)")
            XCTAssertEqual(frames.count, scenario.frames.count, "scenario \(index)")
            for (event, expected) in zip(frames, scenario.frames) {
                switch event {
                case .frame(let frame):
                    XCTAssertFalse(expected.corrupt, "scenario \(index)")
                    XCTAssertEqual(Int(frame.typeByte), expected.type, "scenario \(index)")
                    XCTAssertEqual(RingHex.string(frame.payload), expected.payload ?? "", "scenario \(index)")
                case .corruptFrame(let typeByte, let declared, let computed):
                    XCTAssertTrue(expected.corrupt, "scenario \(index)")
                    XCTAssertEqual(Int(typeByte), expected.type, "scenario \(index)")
                    XCTAssertEqual(Int(declared), expected.declaredCrc, "scenario \(index)")
                    XCTAssertEqual(Int(computed), expected.computedCrc, "scenario \(index)")
                case .discarded:
                    XCTFail("scenario \(index)")
                }
            }
        }
    }
}
