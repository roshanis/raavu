import XCTest
@testable import RingDiaryCore

final class SettingsLayoutTests: XCTestCase {
    func testANewPhoneHasNoMacPartButKeepsItsOwnBackups() {
        let parts = SettingsLayout.parts(hasMacFolder: false)
        XCTAssertFalse(parts.contains(.yourMac))
        XCTAssertTrue(parts.contains(.yourBackups))
        XCTAssertEqual(parts.count, SettingsLayout.Part.allCases.count - 1)
    }

    func testAPhoneWithAMacFolderKeepsItsMacPartAboveItsBackups() {
        let parts = SettingsLayout.parts(hasMacFolder: true)
        XCTAssertEqual(parts, SettingsLayout.Part.allCases)
        let mac = try! XCTUnwrap(parts.firstIndex(of: .yourMac))
        let backups = try! XCTUnwrap(parts.firstIndex(of: .yourBackups))
        XCTAssertLessThan(mac, backups)
    }

    /// The order the page is built in (tests/test_settings_page.py holds the page to it). The things a person
    /// changes most come first; deleting and About come last.
    func testTheOrderOfThePage() {
        XCTAssertEqual(SettingsLayout.parts(hasMacFolder: false),
                       [.mornings, .notifications, .dreams, .display, .health, .allDays, .doctorReport, .yourBackups,
                        .setupCheck, .deleteAll, .about])
    }

    func testTheNotesFollowTheWakeTime() {
        XCTAssertEqual(SettingsLayout.reminderNote(wakeMinute: 450),
                       "Comes at \(AutoSyncPolicy.clock(510)) if last night hasn't synced.")
        for wake in AutoSyncPolicy.wakeChoices {
            let policy = AutoSyncPolicy.forWake(wake)
            let note = SettingsLayout.wakeNote(wakeMinute: wake)
            XCTAssertTrue(note.hasPrefix("Raavu reads last night at \(AutoSyncPolicy.clock(wake)), or sooner"), note)
            XCTAssertTrue(note.contains("at most \(policy.maxNightRereads) times"), note)
            XCTAssertTrue(note.hasSuffix("before \(AutoSyncPolicy.clock(policy.nightRereadEndMinute))."), note)
        }
    }

    /// A read again needs a sync; the note must not promise one by itself.
    func testTheWakeNoteSaysWhatStartsAReadAgain() {
        XCTAssertTrue(SettingsLayout.wakeNote(wakeMinute: 450).contains("when you open the app or at a later sync that day"))
    }

    /// Promise P2: what Privacy mode hides, and how to turn it off.
    func testThePrivacyNoteNamesWhatItHidesAndHowToTurnItOff() {
        for words in ["Hides the scores and readings", "Today", "Trends", "the doctor report", "the widget",
                      "until you turn it off here"] {
            XCTAssertTrue(SettingsLayout.privacyNote.contains(words), words)
        }
    }

    func testTheNotificationsLineGoesOnlyWhenTheyAreAllowed() {
        let off = SettingsLayout.notificationsOff
        XCTAssertTrue(off.contains("iPhone Settings > Notifications > Raavu"))
        XCTAssertEqual(SettingsLayout.notificationProblem(shown: off, allowedNow: false), off)
        XCTAssertNil(SettingsLayout.notificationProblem(shown: off, allowedNow: true))
        XCTAssertNil(SettingsLayout.notificationProblem(shown: nil, allowedNow: false))
    }

    func testAboutSaysNothingAboutAMacOrXcode() {
        XCTAssertEqual(SettingsLayout.about.first?.hasPrefix("Raavu reads your ring over Bluetooth"), true)
        XCTAssertEqual(SettingsLayout.about.last, Wording.notMedical)
        for paragraph in SettingsLayout.about {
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
