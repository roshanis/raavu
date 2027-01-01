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

    // MARK: - A backup by itself

    private struct Moment {
        var on = true, synced = true, foreground = true, busy = false, hasFolder = true, hasData = true, codeKeyMissing = false
    }

    private func byItself(_ state: PhoneBackupState, _ now: String, _ zone: String = "Europe/London", _ moment: Moment = Moment(),
                          code: String? = nil) -> Bool {
        PhoneBackupPolicy.byItself(on: moment.on, synced: moment.synced, foreground: moment.foreground, busy: moment.busy,
                                   hasFolder: moment.hasFolder, hasData: moment.hasData, codeKeyID: code,
                                   codeKeyMissing: moment.codeKeyMissing, state: state, now: date(now), calendar: calendar(zone))
    }

    func testABackupByItselfNeedsTheSwitchAndEverythingATapNeeds() {
        let state = PhoneBackupState().recordingChosen(at: date("2026-11-18T09:00:00Z"))
        XCTAssertTrue(byItself(state, "2026-11-19T07:00:00Z"))
        let moments: [Moment] = [.init(on: false), .init(foreground: false), .init(busy: true), .init(hasFolder: false), .init(hasData: false),
                                 .init(codeKeyMissing: true)]
        for moment in moments { XCTAssertFalse(byItself(state, "2026-11-19T07:00:00Z", "Europe/London", moment), "\(moment)") }
    }

    func testOneBackupByItselfADay() {
        let saved = PhoneBackupState().recordingSuccess(at: date("2026-11-18T22:30:00Z"), day: "2026-11-18",
                                                        copy: .init(folder: "f", day: "2026-11-18", bytes: 1))
        XCTAssertFalse(byItself(saved, "2026-11-18T23:59:00Z"))
        XCTAssertTrue(byItself(saved, "2026-11-19T00:00:00Z"))
        // The days are those where the phone is.
        XCTAssertFalse(byItself(saved, "2026-11-19T05:00:00Z", "America/Chicago"))
        XCTAssertTrue(byItself(saved, "2026-11-19T06:00:00Z", "America/Chicago"))
        // Nothing new today, so the day in the name is an earlier one: that was today's backup all the same.
        let checked = saved.recordingSuccess(at: date("2026-11-19T07:00:00Z"), day: "2026-11-18", copy: saved.written[0])
        XCTAssertFalse(byItself(checked, "2026-11-19T20:00:00Z"))
        XCTAssertTrue(byItself(checked, "2026-11-20T07:00:00Z"))
    }

    /// The code was saved after today's copy, or while it was being made: that copy isn't the one to count on.
    func test_D9_aCopyThatTheCodeDoesntOpenIsNotTodaysBackup() {
        var saved = PhoneBackupState().recordingSuccess(at: date("2026-11-19T07:00:00Z"), day: "2026-11-19",
                                                        copy: .init(folder: "f", day: "2026-11-19", bytes: 1, keyID: "aa"))
        XCTAssertFalse(byItself(saved, "2026-11-19T12:00:00Z"))
        XCTAssertFalse(byItself(saved, "2026-11-19T12:00:00Z", code: "aa"))
        XCTAssertTrue(byItself(saved, "2026-11-19T12:00:00Z", code: "bb"))
        // The other rules stay.
        XCTAssertFalse(byItself(saved, "2026-11-19T12:00:00Z", "Europe/London", Moment(on: false), code: "bb"))
        XCTAssertFalse(byItself(saved.recordingFailure(at: date("2026-11-19T11:30:00Z")), "2026-11-19T12:00:00Z", code: "bb"))
        saved = saved.recordingSuccess(at: date("2026-11-19T12:00:00Z"), day: "2026-11-19",
                                       copy: .init(folder: "f", day: "2026-11-19", bytes: 2, keyID: "bb"))
        XCTAssertFalse(byItself(saved, "2026-11-19T18:00:00Z", code: "bb"))
    }

    /// A sync that failed can have read part of the day. It doesn't use up the day's backup, but somebody whose syncs all break
    /// off still gets one every other day.
    func testAFailedSyncCountsOnlyWhenThereWasNoBackupYesterday() {
        let broken = Moment(synced: false)
        let saved = PhoneBackupState().recordingSuccess(at: date("2026-11-18T07:00:00Z"), day: "2026-11-18",
                                                        copy: .init(folder: "f", day: "2026-11-18", bytes: 1))
        XCTAssertFalse(byItself(saved, "2026-11-18T22:00:00Z", "Europe/London", broken))
        XCTAssertFalse(byItself(saved, "2026-11-19T23:59:00Z", "Europe/London", broken))
        XCTAssertTrue(byItself(saved, "2026-11-19T07:00:00Z"))
        XCTAssertTrue(byItself(saved, "2026-11-20T00:00:00Z", "Europe/London", broken))
        XCTAssertFalse(byItself(saved, "2026-11-20T05:00:00Z", "America/Chicago", broken), "the days are those where the phone is")
        // Nothing saved in this folder yet.
        XCTAssertTrue(byItself(PhoneBackupState().recordingChosen(at: date("2026-11-19T06:00:00Z")), "2026-11-19T07:00:00Z", "Europe/London", broken))
    }

    func testAFailedBackupIsTriedAgainAfterAnHour() {
        let failed = PhoneBackupState().recordingFailure(at: date("2026-11-19T07:00:00Z"))
        XCTAssertFalse(byItself(failed, "2026-11-19T07:59:59Z"))
        XCTAssertTrue(byItself(failed, "2026-11-19T08:00:00Z"))
        // The clock went back: no waiting for a time that is still to come.
        XCTAssertTrue(byItself(failed, "2026-11-19T06:00:00Z"))
    }

    func testTodaySaysWhenTheLastBackupIsOld() {
        func days(_ state: PhoneBackupState, _ now: String, folder: Bool = true) -> Int? {
            PhoneBackupPolicy.overdue(hasFolder: folder, state: state, now: date(now))
        }
        let saved = PhoneBackupState(lastBackupAt: date("2026-11-01T08:00:00Z"), chosenAt: date("2026-10-01T08:00:00Z"))
        XCTAssertNil(days(saved, "2026-11-01T08:00:00Z"))
        XCTAssertNil(days(saved, "2026-11-16T07:59:59Z"))
        XCTAssertEqual(days(saved, "2026-11-16T08:00:00Z"), 15)
        XCTAssertNil(days(saved, "2026-12-16T08:00:00Z", folder: false))
        // A clock set back.
        XCTAssertNil(days(saved, "2026-10-20T08:00:00Z"))
        // Nothing saved yet in the folder in use: from the day it was chosen.
        XCTAssertEqual(days(PhoneBackupState(chosenAt: date("2026-10-01T08:00:00Z")), "2026-11-01T08:00:00Z"), 31)
        XCTAssertNil(days(PhoneBackupState(), "2026-11-01T08:00:00Z"))
        XCTAssertEqual(PhoneBackupWording.overdue(days: 15, saved: true),
                       "Your last backup was 15 days ago. You can make a new one in Ring tab > Settings > Your backups.")
        XCTAssertEqual(PhoneBackupWording.overdue(days: 31, saved: false),
                       "Nothing has been saved yet in the backups folder you chose 31 days ago. Open Ring tab > Settings > Your backups.")
    }

    // MARK: - Old copies cleared out

    func test_D10_whatIsWrittenDownAfterClearingOut() throws {
        func copy(_ folder: String, _ day: Int) -> PhoneBackupState.Copy { .init(folder: folder, day: "2026-11-0\(day)", bytes: Int64(day)) }
        let state = PhoneBackupState(written: [copy("f", 1), copy("g", 1), copy("f", 2), copy("g", 2), copy("f", 3)])
        let after = state.recordingCleared(folder: "f", removed: ["2026-11-01"], staying: ["2026-11-02"])
        XCTAssertEqual(after.written.map { "\($0.folder)\($0.bytes)" }, ["g1", "f2", "g2", "f3"])
        XCTAssertEqual(after.written.map(\.stays), [nil, true, nil, nil])
        XCTAssertEqual(PhoneBackupState.decode(after.encoded()), after)
        XCTAssertEqual(state.recordingCleared(folder: "f", removed: [], staying: []), state)
    }

    /// From before a restore on, and today's file of an earlier install whose folder was taken over: those are never replaced
    /// or cleared out.
    func test_D10_aRestoreLeavesTheCopiesBeforeItForGood() {
        let a = PhoneBackupState.Copy(folder: "f", day: "2026-11-01", bytes: 1), b = PhoneBackupState.Copy(folder: "f", day: "2026-11-02", bytes: 1)
        let restored = PhoneBackupState(written: [a]).recordingRestore()
        XCTAssertEqual(restored.written.map(\.stays), [true])
        let next = restored.recordingSuccess(at: date("2026-11-02T08:00:00Z"), day: "2026-11-02", copy: b)
        XCTAssertEqual(next.written.map(\.stays), [true, nil])
        let adopted = PhoneBackupState(written: [a]).recordingAdopted(at: date("2026-11-03T08:00:00Z"), todays: b, keyID: nil)
        XCTAssertEqual(adopted.written.map(\.stays), [true, true])
        XCTAssertNil(adopted.lastCopy)
        XCTAssertEqual(PhoneBackupState(written: [a]).recordingAdopted(at: date("2026-11-03T08:00:00Z"), todays: nil, keyID: nil).written.count, 1)
    }

    /// The key in use is that of the last copy, or of the one that was brought back, and it outlives another folder and a failure.
    func test_D9_theKeyInUseIsOnRecord() {
        func copy(_ day: String, _ key: String?) -> PhoneBackupState.Copy { .init(folder: "f", day: day, bytes: 1, keyID: key) }
        let now = date("2026-11-19T07:00:00Z")
        let saved = PhoneBackupState().recordingSuccess(at: now, day: "2026-11-19", copy: copy("2026-11-19", "aa"))
        XCTAssertEqual(saved.keyID, "aa")
        XCTAssertEqual(saved.recordingFailure(at: now).recordingChosen(at: now).recordingRestore().keyID, "aa")
        XCTAssertEqual(saved.recordingAdopted(at: now, todays: nil, keyID: "bb").keyID, "bb")
        // The copy brought back was from before copies were locked.
        XCTAssertEqual(saved.recordingAdopted(at: now, todays: nil, keyID: nil).keyID, "aa")
        XCTAssertEqual(saved.recordingSuccess(at: now, day: "2026-11-20", copy: copy("2026-11-20", "cc")).keyID, "aa", "its key was gone for a day")
        XCTAssertEqual(PhoneBackupState.decode(saved.encoded()), saved)
        XCTAssertNil(PhoneBackupState.decode(Data("{}".utf8)).keyID)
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

    func testTheUploadLineIsOnlyAboutTheLastCopy() {
        typealias P = PhoneBackupPolicy
        let copy = PhoneBackupState.Copy(folder: "f1", day: "2026-11-18", bytes: 100)
        XCTAssertEqual(P.upload(lastCopy: copy, fileBytes: 100, uploadError: true, isUploaded: false), .failed)
        XCTAssertEqual(P.upload(lastCopy: copy, fileBytes: 100, uploadError: true, isUploaded: nil), .failed)
        // On iCloud's list, without an error: it is still only on this phone.
        XCTAssertEqual(P.upload(lastCopy: copy, fileBytes: 100, uploadError: false, isUploaded: false), .waiting)
        // Uploaded, or a folder that is not in iCloud, about which nothing is known.
        XCTAssertEqual(P.upload(lastCopy: copy, fileBytes: 100, uploadError: false, isUploaded: nil), .nothingToSay)
        for error in [false, true] {
            XCTAssertEqual(P.upload(lastCopy: copy, fileBytes: 100, uploadError: error, isUploaded: true), .nothingToSay)
            // Not this install's copy any more (another size), not there, or no copy yet.
            XCTAssertEqual(P.upload(lastCopy: copy, fileBytes: 101, uploadError: error, isUploaded: false), .nothingToSay)
            XCTAssertEqual(P.upload(lastCopy: copy, fileBytes: nil, uploadError: error, isUploaded: false), .nothingToSay)
            XCTAssertEqual(P.upload(lastCopy: nil, fileBytes: 100, uploadError: error, isUploaded: false), .nothingToSay)
        }
    }

    /// Old copies go only for the sake of a copy that is in the folder and, unless that is only on this phone, uploaded: a full
    /// iCloud takes no new copies, but it still takes deletions.
    func test_D10_oldCopiesGoOnlyForOneThatHasLeftThePhone() {
        let copy = PhoneBackupState.Copy(folder: "f1", day: "2026-11-18", bytes: 100)
        func clears(_ copy: PhoneBackupState.Copy? = copy, bytes: Int64? = 100, cloud: Bool? = true, error: Bool = false, uploaded: Bool?) -> Bool {
            PhoneBackupPolicy.clearsOut(lastCopy: copy, fileBytes: bytes, isInCloud: cloud, uploadError: error, isUploaded: uploaded)
        }
        XCTAssertTrue(clears(uploaded: true))
        XCTAssertFalse(clears(uploaded: false), "waiting")
        XCTAssertFalse(clears(error: true, uploaded: false), "iCloud is full")
        XCTAssertFalse(clears(error: true, uploaded: true))
        XCTAssertFalse(clears(uploaded: nil), "iCloud doesn't say")
        XCTAssertFalse(clears(cloud: nil, uploaded: nil), "nobody says whether the folder is in iCloud")
        XCTAssertTrue(clears(cloud: false, uploaded: nil), "a folder on this phone")
        for cloud in [true, false] {
            XCTAssertFalse(clears(bytes: nil, cloud: cloud, uploaded: true), "it is gone")
            XCTAssertFalse(clears(bytes: 101, cloud: cloud, uploaded: true), "another file took its place")
            XCTAssertFalse(clears(nil, cloud: cloud, uploaded: true), "the first copy in this folder")
        }
    }

    // MARK: - The recovery code's key

    func testWhichCopiesOpenWithTheCode() {
        XCTAssertTrue(PhoneBackupState().lastCopyOpens(with: "aa"))
        XCTAssertFalse(PhoneBackupState().hasCopies(notOpenedWith: "aa"))
        // A copy from before the code has no key id on record: nobody can say that the code opens it.
        let before = PhoneBackupState().recordingSuccess(at: date("2026-11-18T09:00:00Z"), day: "2026-11-18",
                                                         copy: .init(folder: "f", day: "2026-11-18", bytes: 1))
        XCTAssertFalse(before.lastCopyOpens(with: "aa"))
        XCTAssertTrue(before.hasCopies(notOpenedWith: "aa"))
        let after = before.recordingSuccess(at: date("2026-11-19T09:00:00Z"), day: "2026-11-19",
                                            copy: .init(folder: "f", day: "2026-11-19", bytes: 1, keyID: "aa"))
        XCTAssertTrue(after.lastCopyOpens(with: "aa"))
        XCTAssertTrue(after.hasCopies(notOpenedWith: "aa"))
        XCTAssertFalse(after.lastCopyOpens(with: "bb"))
    }

    /// Records from before the key id still read, and the id is kept.
    func testTheKeyIDIsStored() throws {
        let old = #"{"written":[{"folder":"f","day":"2026-11-18","bytes":1}]}"#
        XCTAssertNil(try JSONDecoder().decode(PhoneBackupState.self, from: Data(old.utf8)).written[0].keyID)
        let copy = PhoneBackupState.Copy(folder: "f", day: "2026-11-18", bytes: 1, keyID: "aa")
        XCTAssertEqual(try JSONDecoder().decode(PhoneBackupState.Copy.self, from: JSONEncoder().encode(copy)), copy)
    }

    /// Today's copy in an earlier install's folder is on record, but not as this phone's last backup.
    func testTakingOverAFolder() {
        let old = PhoneBackupState.Copy(folder: "f", day: "2026-11-18", bytes: 1)
        let todays = PhoneBackupState.Copy(folder: "f", day: "2026-11-18", bytes: 7, stays: true)
        let before = PhoneBackupState().recordingSuccess(at: date("2026-11-18T09:00:00Z"), day: "2026-11-18", copy: old)
        let state = before.recordingAdopted(at: date("2026-11-19T09:00:00Z"), todays: todays, keyID: "aa")
        XCTAssertEqual(state.written, [todays])
        XCTAssertEqual(state.chosenAt, date("2026-11-19T09:00:00Z"))
        XCTAssertNil(state.lastBackupAt)
        XCTAssertNil(state.lastCopy)
        XCTAssertEqual(before.recordingAdopted(at: date("2026-11-19T09:00:00Z"), todays: nil, keyID: "aa").written.map(\.bytes), [old.bytes])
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
        XCTAssertTrue(PhoneBackupWording.alertMessage(databaseBytes: 12_000_001, daily: true).contains("Each copy is about 13 MB."))
    }

    func testEveryTextEqualsTheDesign() {
        XCTAssertEqual(PhoneBackupWording.sectionHeader, "Your backups")
        XCTAssertEqual(PhoneBackupWording.chooseFolder, "Choose a folder for backups")
        XCTAssertEqual(PhoneBackupWording.footerOff, """
            Raavu can keep a copy of this phone's ring history, with your tags, morning check-ins, experiments and \
            corrected sleep times, in a folder you choose. Dreams and settings aren't in it. A copy that is only on this \
            iPhone is lost with it, so choose a folder that is also kept somewhere else. Each copy is locked first. \
            Nothing is copied until you choose a folder.
            """)
        XCTAssertEqual(PhoneBackupWording.alertTitle, "Keep backups in a folder?")
        XCTAssertEqual(PhoneBackupWording.alertMessage(databaseBytes: 4_200_000, daily: true), """
            Raavu will save a locked copy of your ring history, tags, morning check-ins, experiments and corrected \
            sleep times in the folder you choose: once when you choose it, then once a day after a sync, and each time \
            you tap Back up now. With the daily one on, it also deletes its own old copies: the newest 7 stay, and one a \
            week for the 8 weeks before them. You can turn that off. Each copy is about 5 MB. With iCloud Keychain on, \
            the key also reaches your next iPhone. Raavu then shows you a recovery code, which opens the copies without \
            it. If the folder belongs to a cloud service, that service uploads the copies, and may use mobile data. Make \
            a new folder that only you use: anyone you share it with can see the files.
            """)
        // Once the person has turned the switch off, it stays off in the next folder, and the alert says that.
        let off = PhoneBackupWording.alertMessage(databaseBytes: 4_200_000, daily: false)
        XCTAssertTrue(off.hasPrefix("""
            Raavu will save a locked copy of your ring history, tags, morning check-ins, experiments and corrected \
            sleep times in the folder you choose: once when you choose it, and each time you tap Back up now. "Back up \
            once a day" stays off until you turn it on, so Raavu deletes no copy there. Each copy is about 5 MB. With iCloud
            """), off)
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
        XCTAssertEqual(PhoneBackupWording.footerOn, """
            Each copy holds this phone's ring history, with your tags, morning check-ins, experiments and corrected \
            sleep times. Dreams and settings aren't in it. A second copy on the same day replaces the first only if \
            everything in the first is in the second too. Raavu deletes nothing else in this folder. The copies are \
            locked: Raavu opens them with the key in your keychain or with your recovery code.
            """)
        XCTAssertEqual(PhoneBackupWording.footerOnDaily, """
            Each copy holds this phone's ring history, with your tags, morning check-ins, experiments and corrected \
            sleep times. Dreams and settings aren't in it. Raavu deletes a copy only if this phone made it and \
            everything in it is also in a newer one that stays, apart from answers you have changed since. The copies are \
            locked: Raavu opens them with the key in your keychain or with your recovery code.
            """)
        // Whoever turns the daily backup on has read that old copies go (promise D10).
        XCTAssertTrue(RestoreWording.keepFolderNote(daily: true).contains("deletes its own old ones"))
        XCTAssertFalse(RestoreWording.keepFolderNote(daily: false).contains("once a day"))
        // On an iPhone these stand under eight rows, so they stay short.
        for text in [PhoneBackupWording.footerOn, PhoneBackupWording.footerOnDaily] { XCTAssertLessThan(text.count, 420, text) }
        XCTAssertEqual(PhoneBackupWording.daily, "Back up once a day")
        XCTAssertEqual(PhoneBackupWording.dailyNote, """
            After a sync, while Raavu is open. Raavu then clears out its old copies: the newest 7 stay, and one a week \
            for the 8 weeks before them.
            """)
        XCTAssertEqual(PhoneBackupWording.problem(.noAccess),
                       "Raavu can't reach your backups folder. Tap Choose another folder and pick it again.")
        XCTAssertEqual(PhoneBackupWording.problem(.noAccessPicked),
                       "Raavu can't reach that folder. Choose the folder again, or make a new one.")
        XCTAssertEqual(PhoneBackupWording.problem(.noData),
                       "There's nothing to back up yet. Back up now works after this phone's first ring sync.")
        XCTAssertNil(PhoneBackupWording.upload(.nothingToSay))
        XCTAssertEqual(PhoneBackupWording.upload(.waiting), "The last copy is still uploading. Until then it is only on this iPhone.")
        XCTAssertEqual(PhoneBackupWording.upload(.failed),
                       "The last copy couldn't be uploaded, so it is only on this iPhone. Check that iCloud Drive is on and has space.")
        XCTAssertEqual(PhoneBackupWording.kept("ring-phone-2026-12-30.set-aside-1.db.gz"),
                       "An earlier backup was kept as ring-phone-2026-12-30.set-aside-1.db.gz, and the new copy was saved.")
        XCTAssertEqual(PhoneBackupWording.problem(.notSaved),
                       "The last backup couldn't be saved. Check that the folder is still there and has space, then tap Back up "
                       + "now again.")
        XCTAssertEqual(PhoneBackupWording.problem(.notReadable),
                       "Raavu couldn't read this folder yet. It may still be downloading from iCloud. Try again in a "
                       + "minute, with the phone online.")
        XCTAssertEqual(PhoneBackupWording.problem(.macFolder),
                       "This is your Mac's backups folder. Make a new folder for this phone's backups and choose that one.")
        XCTAssertEqual(PhoneBackupWording.problem(.otherOwnerFirst),
                       "This folder already holds Raavu backups from another phone or an earlier install, so nothing "
                       + "was saved there. If they're yours, tap Restore from this folder. If not, make a new folder "
                       + "for this phone's backups and choose that one.")
        XCTAssertTrue(PhoneBackupWording.problem(.otherOwnerFirst).contains("tap \(RestoreWording.fromThisFolder)."))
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
                       "It never sends anything over the internet itself. If your backups folder belongs to a cloud "
                       + "service, such as iCloud Drive, that service uploads the copies, locked.")
        // No text recommends a place in iCloud: App Store guideline 5.1.3 keeps health data out of it (issue 298).
        for text in [PhoneBackupWording.footerOff, PhoneBackupWording.alertMessage(databaseBytes: 1, daily: true), PhoneBackupWording.footerOn,
                     PhoneBackupWording.footerOnDaily, PhoneBackupWording.dailyNote] {
            XCTAssertFalse(text.contains("iCloud Drive"), text)
        }
    }

    /// Every fixed and generated text, for the rules below.
    private var allTexts: [String] {
        let london = calendar("Europe/London")
        let now = date("2026-11-19T20:00:00Z")
        let texts: [String] = [
            PhoneBackupWording.sectionHeader, PhoneBackupWording.chooseFolder, PhoneBackupWording.footerOff,
            PhoneBackupWording.alertTitle, PhoneBackupWording.alertChoose, PhoneBackupWording.alertCancel,
            PhoneBackupWording.alertMessage(databaseBytes: 1, daily: true), PhoneBackupWording.alertMessage(databaseBytes: 99_000_000, daily: false),
            PhoneBackupWording.folderLabel, PhoneBackupWording.lastBackupLabel, PhoneBackupWording.notYet,
            PhoneBackupWording.saving, PhoneBackupWording.backUpNow, PhoneBackupWording.chooseAnother,
            PhoneBackupWording.stop, PhoneBackupWording.stopTitle, PhoneBackupWording.stopMessage,
            PhoneBackupWording.stopConfirm, PhoneBackupWording.stopCancel, PhoneBackupWording.footerOn,
            PhoneBackupWording.footerOnDaily, PhoneBackupWording.daily, PhoneBackupWording.dailyNote,
            PhoneBackupWording.overdue(days: 15, saved: true), PhoneBackupWording.overdue(days: 15, saved: false),
            PhoneBackupWording.aboutInternet, PhoneBackupWording.kept("a copy"),
            PhoneBackupWording.lastBackup(date("2026-11-19T07:45:00Z"), now: now, calendar: london, locale: gb),
            PhoneBackupWording.lastBackup(date("2026-11-10T07:45:00Z"), now: now, calendar: london, locale: gb),
        ]
        return texts + PhoneBackupWording.Problem.allCases.map { PhoneBackupWording.problem($0) }
            + PhoneBackupPolicy.Upload.allCases.compactMap { PhoneBackupWording.upload($0) }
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
