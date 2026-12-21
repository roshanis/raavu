import Foundation
import XCTest
@testable import RingDiaryCore

// The phone's setup check (#129): its lines, and that its text holds nothing but status words and ages.
final class SetupCheckTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private let versions = SetupCheck.Versions(app: "0.6.0", build: "202612", system: "26.1", model: "iPhone16,2")

    private func facts(ring: Bool = true, problem: SyncProblem? = nil, good: TimeInterval? = 2 * 3600,
                       failedAfter: Bool = false, db: Bool? = true, opened: Bool = true,
                       folder: Bool = true, backup: TimeInterval? = 86400, logging: Bool? = true) -> SetupCheck.Facts {
        var log = PhoneSyncLog(lastGoodSync: good.map { now.addingTimeInterval(-$0) })
        if failedAfter {
            log.lastAttempt = now.addingTimeInterval(-600)
            log.lastAttemptFailed = true
        }
        return SetupCheck.Facts(ringChosen: ring, problem: problem, log: log, databaseOK: db, databaseOpened: opened,
                                backupFolderChosen: folder, lastBackupAt: backup.map { now.addingTimeInterval(-$0) },
                                loggingIsOn: logging)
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
    }

    func testTheTextHoldsOnlyStatusWordsAndAges() {
        // Every line is one of the fixed sentences, with at most a rough age in it: no digits but the age.
        let text = SetupCheck.report(SetupCheck.lines(facts(failedAfter: true), now: now), versions: versions)
        for line in text.split(separator: "\n").dropFirst(2).dropLast() {
            let digits = line.filter(\.isNumber)
            XCTAssertLessThanOrEqual(digits.count, 2, String(line))
        }
    }

    func testAgoMatchesTheMac() {
        XCTAssertEqual(SetupCheck.ago(now.addingTimeInterval(-60), now: now), "1 minute ago")
        XCTAssertEqual(SetupCheck.ago(now.addingTimeInterval(-47 * 3600), now: now), "47 hours ago")
        XCTAssertEqual(SetupCheck.ago(now.addingTimeInterval(-3 * 86400), now: now), "3 days ago")
        XCTAssertEqual(SetupCheck.ago(now.addingTimeInterval(3600), now: now), "0 minutes ago")
    }
}
