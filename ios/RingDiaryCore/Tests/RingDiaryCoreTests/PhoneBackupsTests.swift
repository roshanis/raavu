// Ring tab > Settings > Your backups: the state the phone keeps, when Back up now may run, and every text, word
// for word. Fixed dates and explicit time zones only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class PhoneBackupsTests: XCTestCase {
    private let gb = Locale(identifier: "en_GB")
    private let us = Locale(identifier: "en_US")

    private func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    // MARK: - The state

    func test_D3_fileDigestSurvivesRestartAndLegacyRecordsStillLoad() throws {
        let old = Data(#"{"written":[{"folder":"f","day":"2026-11-19","bytes":42}]}"#.utf8)
        var state = PhoneBackupState.decode(old)
        XCTAssertNil(try XCTUnwrap(state.written.first).fileSHA256)
        XCTAssertNil(state.written[0].damage)
        state.written[0].fileSHA256 = "sealed"
        state.written[0].damage = "5f"
        XCTAssertEqual(PhoneBackupState.decode(state.encoded()), state)
    }

    func testStateDecodesFromEmptyJSON() {
        XCTAssertEqual(PhoneBackupState.decode(Data("{}".utf8)), PhoneBackupState())
        XCTAssertEqual(PhoneBackupState.decode(nil), PhoneBackupState())
        XCTAssertEqual(PhoneBackupState.decode(Data("not json".utf8)), PhoneBackupState())
        XCTAssertEqual(PhoneBackupState().written, [])
        let state = PhoneBackupState(lastBackupAt: date("2026-11-19T07:45:00Z"), lastBackupDay: "2026-11-19",
                                     lastFailureAt: date("2026-11-18T07:45:00Z"), chosenAt: date("2026-11-01T10:00:00Z"),
                                     written: [.init(folder: "f", day: "2026-11-19", bytes: 4096)])
        XCTAssertEqual(PhoneBackupState.decode(state.encoded()), state)
    }

    func testASavedBackupIsRecorded() {
        let chosen = PhoneBackupState().recordingChosen(at: date("2026-11-18T09:00:00Z"))
            .recordingFailure(at: date("2026-11-18T09:01:00Z"))
        let first = PhoneBackupState.Copy(folder: "f1", day: "2026-11-18", bytes: 100)
        let saved = chosen.recordingSuccess(at: date("2026-11-18T09:30:00Z"), day: "2026-11-18", copy: first)
        XCTAssertEqual(saved.lastBackupAt, date("2026-11-18T09:30:00Z"))
        XCTAssertEqual(saved.lastBackupDay, "2026-11-18")
        XCTAssertNil(saved.lastFailureAt)
        XCTAssertEqual(saved.chosenAt, date("2026-11-18T09:00:00Z"))
        XCTAssertEqual(saved.written, [first])
        // A second copy of the same day in the same folder takes the place of the first entry; the same day
        // in another folder is a separate entry.
        let again = PhoneBackupState.Copy(folder: "f1", day: "2026-11-18", bytes: 120)
        let other = PhoneBackupState.Copy(folder: "f2", day: "2026-11-18", bytes: 90)
        let twice = saved.recordingSuccess(at: date("2026-11-18T10:00:00Z"), day: "2026-11-18", copy: again)
            .recordingSuccess(at: date("2026-11-18T11:00:00Z"), day: "2026-11-18", copy: other)
        XCTAssertEqual(twice.written, [again, other])
    }

    func testAFailureKeepsEverythingElse() {
        let copy = PhoneBackupState.Copy(folder: "f1", day: "2026-11-18", bytes: 100)
        let saved = PhoneBackupState().recordingSuccess(at: date("2026-11-18T09:30:00Z"), day: "2026-11-18", copy: copy)
        let failed = saved.recordingFailure(at: date("2026-11-19T09:30:00Z"))
        XCTAssertEqual(failed.lastFailureAt, date("2026-11-19T09:30:00Z"))
        XCTAssertEqual(failed.lastBackupAt, saved.lastBackupAt)
        XCTAssertEqual(failed.lastBackupDay, saved.lastBackupDay)
        XCTAssertEqual(failed.written, saved.written)
    }

    func testChoosingAFolderKeepsWrittenAndClearsTimes() {
        let copy = PhoneBackupState.Copy(folder: "f1", day: "2026-11-18", bytes: 100)
        let saved = PhoneBackupState().recordingSuccess(at: date("2026-11-18T09:30:00Z"), day: "2026-11-18", copy: copy)
            .recordingFailure(at: date("2026-11-18T10:00:00Z"))
        let chosen = saved.recordingChosen(at: date("2026-11-19T08:00:00Z"))
        XCTAssertNil(chosen.lastBackupAt)
        XCTAssertNil(chosen.lastBackupDay)
        XCTAssertNil(chosen.lastFailureAt)
        XCTAssertEqual(chosen.chosenAt, date("2026-11-19T08:00:00Z"))
        XCTAssertEqual(chosen.written, [copy])
    }

    func testWrittenListIsCappedAt400() {
        var state = PhoneBackupState()
        let start = date("2025-01-01T12:00:00Z")
        let utc = calendar("UTC")
        for n in 0..<410 {
            let day = String(WallClock.isoMinute(utc.date(byAdding: .day, value: n, to: start)!, timeZone: utc.timeZone).prefix(10))
            state = state.recordingSuccess(at: start, day: day, copy: .init(folder: "f", day: day, bytes: Int64(n)))
        }
        XCTAssertEqual(state.written.count, PhoneBackupState.maxWritten)
        XCTAssertEqual(state.written.first?.bytes, 10)   // the 10 oldest days went first
        XCTAssertEqual(state.written.last?.bytes, 409)
        // An entry for an older day written later still goes before newer days.
        state = state.recordingSuccess(at: start, day: "2024-12-31", copy: .init(folder: "g", day: "2024-12-31", bytes: 1))
        XCTAssertEqual(state.written.count, PhoneBackupState.maxWritten)
        XCTAssertFalse(state.written.contains { $0.day == "2024-12-31" })
        XCTAssertEqual(state.written.first?.bytes, 10)
    }

    // MARK: - Back up now

    func testBackUpNowNeedsTheAppInFrontNothingRunningAFolderAndData() {
        XCTAssertEqual(PhoneBackupPolicy.backUpNow(foreground: true, busy: false, hasFolder: true, hasData: true), .backUp)
        XCTAssertNotEqual(PhoneBackupPolicy.backUpNow(foreground: false, busy: false, hasFolder: true, hasData: true), .backUp)
        XCTAssertNotEqual(PhoneBackupPolicy.backUpNow(foreground: true, busy: true, hasFolder: true, hasData: true), .backUp)
        XCTAssertNotEqual(PhoneBackupPolicy.backUpNow(foreground: true, busy: false, hasFolder: false, hasData: true), .backUp)
        XCTAssertNotEqual(PhoneBackupPolicy.backUpNow(foreground: true, busy: false, hasFolder: true, hasData: false), .backUp)
    }

    /// Back up now, and the first backup right after a folder is chosen, never refuse silently: a ring sync
    /// running gives the busy line, a phone with no ring data yet the no-data line.
    func testBackUpNowExplainsEveryRefusalThePersonCanSee() {
        typealias P = PhoneBackupPolicy
        XCTAssertEqual(P.backUpNow(foreground: true, busy: false, hasFolder: true, hasData: true), .backUp)
        XCTAssertEqual(P.backUpNow(foreground: true, busy: true, hasFolder: true, hasData: true), .explain(.busy))
        XCTAssertEqual(P.backUpNow(foreground: true, busy: false, hasFolder: true, hasData: false), .explain(.noData))
        // A sync running on a phone without data yet: the busy line (that sync may bring the first data).
        XCTAssertEqual(P.backUpNow(foreground: true, busy: true, hasFolder: true, hasData: false), .explain(.busy))
        // Nobody looking, or no folder: nothing to say.
        for busy in [false, true] {
            for hasData in [false, true] {
                XCTAssertEqual(P.backUpNow(foreground: false, busy: busy, hasFolder: true, hasData: hasData), .notNow)
                XCTAssertEqual(P.backUpNow(foreground: true, busy: busy, hasFolder: false, hasData: hasData), .notNow)
            }
        }
    }

    // MARK: - The last copy in iCloud

    func testLastCopyIsTheNewestEntryOfTheLastBackupDay() {
        let a = PhoneBackupState.Copy(folder: "f1", day: "2026-11-18", bytes: 100)
        let b = PhoneBackupState.Copy(folder: "f2", day: "2026-11-18", bytes: 90)
        let saved = PhoneBackupState().recordingSuccess(at: date("2026-11-18T09:00:00Z"), day: "2026-11-18", copy: a)
            .recordingSuccess(at: date("2026-11-18T10:00:00Z"), day: "2026-11-18", copy: b)
        XCTAssertEqual(saved.lastCopy, b)
        XCTAssertNil(PhoneBackupState().lastCopy)
        // Choosing a folder: no last copy until the first backup there.
        XCTAssertNil(saved.recordingChosen(at: date("2026-11-19T08:00:00Z")).lastCopy)
        // A failure keeps it.
        XCTAssertEqual(saved.recordingFailure(at: date("2026-11-19T08:00:00Z")).lastCopy, b)
    }

    func testNotUploadedLineOnlyForAnUploadErrorOnTheLastCopy() {
        typealias P = PhoneBackupPolicy
        let copy = PhoneBackupState.Copy(folder: "f1", day: "2026-11-18", bytes: 100)
        XCTAssertTrue(P.showsNotUploaded(lastCopy: copy, fileBytes: 100, uploadError: true, isUploaded: false))
        XCTAssertTrue(P.showsNotUploaded(lastCopy: copy, fileBytes: 100, uploadError: true, isUploaded: nil))
        // No error (also a folder that is not in iCloud), or the error overcome: nothing.
        XCTAssertFalse(P.showsNotUploaded(lastCopy: copy, fileBytes: 100, uploadError: false, isUploaded: false))
        XCTAssertFalse(P.showsNotUploaded(lastCopy: copy, fileBytes: 100, uploadError: false, isUploaded: nil))
        XCTAssertFalse(P.showsNotUploaded(lastCopy: copy, fileBytes: 100, uploadError: true, isUploaded: true))
        // Not this install's copy any more (another size), not there, or no copy yet: nothing.
        XCTAssertFalse(P.showsNotUploaded(lastCopy: copy, fileBytes: 101, uploadError: true, isUploaded: false))
        XCTAssertFalse(P.showsNotUploaded(lastCopy: copy, fileBytes: nil, uploadError: true, isUploaded: false))
        XCTAssertFalse(P.showsNotUploaded(lastCopy: nil, fileBytes: 100, uploadError: true, isUploaded: false))
    }

    // MARK: - A folder just picked

    func testAFolderJustPickedNeverGetsTheInUseLines() {
        XCTAssertEqual(PhoneBackupWording.Problem.noAccess.forFolderJustPicked, .noAccessPicked)
        XCTAssertEqual(PhoneBackupWording.Problem.otherOwnerLater.forFolderJustPicked, .otherOwnerFirst)
        for problem in PhoneBackupWording.Problem.allCases where problem != .noAccess && problem != .otherOwnerLater {
            XCTAssertEqual(problem.forFolderJustPicked, problem, "\(problem)")
        }
        // The picked form names no button: with backups off there is no "Choose another folder".
        let picked = PhoneBackupWording.problem(.noAccessPicked)
        XCTAssertFalse(picked.contains(PhoneBackupWording.chooseAnother), picked)
        XCTAssertFalse(picked.contains("your backups folder"), picked)
    }

    // MARK: - Texts

    func testLastBackupWording() {
        let london = calendar("Europe/London")
        let now = date("2026-11-19T20:00:00Z")
        XCTAssertEqual(PhoneBackupWording.lastBackup(nil, now: now, calendar: london, locale: gb), "Not yet")
        XCTAssertEqual(PhoneBackupWording.lastBackup(date("2026-11-19T07:45:00Z"), now: now, calendar: london, locale: gb),
                       "Today 07:45")
        XCTAssertEqual(PhoneBackupWording.lastBackup(date("2026-11-18T07:45:00Z"), now: now, calendar: london, locale: gb),
                       "Yesterday 07:45")
        XCTAssertEqual(PhoneBackupWording.lastBackup(date("2026-11-17T07:45:00Z"), now: now, calendar: london, locale: gb),
                       "17 Nov 07:45")
        // 24-hour also with en_US, whose dates put the month first.
        XCTAssertEqual(PhoneBackupWording.lastBackup(date("2026-11-19T15:05:00Z"), now: now, calendar: london, locale: us),
                       "Today 15:05")
        XCTAssertEqual(PhoneBackupWording.lastBackup(date("2026-11-17T19:45:00Z"), now: now, calendar: london, locale: us),
                       "Nov 17 19:45")
        // Days are the phone's: 23:30 in Chicago is still "today" there.
        let chicago = calendar("America/Chicago")
        XCTAssertEqual(PhoneBackupWording.lastBackup(date("2026-11-20T05:30:00Z"), now: date("2026-11-20T05:45:00Z"),
                                                     calendar: chicago, locale: gb), "Today 23:30")
        XCTAssertEqual(PhoneBackupWording.lastBackup(date("2026-11-19T05:30:00Z"), now: date("2026-11-20T05:45:00Z"),
                                                     calendar: chicago, locale: gb), "Yesterday 23:30")
    }

    func testAlertSizeRoundsUp() {
        XCTAssertEqual(PhoneBackupWording.megabytes(0), 1)
        XCTAssertEqual(PhoneBackupWording.megabytes(1), 1)
        XCTAssertEqual(PhoneBackupWording.megabytes(1_000_000), 1)
        XCTAssertEqual(PhoneBackupWording.megabytes(1_000_001), 2)
        XCTAssertEqual(PhoneBackupWording.megabytes(12_000_001), 13)
        XCTAssertTrue(PhoneBackupWording.alertMessage(databaseBytes: 12_000_001).contains("Each copy is about 13 MB."))
    }

    func testEveryTextEqualsTheDesign() {
        XCTAssertEqual(PhoneBackupWording.sectionHeader, "Your backups")
        XCTAssertEqual(PhoneBackupWording.chooseFolder, "Choose a folder for backups")
        XCTAssertEqual(PhoneBackupWording.footerOff,
                       "Raavu can keep a copy of this phone's ring history, with your tags, morning check-ins and "
                       + "experiments, in a folder you choose. Make a new folder in "
                       + "iCloud Drive for it, so the copies are safe if this phone is lost. Each copy is locked first, so "
                       + "only your Apple devices can open it. Nothing is copied until you choose a folder.")
        XCTAssertEqual(PhoneBackupWording.alertTitle, "Keep backups in a folder?")
        XCTAssertEqual(PhoneBackupWording.alertMessage(databaseBytes: 4_200_000), """
            Raavu will save a copy of this phone's ring history, with your tags, morning check-ins and \
            experiments, in the folder you choose: once when you choose it, and again each time you tap Back up \
            now. Each copy is about 5 MB. Each copy is locked on this phone before it is saved, with a key kept \
            in your iCloud Keychain, which Apple can't read. A new iPhone signed in to the same Apple account \
            can open the copies. If iCloud Keychain is off, the key stays on this phone only, and the copies \
            can't be opened without it. In iCloud Drive, iCloud uploads the copies to your Apple account, and \
            may use mobile data for it. Make a new folder that only you use: anyone you share the folder with \
            can see the copies.
            """)
        XCTAssertEqual(PhoneBackupWording.alertChoose, "Choose a folder")
        XCTAssertEqual(PhoneBackupWording.alertCancel, "Cancel")
        XCTAssertEqual(PhoneBackupWording.folderLabel, "Folder")
        XCTAssertEqual(PhoneBackupWording.lastBackupLabel, "Last backup")
        XCTAssertEqual(PhoneBackupWording.saving, "Saving a backup\u{2026}")
        XCTAssertEqual(PhoneBackupWording.backUpNow, "Back up now")
        XCTAssertEqual(PhoneBackupWording.chooseAnother, "Choose another folder")
        XCTAssertEqual(PhoneBackupWording.stop, "Stop backups")
        XCTAssertEqual(PhoneBackupWording.stopTitle, "Stop backups?")
        XCTAssertEqual(PhoneBackupWording.stopMessage,
                       "Copies already in the folder stay there. You can delete them in the Files app.")
        XCTAssertEqual(PhoneBackupWording.stopConfirm, "Stop backups")
        XCTAssertEqual(PhoneBackupWording.stopCancel, "Cancel")
        XCTAssertEqual(PhoneBackupWording.footerOn,
                       "Each time you tap Back up now, Raavu saves a copy of this phone's ring history, with your tags, morning "
                       + "check-ins and experiments, in this folder, unless nothing has changed since the last one. "
                       + "A second copy on the same day takes the place of the first only if this phone made that one and "
                       + "the new one has everything in it, your answers unchanged. Otherwise the first one stays. "
                       + "Raavu never deletes anything in this folder. The copies are locked: only "
                       + "Raavu, with the key in your iCloud Keychain, can open them.")
        XCTAssertEqual(PhoneBackupWording.problem(.noAccess),
                       "Raavu can't reach your backups folder. Tap Choose another folder and pick it again.")
        XCTAssertEqual(PhoneBackupWording.problem(.noAccessPicked),
                       "Raavu can't reach that folder. Choose the folder again, or make a new one.")
        XCTAssertEqual(PhoneBackupWording.problem(.noData),
                       "There's nothing to back up yet. Back up now works after this phone's first ring sync.")
        XCTAssertEqual(PhoneBackupWording.notUploaded,
                       "The last copy hasn't reached iCloud yet. Check that iCloud Drive is on and has space.")
        XCTAssertEqual(PhoneBackupWording.kept("ring-phone-2026-12-30.set-aside-1.db.gz"),
                       "An earlier backup was kept as ring-phone-2026-12-30.set-aside-1.db.gz, and the new copy was saved.")
        XCTAssertEqual(PhoneBackupWording.problem(.notSaved),
                       "The last backup couldn't be saved. Check that iCloud Drive is on and has space, then tap Back up "
                       + "now again.")
        XCTAssertEqual(PhoneBackupWording.problem(.notReadable),
                       "Raavu couldn't read this folder yet. It may still be downloading from iCloud. Try again in a "
                       + "minute, with the phone online.")
        XCTAssertEqual(PhoneBackupWording.problem(.macFolder),
                       "This is your Mac's backups folder. Make a new folder for this phone's backups and choose that one.")
        XCTAssertEqual(PhoneBackupWording.problem(.otherOwnerFirst),
                       "This folder already holds Raavu backups from another phone or an earlier install, so this "
                       + "phone doesn't save its copies there. Make a new folder for this phone's backups and choose that one.")
        XCTAssertEqual(PhoneBackupWording.problem(.otherOwnerLater),
                       "Another phone or a new install is now saving backups in this folder, so this phone stopped. Choose "
                       + "another folder for this phone.")
        XCTAssertEqual(PhoneBackupWording.problem(.todayTaken),
                       "Today's copy in this folder came from another phone or an earlier install, so it was left as it is. "
                       + "Tap Back up now again tomorrow.")
        XCTAssertEqual(PhoneBackupWording.problem(.busy), "A ring sync is running. Try again when it's done.")
        XCTAssertEqual(PhoneBackupWording.problem(.noKey),
                       "Raavu couldn't read the key that locks your backups, so nothing was saved. Unlock this "
                       + "iPhone and tap Back up now again.")
        XCTAssertEqual(PhoneBackupWording.problem(.noEntries),
                       "Raavu couldn't read your tags, check-ins or experiments, so nothing was saved. Restart this "
                       + "iPhone and tap Back up now again.")
        XCTAssertEqual(PhoneBackupWording.aboutInternet,
                       "It never sends anything over the internet itself. If you keep backups in iCloud Drive, iCloud "
                       + "uploads them, locked, to your Apple account.")
    }

    /// Every fixed and generated text, for the rules below.
    private var allTexts: [String] {
        let london = calendar("Europe/London")
        let now = date("2026-11-19T20:00:00Z")
        let texts: [String] = [
            PhoneBackupWording.sectionHeader, PhoneBackupWording.chooseFolder, PhoneBackupWording.footerOff,
            PhoneBackupWording.alertTitle, PhoneBackupWording.alertChoose, PhoneBackupWording.alertCancel,
            PhoneBackupWording.alertMessage(databaseBytes: 1), PhoneBackupWording.alertMessage(databaseBytes: 99_000_000),
            PhoneBackupWording.folderLabel, PhoneBackupWording.lastBackupLabel, PhoneBackupWording.notYet,
            PhoneBackupWording.saving, PhoneBackupWording.backUpNow, PhoneBackupWording.chooseAnother,
            PhoneBackupWording.stop, PhoneBackupWording.stopTitle, PhoneBackupWording.stopMessage,
            PhoneBackupWording.stopConfirm, PhoneBackupWording.stopCancel, PhoneBackupWording.footerOn,
            PhoneBackupWording.aboutInternet, PhoneBackupWording.notUploaded, PhoneBackupWording.kept("a copy"),
            PhoneBackupWording.lastBackup(date("2026-11-19T07:45:00Z"), now: now, calendar: london, locale: gb),
            PhoneBackupWording.lastBackup(date("2026-11-10T07:45:00Z"), now: now, calendar: london, locale: gb),
        ]
        return texts + PhoneBackupWording.Problem.allCases.map { PhoneBackupWording.problem($0) }
    }

    func testBackupTextsFollowTheWordingRules() {
        // The words tests/test_ios_project.py refuses in the app's texts, and a few more, then the gendered
        // words ("the second person" instead). Built from pieces, so this file does not hold the words it
        // looks for.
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
        let pattern: String = "(?i)\\b(" + refused.joined(separator: "|") + ")\\b"
        let banned = try! NSRegularExpression(pattern: pattern)
        for text in allTexts {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("\u{2014}"), text)   // no em dash
            XCTAssertNil(banned.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), text)
            // Times are 24-hour: never "AM" or "PM".
            XCTAssertFalse(text.contains(" AM") || text.contains(" PM"), text)
        }
    }
}
