import Foundation
import XCTest
@testable import RingDiaryCore

final class RingLoggingPreferencesTests: XCTestCase {
    func testStandardMatchesLegacyDefaults() {
        let std = RingLoggingPreferences.standard
        XCTAssertEqual(std.hrIntervalMinutes, 30)
        XCTAssertTrue(std.spo2Enabled)
        XCTAssertTrue(std.stressEnabled)
        XCTAssertEqual(std.summaryLine, "Heart rate every 30 min · SpO2 on · Stress on · HRV on · Temperature on")
        XCTAssertTrue(std.appliedMessage.contains("heart rate every 30 minutes, plus SpO2, stress, HRV and temperature"))
    }

    func testInvalidIntervalsClampToDefault30() throws {
        let weird = RingLoggingPreferences(hrIntervalMinutes: 7, spo2Enabled: false, stressEnabled: true)
        XCTAssertEqual(weird.hrIntervalMinutes, 30)
        XCTAssertFalse(weird.spo2Enabled)

        // Decoding corrupt / unsupported interval JSON also safely falls back to 30
        let raw = Data(#"{"hrIntervalMinutes":120,"spo2Enabled":false,"stressEnabled":false}"#.utf8)
        let decoded = try JSONDecoder().decode(RingLoggingPreferences.self, from: raw)
        XCTAssertEqual(decoded.hrIntervalMinutes, 30)
        XCTAssertFalse(decoded.spo2Enabled)
        XCTAssertFalse(decoded.stressEnabled)
    }

    func testDetailedFiveMinuteAndBatterySaverWording() throws {
        let detailed = RingLoggingPreferences(hrIntervalMinutes: 5, spo2Enabled: false, stressEnabled: false)
        let data = try JSONEncoder().encode(detailed)
        let decoded = try JSONDecoder().decode(RingLoggingPreferences.self, from: data)
        XCTAssertEqual(decoded, detailed)

        XCTAssertTrue(detailed.summaryLine.contains("Heart rate every 5 min"))
        XCTAssertTrue(detailed.summaryLine.contains("SpO2 off"))
        XCTAssertTrue(detailed.summaryLine.contains("Stress off"))
        XCTAssertTrue(detailed.confirmationMessage.contains("every 5 minutes, plus HRV and temperature"))
        XCTAssertTrue(detailed.confirmationMessage.contains("more ring battery"))
        XCTAssertFalse(detailed.confirmationMessage.contains("\u{2014}"))
        XCTAssertFalse(detailed.appliedMessage.contains("\u{2014}"))
        XCTAssertTrue(detailed.appliedMessage.hasSuffix("Tonight's readings will show after the first sync tomorrow morning."))

        let saver = RingLoggingPreferences(hrIntervalMinutes: 30, spo2Enabled: false, stressEnabled: true)
        XCTAssertTrue(saver.confirmationMessage.contains("extend ring battery life"))
    }

    /// Only the intervals that can give the minutes of raised heart rate name them.
    func testOnlyCloseReadingsPromiseTheMinutes() {
        for minutes in [5, 10, 15, 30] {
            XCTAssertEqual(RingLoggingPreferences.intervalDescription(minutes).contains("estimate your minutes with a raised heart rate"),
                           minutes <= RaisedHeartRate.widestGap, "\(minutes)")
        }
    }
}
