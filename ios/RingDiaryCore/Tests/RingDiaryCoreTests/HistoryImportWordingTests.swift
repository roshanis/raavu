import XCTest
@testable import RingDiaryCore

final class HistoryImportWordingTests: XCTestCase {
    func testAPhoneRestoreNeverMentionsTheMac() {
        for already in [true, false] {
            let title = HistoryImportWording.title(added: "1,200", alreadyImported: already, from: .phoneBackup)
            XCTAssertFalse(title.contains("Mac"), title)
        }
        XCTAssertEqual(HistoryImportWording.title(added: "1,200", alreadyImported: false, from: .phoneBackup),
                       "Added 1,200 readings from the backup.")
        XCTAssertEqual(HistoryImportWording.title(added: "0", alreadyImported: true, from: .phoneBackup),
                       "That backup is already here. Nothing new to add.")
    }

    func testTheMacImportStillNamesTheMac() {
        XCTAssertEqual(HistoryImportWording.title(added: "18,240", alreadyImported: false, from: .macBackup),
                       "Added 18,240 readings from your Mac's backup.")
        XCTAssertEqual(HistoryImportWording.title(added: "0", alreadyImported: true, from: .macBackup),
                       "Your Mac's newest backup is already here. Nothing new to add.")
    }
}
