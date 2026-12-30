// RingDiaryCoreTests: PR 909 phone backup restore wording rules (no em-dashes, no medical/gendered words).
import Foundation
import XCTest
@testable import RingDiaryCore

final class PhoneBackupRestoreWordingTests: XCTestCase {
    func testRestoreTextsFollowWordingRules() {
        let allTexts = [
            PhoneBackupRestoreWording.buttonTitle,
            PhoneBackupRestoreWording.restoring,
            PhoneBackupRestoreWording.confirmTitle,
            PhoneBackupRestoreWording.confirmMessage,
            PhoneBackupRestoreWording.confirmChoose,
            PhoneBackupRestoreWording.confirmCancel,
            PhoneBackupRestoreWording.stillDownloading,
            PhoneBackupRestoreWording.copyFailed,
            PhoneBackupRestoreWording.restoreFailed,
            PhoneBackupRestoreWording.noKey,
            PhoneBackupRestoreWording.newerVersion,
            PhoneBackupRestoreWording.damaged,
            PhoneBackupRestoreWording.tooLarge,
            PhoneBackupRestoreWording.notABackup,
        ]
        var refused: [String] = []
        refused.append("diag" + "nos\\w*")
        refused.append("dis" + "ease\\w*")
        refused.append("ill" + "ness\\w*")
        refused.append("tre" + "at")
        refused.append("tre" + "atment")
        refused.append("symp" + "tom\\w*")
        refused.append("med" + "ical")
        refused.append("doc" + "tor")
        refused.append("accur" + "a\\w*")
        refused.append("wi" + "fe")
        refused.append("hus" + "band")
        for pronoun in [["h", "e"], ["sh", "e"], ["h", "er"], ["h", "is"], ["h", "im"]] {
            refused.append(pronoun.joined())
        }
        let banned = try! NSRegularExpression(pattern: "(?i)\\b(" + refused.joined(separator: "|") + ")\\b")
        for text in allTexts {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("\u{2014}"), text)
            XCTAssertNil(banned.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), text)
            XCTAssertFalse(text.contains(" AM") || text.contains(" PM"), text)
        }
        XCTAssertTrue(PhoneBackupRestoreWording.confirmMessage.contains("overwritten or deleted"))
        // True for this phone's copies (ring-phone-2026-11-19.db.gz) and for one from a Mac (ring-2026-11-19.db.gz).
        XCTAssertTrue(PhoneBackupRestoreWording.confirmMessage.contains("(its name starts with ring-)"))
        // Every refusal says that nothing changed.
        for text in [PhoneBackupRestoreWording.noKey, PhoneBackupRestoreWording.newerVersion,
                     PhoneBackupRestoreWording.damaged, PhoneBackupRestoreWording.tooLarge,
                     PhoneBackupRestoreWording.notABackup, PhoneBackupRestoreWording.restoreFailed] {
            XCTAssertTrue(text.lowercased().contains("nothing was changed"), text)
        }
    }
}
