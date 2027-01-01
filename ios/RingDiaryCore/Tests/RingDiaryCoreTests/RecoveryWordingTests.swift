import XCTest
@testable import RingDiaryCore

// The recovery code's words and those of bringing a history back (issue 298).
final class RecoveryWordingTests: XCTestCase {
    private let gb = Locale(identifier: "en_GB")

    func testTheCodesWordsSayWhatItOpensAndWhatItRisks() {
        XCTAssertTrue(RecoveryCodeWording.what.contains("Don't keep it only on this iPhone."))
        XCTAssertTrue(RecoveryCodeWording.care.contains("Anyone who has the code and one of your backups can read your history."))
        XCTAssertTrue(RecoveryCodeWording.care.contains("Raavu can't send it to you"))
        XCTAssertTrue(RestoreWording.codeWait.contains("Locked backups from before Raavu 0.7.6 have no code, so they need the key."))
        XCTAssertEqual(RecoveryCodeWording.check(group: 3, of: 7), "Look at the code where you saved it, and type group 3 of 7.")
        XCTAssertEqual(RecoveryCodeWording.wrong(group: 3), "That isn't group 3. Look at the code again.")
        XCTAssertEqual(RecoveryCodeWording.length(27, of: 28), "A recovery code has 28 letters and digits. This one has 27.")
        XCTAssertEqual(RecoveryCodeWording.unknownSign("U"), "\"U\" is never part of a recovery code. Check that letter or digit.")
        // About ten signs of the field's font fit at the largest text size.
        XCTAssertLessThanOrEqual(RecoveryCodeWording.placeholder.count, 9)
    }

    func testWhoseCopyItIs() {
        XCTAssertEqual(RestoreWording.goes(from: "2026-03-03", to: "2026-12-29", nights: 287, locale: gb),
                       "This backup goes from 3 Mar 2026 to 29 Dec 2026, with 287 nights.")
        XCTAssertTrue(RestoreWording.goes(from: "2026-03-03", to: "2026-03-03", nights: 1, locale: gb).hasSuffix("with 1 night."))
        XCTAssertEqual(RestoreWording.saved(on: "2026-12-29", setAside: nil, locale: gb), "Saved 29 Dec 2026")
        XCTAssertEqual(RestoreWording.saved(on: "2026-12-29", setAside: 2, locale: gb), "Saved 29 Dec 2026, kept copy 2")
        // Two people on one Apple account hold each other's key.
        XCTAssertTrue(RestoreWording.yoursNote.contains("Someone who shares your Apple account"))
        XCTAssertTrue(RestoreWording.yoursNote.contains("Nothing already on this phone is overwritten or deleted"))
        XCTAssertTrue(RestoreWording.yoursNote.contains("Dreams and settings aren't in a backup."))
    }

    /// An older copy never comes without a word about the newer ones.
    func testNewerCopiesThatDidntOpen() {
        XCTAssertEqual(RestoreWording.newerFailed(1, newest: "2026-12-29", .damaged, locale: gb),
                       "A newer backup, saved 29 Dec 2026, couldn't be opened. It isn't a whole Raavu backup. Nothing was changed.")
        XCTAssertEqual(RestoreWording.newerFailed(3, newest: "2026-12-29", .noKey, locale: gb),
                       "3 newer backups couldn't be opened, the newest saved 29 Dec 2026. It is locked with a key that isn't on this iPhone. "
                       + "Nothing was changed.")
        XCTAssertEqual(Set(RestoreWording.Problem.allCases.map(RestoreWording.text)).count, RestoreWording.Problem.allCases.count)
    }

    func testItSaysHowManyBackupsWereTried() {
        XCTAssertEqual(RestoreWording.noneOpened(tried: 1, of: 1), "The one backup in that folder couldn't be opened.")
        XCTAssertEqual(RestoreWording.noneOpened(tried: 4, of: 4), "None of the 4 backups in that folder could be opened.")
        XCTAssertEqual(RestoreWording.noneOpened(tried: 10, of: 34),
                       "None of the newest 10 of the 34 backups in that folder could be opened.")
    }

    func testTheWordingRules() {
        var texts = [
            RecoveryCodeWording.row, RecoveryCodeWording.save, RecoveryCodeWording.show, RecoveryCodeWording.notSaved,
            RecoveryCodeWording.copyMissing, RecoveryCodeWording.keyMissing, RecoveryCodeWording.type, RecoveryCodeWording.makeNew,
            RecoveryCodeWording.title, RecoveryCodeWording.what, RecoveryCodeWording.care, RecoveryCodeWording.earlierCopies,
            RecoveryCodeWording.copy, RecoveryCodeWording.copied, RecoveryCodeWording.saved, RecoveryCodeWording.done,
            RecoveryCodeWording.notNow, RecoveryCodeWording.showReason, RecoveryCodeWording.notShown, RecoveryCodeWording.checkTitle,
            RecoveryCodeWording.check(group: 1, of: 7), RecoveryCodeWording.field, RecoveryCodeWording.checkButton,
        ]
        texts += [
            RecoveryCodeWording.again, RecoveryCodeWording.wrong(group: 1), RecoveryCodeWording.codeField,
            RecoveryCodeWording.placeholder,
            RecoveryCodeWording.length(3, of: 28), RecoveryCodeWording.unknownSign("U"), RecoveryCodeWording.mistyped,
            RecoveryCodeWording.otherBackups, RecoveryCodeWording.notThisOne, RecoveryCodeWording.notKept,
            RestoreWording.startTitle, RestoreWording.noBackup, RestoreWording.chooseFolder,
            RestoreWording.fromThisFolder, RestoreWording.withoutBackup, RestoreWording.lookingTitle, RestoreWording.looking, RestoreWording.noAccess,
            RestoreWording.noneFound, RestoreWording.noneOpened(tried: 10, of: 34), RestoreWording.codeTitle, RestoreWording.code,
        ]
        texts += [
            RestoreWording.codeWait, RestoreWording.open, RestoreWording.lookAgain, RestoreWording.yoursTitle,
            RestoreWording.goes(from: "2026-03-03", to: "2026-12-29", nights: 2), RestoreWording.yoursNote, RestoreWording.yes,
            RestoreWording.otherFolder, RestoreWording.otherCopy, RestoreWording.otherCopies,
            RestoreWording.saved(on: "2026-12-29", setAside: 1), RestoreWording.keepFolder, RestoreWording.keepFolderNote(daily: true),
            RestoreWording.keepFolderNote(daily: false), RestoreWording.firstCopyMissing("Because."), RestoreWording.firstCopyMissing(nil),
            RestoreWording.folderNotKept("Because."), RestoreWording.folderStillDownloading, RestoreWording.folderChangedMeanwhile,
            RestoreWording.folderChanged,
            RestoreWording.keyNotKept, RestoreWording.restoringTitle, RestoreWording.doneTitle,
            RestoreWording.setUpRing, RestoreWording.done, RestoreWording.cancel,
        ]
        texts += RestoreWording.Problem.allCases.map(RestoreWording.text)
        for text in texts { assertPlain(text) }
    }

    /// No em dash, no 12-hour times, no word of an illness or a cure.
    private func assertPlain(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(text.isEmpty, file: file, line: line)
        XCTAssertFalse(text.contains("\u{2014}") || text.contains(" AM") || text.contains(" PM"), text, file: file, line: line)
        let refused = ["diag" + "nos", "dis" + "ease", "ill" + "ness", "treat" + "ment", "symp" + "tom", "med" + "ical", "doc" + "tor"]
        for word in refused { XCTAssertFalse(text.lowercased().contains(word), text, file: file, line: line) }
    }
}
