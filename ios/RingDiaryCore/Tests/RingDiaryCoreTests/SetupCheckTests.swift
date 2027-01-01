import Foundation
import XCTest
@testable import RingDiaryCore

// The phone's setup check (#129): its lines, and that its text holds nothing but status words and ages.
final class SetupCheckTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private let versions = SetupCheck.Versions(app: "0.6.0", build: "202612", system: "26.1", model: "iPhone16,2")

    private func facts(ring: Bool = true, problem: SyncProblem? = nil, good: TimeInterval? = 2 * 3600,
                       failedAfter: Bool = false, db: Bool? = true, opened: Bool = true,
                       folder: Bool = true, backup: TimeInterval? = 86400, code: SetupCheck.Facts.RecoveryCode = .opensLastCopy,
                       logging: Bool? = true) -> SetupCheck.Facts {
        var log = PhoneSyncLog(lastGoodSync: good.map { now.addingTimeInterval(-$0) })
        if failedAfter {
            log.lastAttempt = now.addingTimeInterval(-600)
            log.lastAttemptFailed = true
        }
        return SetupCheck.Facts(ringChosen: ring, problem: problem, log: log, databaseOK: db, databaseOpened: opened,
                                backupFolderChosen: folder, lastBackupAt: backup.map { now.addingTimeInterval(-$0) },
                                recoveryCode: code, loggingIsOn: logging)
    }

    private func statuses(_ f: SetupCheck.Facts) -> [String: SetupCheck.Status] {
        Dictionary(uniqueKeysWithValues: SetupCheck.lines(f, now: now).map { ($0.name, $0.status) })
    }

    func testAHealthySetupIsAllGood() {
        let lines = SetupCheck.lines(facts(), now: now)
        XCTAssertEqual(lines.map(\.status), [.ok, .ok, .ok, .ok, .ok])
        let text = SetupCheck.report(lines, versions: versions)
        XCTAssertTrue(text.hasSuffix("All good."))
        XCTAssertTrue(text.contains("OK       Last sync: last good sync 2 hours ago"), text)
        XCTAssertTrue(text.contains("Backups: last copy saved 24 hours ago"), text)
    }

    func testTheTextNamesTheAppAndTheKindOfPhone() {
        let text = SetupCheck.report(SetupCheck.lines(facts(), now: now), versions: versions).split(separator: "\n")
        XCTAssertEqual(text[0], "Raavu setup check (no readings, names or ids)")
        XCTAssertEqual(text[1], "Raavu 0.6.0 (202612), iOS 26.1, iPhone16,2")
        XCTAssertEqual(text.count, 8)
    }

    func testOvernightLogging() {
        XCTAssertEqual(statuses(facts(logging: true))["Overnight logging"], .ok)
        XCTAssertEqual(statuses(facts(logging: false))["Overnight logging"], .check)
        XCTAssertEqual(statuses(facts(logging: nil))["Overnight logging"], .check)
    }

    func testAFailedTryAfterTheLastGoodSyncIsACheck() {
        let lines = SetupCheck.lines(facts(failedAfter: true), now: now)
        XCTAssertEqual(lines[1], SetupCheck.Line(.check, "Last sync", "last good sync 2 hours ago; the try after it failed"))
        XCTAssertTrue(SetupCheck.report(lines, versions: versions).hasSuffix("0 problems, 1 to check."))
    }

    func testOldSyncs() {
        XCTAssertEqual(statuses(facts(good: 30 * 3600))["Last sync"], .check)
        XCTAssertEqual(statuses(facts(good: 4 * 86400))["Last sync"], .problem)
        XCTAssertEqual(statuses(facts(good: nil))["Last sync"], .problem)
        XCTAssertEqual(statuses(facts(ring: false, good: nil))["Last sync"], .check)
        XCTAssertEqual(statuses(facts(ring: false, good: nil))["Ring"], .problem)
    }

    func testTheLastSyncsProblemNamesTheLink() {
        XCTAssertEqual(SetupCheck.lines(facts(problem: .bluetoothOff), now: now)[1],
                       SetupCheck.Line(.problem, "Ring link", "Bluetooth is off"))
        XCTAssertEqual(statuses(facts(problem: .bluetoothNotAllowed))["Ring link"], .problem)
        XCTAssertEqual(statuses(facts(problem: .notFound))["Ring link"], .check)
        XCTAssertEqual(statuses(facts(problem: .anotherRingPaired))["Ring link"], .check)
        XCTAssertEqual(statuses(facts(problem: .ringNotRecognised))["Ring link"], .check)
        XCTAssertEqual(statuses(facts(problem: .partial))["Ring link"], .check)
        XCTAssertEqual(statuses(facts(problem: .interrupted))["Ring link"], .check)
        XCTAssertEqual(statuses(facts(problem: .noRingChosen))["Last sync"], .ok)
    }

    func testTheDatabase() {
        XCTAssertEqual(statuses(facts(db: false))["Database"], .problem)
        XCTAssertEqual(statuses(facts(db: nil))["Database"], .check)
        XCTAssertEqual(statuses(facts(db: nil, opened: false))["Database"], .problem)
        XCTAssertEqual(statuses(facts(problem: .cannotOpenData))["Database"], .problem)
        XCTAssertEqual(statuses(facts(problem: .dataFromNewerVersion))["Database"], .problem)
        XCTAssertEqual(statuses(facts(problem: .dataFromNewerVersion))["Last sync"], .ok)
    }

    func testDataFromANewerVersionNamesTheFix() throws {
        let line = try XCTUnwrap(SetupCheck.lines(facts(problem: .dataFromNewerVersion), now: now)
            .first { $0.name == "Database" })
        XCTAssertEqual(line.status, .problem)
        XCTAssertTrue(line.detail.contains("newer version of Raavu"))
        XCTAssertTrue(line.detail.contains("update Raavu"))
    }

    func testBackups() {
        XCTAssertEqual(statuses(facts(folder: false))["Backups"], .check)
        XCTAssertEqual(statuses(facts(backup: nil))["Backups"], .check)
        XCTAssertEqual(statuses(facts(backup: 8 * 86400))["Backups"], .check)
        let without: [(SetupCheck.Facts.RecoveryCode, String)] = [
            (.notSaved, "no recovery code saved yet"), (.newerThanLastCopy, "your recovery code doesn't open it yet"),
            (.keyMissing, "the key for your recovery code is gone, so no new ones are saved"),
        ]
        for (code, words) in without {
            XCTAssertTrue(SetupCheck.lines(facts(code: code), now: now)
                .contains(SetupCheck.Line(.check, "Backups", "last copy saved 24 hours ago; " + words)), words)
        }
        // Nothing saved yet, and nothing can be.
        XCTAssertTrue(SetupCheck.lines(facts(backup: nil, code: .keyMissing), now: now).contains(SetupCheck.Line(
            .check, "Backups", "folder chosen, no copy saved yet; the key for your recovery code is gone, so none can be saved")))
    }

    /// The whole text, word for word, so a name, a reading or a path added to any line fails here.
    private func assertText(_ f: SetupCheck.Facts, _ lines: [String], file: StaticString = #filePath, line: UInt = #line) {
        let head = ["Raavu setup check (no readings, names or ids)", "Raavu 0.6.0 (202612), iOS 26.1, iPhone16,2"]
        XCTAssertEqual(SetupCheck.report(SetupCheck.lines(f, now: now), versions: versions),
                       (head + lines).joined(separator: "\n"), file: file, line: line)
    }

    func testTheWholeTextInEachLoggingState() {
        func lines(_ logging: String, _ end: String) -> [String] {
            ["OK       Ring: chosen on this iPhone", "OK       Last sync: last good sync 2 hours ago", logging,
             "OK       Database: opens, integrity check ok", "OK       Backups: last copy saved 24 hours ago", end]
        }
        assertText(facts(), lines("OK       Overnight logging: on", "All good."))
        assertText(facts(logging: false), lines("CHECK    Overnight logging: the ring hasn't confirmed the settings "
                                                + "chosen in Raavu; a full sync checks them again", "0 problems, 1 to check."))
        assertText(facts(logging: nil), lines("CHECK    Overnight logging: not known; a full sync reads the ring's settings",
                                              "0 problems, 1 to check."))
    }

    func testTheWholeTextWhenThingsWentWrong() {
        assertText(facts(ring: false, good: nil, folder: false, backup: nil, logging: nil), [
            "PROBLEM  Ring: no ring chosen yet (Ring tab, Choose my ring)",
            "CHECK    Last sync: this iPhone has never synced with the ring",
            "CHECK    Overnight logging: not known; a full sync reads the ring's settings",
            "OK       Database: opens, integrity check ok",
            "CHECK    Backups: no folder chosen (Ring tab > Settings > Your backups)", "1 problem, 3 to check."])
        assertText(facts(problem: .bluetoothNotAllowed, db: false, backup: nil), [
            "OK       Ring: chosen on this iPhone",
            "PROBLEM  Ring link: Bluetooth is not allowed for Raavu (turn on Raavu in iPhone Settings > Privacy & Security > Bluetooth)",
            "OK       Overnight logging: on",
            "PROBLEM  Database: failed its integrity check; bring back a backup",
            "CHECK    Backups: folder chosen, no copy saved yet", "2 problems, 1 to check."])
        assertText(facts(problem: .partial, db: nil, opened: false, logging: false), [
            "OK       Ring: chosen on this iPhone",
            "CHECK    Ring link: some replies were missing in the last sync",
            "CHECK    Overnight logging: the ring hasn't confirmed the settings chosen in Raavu; a full sync checks them again",
            "PROBLEM  Database: the ring data on this iPhone could not be opened",
            "OK       Backups: last copy saved 24 hours ago", "1 problem, 2 to check."])
    }

    /// A newer database stops every sync, so the text must not send anyone to one.
    func testNoSyncIsSuggestedWhileANewerDatabaseBlocksIt() {
        for (logging, start) in [(false, "the ring hasn't confirmed the settings chosen in Raavu; "), (nil, "not known; ")] as [(Bool?, String)] {
            assertText(facts(problem: .dataFromNewerVersion, failedAfter: true, logging: logging), [
                "OK       Ring: chosen on this iPhone",
                "CHECK    Last sync: last good sync 2 hours ago; the try after it failed",
                "CHECK    Overnight logging: \(start)update Raavu first",
                "PROBLEM  Database: saved by a newer version of Raavu; update Raavu to open it",
                "OK       Backups: last copy saved 24 hours ago", "1 problem, 2 to check."])
        }
    }

    func testTheHeaderTakesOnlyVersionsFromTheAppsInfo() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.6.0", "CFBundleVersion": "202612",
                                   "CFBundleName": "Sample name", "CFBundleIdentifier": "sample.id"]
        XCTAssertEqual(SetupCheck.Versions(info: info, system: "26.1", machine: "iPhone16,2"), versions)
        XCTAssertEqual(SetupCheck.Versions(info: nil, system: "26.1", machine: "iPhone16,2").line,
                       "Raavu ? (?), iOS 26.1, iPhone16,2")
    }

    func testCheckAgainTakesTheLastResultAwayAndCopiedMeansTheTextOnScreen() {
        let first = SetupCheck.lines(facts(), now: now), second = SetupCheck.lines(facts(db: false), now: now)
        var panel = SetupCheck.Panel()
        XCTAssertNil(panel.copy(versions: versions))
        XCTAssertFalse(panel.copied)
        panel.begin()
        panel.finish(first)
        XCTAssertEqual(panel.copy(versions: versions), SetupCheck.report(first, versions: versions))
        XCTAssertTrue(panel.copied)
        panel.begin()  // the database is being checked: nothing old is left to copy
        XCTAssertTrue(panel.checking)
        XCTAssertNil(panel.lines)
        XCTAssertNil(panel.copy(versions: versions))
        XCTAssertFalse(panel.copied)
        panel.finish(second)
        XCTAssertFalse(panel.checking)
        XCTAssertFalse(panel.copied)
        XCTAssertEqual(panel.copy(versions: versions), SetupCheck.report(second, versions: versions))
    }

    func testAgoMatchesTheMac() {
        XCTAssertEqual(SetupCheck.ago(now.addingTimeInterval(-60), now: now), "1 minute ago")
        XCTAssertEqual(SetupCheck.ago(now.addingTimeInterval(-47 * 3600), now: now), "47 hours ago")
        XCTAssertEqual(SetupCheck.ago(now.addingTimeInterval(-3 * 86400), now: now), "3 days ago")
        XCTAssertEqual(SetupCheck.ago(now.addingTimeInterval(3600), now: now), "0 minutes ago")
    }
}
