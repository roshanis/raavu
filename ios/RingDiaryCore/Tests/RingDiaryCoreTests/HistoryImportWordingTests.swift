import XCTest
@testable import RingDiaryCore

final class HistoryImportWordingTests: XCTestCase {
    func testTheTitleAfterARestore() {
        XCTAssertEqual(HistoryImportWording.title(added: "1,200", alreadyImported: false),
                       "Added 1,200 readings from the backup.")
        XCTAssertEqual(HistoryImportWording.title(added: "0", alreadyImported: true),
                       "That backup is already here. Nothing new to add.")
    }
}
