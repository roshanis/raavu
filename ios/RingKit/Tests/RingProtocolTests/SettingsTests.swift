// RingProtocolTests: logging settings and the settings profile.
// Source of truth: docs/PROTOCOL.md §5. Hand-made replies with synthetic values.
import XCTest
@testable import RingProtocol

final class SettingsTests: XCTestCase {
    func testKindsAndIds() {
        XCTAssertEqual(SettingKind.allCases.map(\.rawValue), [0x16, 0x2C, 0x36, 0x38, 0x3A])
        XCTAssertEqual(RingSetting.heartRateIntervals, [5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60])
        XCTAssertEqual(RingSetting.temperature(enabled: true).kind, .temperature)
        XCTAssertTrue(RingSetting.heartRate(enabled: true, intervalMinutes: 5).isEnabled)
        XCTAssertFalse(RingSetting.stress(enabled: false).isEnabled)
        XCTAssertTrue(RingSetting.heartRate(enabled: false, intervalMinutes: 60).isWritable)
        XCTAssertFalse(RingSetting.heartRate(enabled: true, intervalMinutes: 61).isWritable)
        XCTAssertTrue(RingSetting.spo2(enabled: true).isWritable)
    }

    func testHeartRateReadReply() {
        XCTAssertEqual(RingSetting(readReply: packet("16 01 01 0A 05"), kind: .heartRate),
                       .heartRate(enabled: true, intervalMinutes: 10))
        XCTAssertEqual(RingSetting(readReply: packet("16 01 02 1E"), kind: .heartRate),
                       .heartRate(enabled: false, intervalMinutes: 30))
        // Kept as sent even when it is not a writable interval.
        XCTAssertEqual(RingSetting(readReply: packet("16 01 01 03"), kind: .heartRate),
                       .heartRate(enabled: true, intervalMinutes: 3))
        XCTAssertNil(RingSetting(readReply: packet("16 01 00 0A"), kind: .heartRate))   // 0 is not defined for HR
        XCTAssertNil(RingSetting(readReply: packet("16 01 03 0A"), kind: .heartRate))
        XCTAssertNil(RingSetting(readReply: packet("96 01 01 0A"), kind: .heartRate))   // error reply
        XCTAssertNil(RingSetting(readReply: packet("2C 01 01 0A"), kind: .heartRate))   // another feature
    }

    func testOnOffReadReplies() {
        XCTAssertEqual(RingSetting(readReply: packet("2C 01 01 1E"), kind: .spo2), .spo2(enabled: true))
        XCTAssertEqual(RingSetting(readReply: packet("2C 01 00 1E"), kind: .spo2), .spo2(enabled: false))
        XCTAssertNil(RingSetting(readReply: packet("2C 01 02"), kind: .spo2))
        XCTAssertEqual(RingSetting(readReply: packet("36 01 01"), kind: .stress), .stress(enabled: true))
        XCTAssertEqual(RingSetting(readReply: packet("38 01 00"), kind: .hrv), .hrv(enabled: false))
        XCTAssertNil(RingSetting(readReply: packet("38 01 00"), kind: .stress))
    }

    func testTemperatureReadReply() {
        XCTAssertEqual(RingSetting(readReply: packet("3A 03 01 01"), kind: .temperature), .temperature(enabled: true))
        XCTAssertEqual(RingSetting(readReply: packet("3A 03 01 00"), kind: .temperature), .temperature(enabled: false))
        XCTAssertNil(RingSetting(readReply: packet("3A 02 01 01"), kind: .temperature))   // byte 1 must be 03
        XCTAssertNil(RingSetting(readReply: packet("3A 03 01 05"), kind: .temperature))
    }

    func testProfileOrdersAndChecksSettings() throws {
        let profile = try SettingsProfile([
            .temperature(enabled: true), .heartRate(enabled: true, intervalMinutes: 10), .spo2(enabled: false),
        ])
        XCTAssertEqual(profile.settings, [
            .heartRate(enabled: true, intervalMinutes: 10), .spo2(enabled: false), .temperature(enabled: true),
        ])
        XCTAssertEqual(profile.setting(for: .spo2), .spo2(enabled: false))
        XCTAssertNil(profile.setting(for: .stress))
        for setting in profile.settings {
            XCTAssertNoThrow(try RingCommand.settingsWrite(setting).encoded())
            XCTAssertNoThrow(try RingCommand.settingsRead(setting.kind).encoded())
        }
        XCTAssertEqual(try SettingsProfile([]).settings, [])
    }

    func testProfileRefusesDuplicatesAndBadIntervals() {
        XCTAssertThrowsError(try SettingsProfile([.spo2(enabled: true), .spo2(enabled: false)]))
        XCTAssertThrowsError(try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 12)]))
    }

    func testReadBackComparison() throws {
        let profile = try SettingsProfile([.heartRate(enabled: true, intervalMinutes: 10), .stress(enabled: true)])
        let readings = [
            RingSetting(readReply: packet("16 01 01 0A"), kind: .heartRate),
            RingSetting(readReply: packet("36 01 00"), kind: .stress),
        ].compactMap { $0 }
        XCTAssertEqual(profile.unconfirmed(by: readings), [.stress(enabled: true)])
        XCTAssertEqual(profile.unconfirmed(by: []), profile.settings)
        XCTAssertEqual(profile.unconfirmed(by: readings + [.stress(enabled: true)]), [])
    }
}
