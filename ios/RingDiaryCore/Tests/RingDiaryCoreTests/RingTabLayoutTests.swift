import XCTest
@testable import RingDiaryCore

final class RingTabLayoutTests: XCTestCase {
    func testANewPhoneHasNoMacPartButKeepsItsOwnBackups() {
        let parts = RingTabLayout.parts(hasMacFolder: false)
        XCTAssertFalse(parts.contains(.yourMac))
        XCTAssertTrue(parts.contains(.yourBackups))
        XCTAssertEqual(parts.count, RingTabLayout.Part.allCases.count - 1)
    }

    func testAPhoneWithAMacFolderKeepsItsMacPartAboveItsBackups() {
        let parts = RingTabLayout.parts(hasMacFolder: true)
        XCTAssertEqual(parts, RingTabLayout.Part.allCases)
        let mac = try! XCTUnwrap(parts.firstIndex(of: .yourMac))
        let backups = try! XCTUnwrap(parts.firstIndex(of: .yourBackups))
        XCTAssertLessThan(mac, backups)
    }

    func testAboutSaysNothingAboutAMacOrXcode() {
        XCTAssertEqual(RingTabLayout.about.first?.hasPrefix("Raavu reads your ring over Bluetooth"), true)
        XCTAssertEqual(RingTabLayout.about.last, Wording.notMedical)
        for paragraph in RingTabLayout.about {
            for word in ["Mac", "Xcode", "Apple ID", "7 days", "install"] {
                XCTAssertFalse(paragraph.contains(word), "\(word) in: \(paragraph)")
            }
        }
    }

    /// TestFlight and App Store builds carry no provisioning profile, so they show no expiry line. Only a
    /// build installed from a Mac with Xcode has one, and that line may name the Mac.
    func testABuildWithNoProfileShowsNoExpiryLine() {
        XCTAssertNil(AppExpiry.message(AppExpiry.status(expiration: nil)))
    }
}
