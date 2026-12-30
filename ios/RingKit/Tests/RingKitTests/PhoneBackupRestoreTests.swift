// RingKitTests: every copy the phone saves can be brought back by the history import, and bringing
// one back only adds what the phone lacks. Synthetic rows in temporary files only.
import Foundation
import XCTest
import RingKit
import RingStore

/// For copies that aren't locked: it is never asked to open one.
private struct NoSealer: BackupSealer {
    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data { throw BackupLockError.wrongKey }
    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data { throw BackupLockError.wrongKey }
}

final class PhoneBackupRestoreTests: XCTestCase {
    private var dir: URL!
    private let now = WallMinute(iso: "2026-11-19T09:00")!
    private let days = ["2026-11-14", "2026-11-15", "2026-11-16", "2026-11-17", "2026-11-18"]

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringkit-phone-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    /// A phone history with five nights, heart rate, steps rows, raw replies, syncs and battery readings.
    private func makeHistory(at path: String) throws -> RingHistory {
        let history = try RingHistory(path: path)
        let db = history.database
        for (n, iso) in days.enumerated() {
            let day = try XCTUnwrap(RingDay(iso: iso))
            let evening = try XCTUnwrap(day.adding(days: -1)).midnight.adding(minutes: 23 * 60 + n * 5)!
            let morning = day.midnight.adding(minutes: 6 * 60 + 40 + n * 3)!
            try db.upsertSleep([RingStore.SleepSession(start: evening, end: morning, stages: [
                RingStore.SleepStage(start: evening, stage: "light", minutes: 190 + n),
                RingStore.SleepStage(start: nil, stage: "deep", minutes: 110),
                RingStore.SleepStage(start: nil, stage: "rem", minutes: 95 - n),
            ])])
            try db.upsertSeries(kind: "hr", rows: (0..<48).map {
                SeriesPoint(ts: day.midnight.adding(minutes: 30 * $0)!, value: Double(52 + ($0 + n) % 9))
            })
            try db.upsertSeries(kind: "hrv", rows: (0..<8).map {
                SeriesPoint(ts: day.midnight.adding(minutes: 60 * $0)!, value: Double(40 + $0 + n))
            })
            try db.upsertSteps((0..<24).map {
                StepRow(start: day.midnight.adding(minutes: 7 * 60 + 15 * $0)!, steps: 200 + 10 * $0, calories: 9, distance: 140)
            })
            let synced = day.midnight.adding(minutes: 8 * 60)!
            try db.addRaw(syncedAt: synced, label: "steps:0", packets: [[0x43, UInt8(n)], [0x43, 0xFF]])
            try db.recordRun(ts: synced, status: "ok", battery: 90 - n, notesJSON: "{}")
            try db.addBattery(ts: synced, percent: 90 - n, charging: false, source: "sync")
        }
        return history
    }

    private func count(_ db: RingDatabase, _ table: String) throws -> Int {
        try XCTUnwrap(db.connection.scalar(try XCTUnwrap(Self.countSQL[table], table))?.int, table)
    }

    private static let countSQL: [String: SQL] = [
        "samples": "SELECT COUNT(*) FROM samples", "sleep_sessions": "SELECT COUNT(*) FROM sleep_sessions",
        "sleep_stages": "SELECT COUNT(*) FROM sleep_stages", "raw_packets": "SELECT COUNT(*) FROM raw_packets",
        "sync_runs": "SELECT COUNT(*) FROM sync_runs", "battery_log": "SELECT COUNT(*) FROM battery_log",
        "link_log": "SELECT COUNT(*) FROM link_log", "morning_notes": "SELECT COUNT(*) FROM morning_notes",
    ]

    func testPhoneBackupRestoresIntoAnEmptyPhone() throws {
        let phone = try makeHistory(at: path("ring.db"))
        let name = PhoneBackupName(day: try XCTUnwrap(RingDay(iso: "2026-11-19")))
        let copy = try phone.writeBackup(toPath: path(name.fileName))

        let fresh = try RingHistory(path: path("new-phone.db"))
        let report = try fresh.importPhoneBackup(atPath: copy.path, now: now)
        XCTAssertFalse(report.alreadyImported)
        XCTAssertEqual(report.sourceName, "ring-phone-2026-11-19.db.gz")
        XCTAssertEqual(report.sha256, copy.sha256)
        XCTAssertEqual(report.missingTables, [])
        for table in HistoryImport.tables {
            let c = try XCTUnwrap(report.tables[table], table)
            XCTAssertEqual(c.added, c.source, table)
            XCTAssertEqual(c.conflicts + c.skipped + c.present, 0, table)
            XCTAssertEqual(try count(fresh.database, table), try count(phone.database, table), table)
        }
        XCTAssertGreaterThan(report.rowsAdded, 300)
        XCTAssertFalse(fresh.database.deletesBlocked)
        // The same scores, notes and baselines for every day, before and after.
        for iso in days + ["2026-11-19"] {
            let day = try XCTUnwrap(RingDay(iso: iso))
            XCTAssertEqual(try fresh.report(for: day), try phone.report(for: day), iso)
        }
        let today = try XCTUnwrap(RingDay(iso: "2026-11-18"))
        XCTAssertEqual(try fresh.dashboardDays(through: today), try phone.dashboardDays(through: today))
    }

    /// Before 0.6.0 a note could be worded by Claude or Apple Intelligence. The code that did it is gone. A row of it
    /// that is in the database stays: a backup holds every column, a restore brings them back, and a second restore
    /// changes nothing.
    func testANoteAnOldVersionWordedSurvivesABackupAndARestore() throws {
        let phone = try makeHistory(at: path("ring.db"))
        let day = try XCTUnwrap(RingDay(iso: "2026-11-17"))
        let old = RingStore.MorningNote(
            day: day, createdAt: try XCTUnwrap(WallMinute(iso: "2026-11-17T07:58")),
            facts: #"{"last_night":"recorded"}"#, noteValues: #"{"values":{"night_length":"7h 15m"}}"#,
            plain: "Your ring's sleep record last night was 7h 15m.", fixed: "A last sentence.", source: "ai",
            aiText: "Your ring's sleep record last night was 7h 15m, from 23:30 to 06:45.", reason: "ok",
            sent: "sleep length: {night_length}\n", sentInstructions: "Join the fixed phrases.", sentAt: "2026-11-17T07:57")
        try phone.database.saveNote(old)
        let copy = try phone.writeBackup(toPath: path("ring-phone-2026-11-19.db"))
        let fresh = try RingHistory(path: path("new-phone.db"))
        XCTAssertEqual(try fresh.importPhoneBackup(atPath: copy.path, now: now).tables["morning_notes"]?.added, 1)
        XCTAssertEqual(try fresh.database.note(for: day), old)
        // The phone's own note for the day is worked out from the readings, whatever the old row says.
        XCTAssertEqual(try fresh.report(for: day), try phone.report(for: day))
        XCTAssertFalse(try XCTUnwrap(fresh.report(for: day)).noteText.contains("23:30 to 06:45"))
        XCTAssertEqual(try fresh.importPhoneBackup(atPath: copy.path, now: now).rowsAdded, 0)
        XCTAssertEqual(try fresh.database.note(for: day), old)
    }

    func testRestoringTheSameBackupTwiceAddsNothing() throws {
        let phone = try makeHistory(at: path("ring.db"))
        let copy = try phone.writeBackup(toPath: path("ring-phone-2026-11-19.db"))
        let fresh = try RingHistory.inMemory()
        let first = try fresh.importPhoneBackup(atPath: copy.path, now: now)
        let again = try fresh.importPhoneBackup(atPath: copy.path, now: now)
        XCTAssertTrue(again.alreadyImported)
        XCTAssertEqual(again.rowsAdded, 0)
        XCTAssertEqual(again.sha256, first.sha256)
        XCTAssertEqual(try fresh.database.historyImports().count, 1)
    }

    func testRestoreKeepsThePhonesOwnRows() throws {
        let phone = try makeHistory(at: path("ring.db"))
        let copy = try phone.writeBackup(toPath: path("ring-phone-2026-11-19.db"))

        // A phone that already holds some rows of its own: one heart-rate reading with another value, a
        // reading the backup lacks, and a sync run of the same minute with another battery level.
        let other = try RingHistory(path: path("other.db"))
        let first = try XCTUnwrap(RingDay(iso: "2026-11-16")).midnight
        try other.database.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: first, value: 120),
                                                           SeriesPoint(ts: first.adding(minutes: 1)!, value: 61)])
        try other.database.recordRun(ts: first.adding(minutes: 8 * 60)!, status: "ok", battery: 12, notesJSON: "{\"mine\":1}")
        let samplesBefore = try count(other.database, "samples")

        let report = try other.importPhoneBackup(atPath: copy.path, now: now)
        XCTAssertEqual(report.tables["samples"]?.conflicts, 1)
        XCTAssertEqual(report.tables["sync_runs"]?.conflicts, 1)
        let kept = try other.database.series(kind: "hr", start: first, end: first.adding(minutes: 2)!)
        XCTAssertEqual(kept, [SeriesPoint(ts: first, value: 120), SeriesPoint(ts: first.adding(minutes: 1)!, value: 61)])
        XCTAssertEqual(try other.database.connection.query(
            "SELECT battery, notes FROM sync_runs WHERE synced_at=?", [.text(first.adding(minutes: 8 * 60)!.iso)]),
            [[.integer(12), .text("{\"mine\":1}")]])
        XCTAssertEqual(try count(other.database, "samples"),
                       samplesBefore + (report.tables["samples"]?.added ?? 0))
        XCTAssertGreaterThanOrEqual(try count(other.database, "samples"), try count(phone.database, "samples"))
    }

    func testRestoreLedgerSaysPhoneBackup() throws {
        let phone = try makeHistory(at: path("ring.db"))
        let copy = try phone.writeBackup(toPath: path("ring-phone-2026-11-19.db"))
        let fresh = try RingHistory.inMemory()
        try fresh.importPhoneBackup(atPath: copy.path, now: now)
        let ledger = try fresh.database.historyImports()
        XCTAssertEqual(ledger.map(\.kind), ["phone-backup"])
        XCTAssertEqual(ledger.map(\.sourceName), ["ring-phone-2026-11-19.db"])
        XCTAssertEqual(HistoryImport.phoneBackupKind, "phone-backup")
    }

    /// "Import history from your Mac" went in 0.7.6. A backup from a Mac, plain or zipped, still comes back with Restore
    /// from a backup, and one that the old import already added (kind "mac-backup") adds nothing again.
    func testAMacsBackupFileCanBeRestored() throws {
        let mac = try makeHistory(at: path("ring.db"))
        for name in ["ring-2026-11-19.db", "ring-2026-11-19.db.gz"] {
            let backup = path(name)
            _ = try mac.writeBackup(toPath: backup)
            let fresh = try RingHistory.inMemory()
            let report = try fresh.importPhoneBackup(atPath: backup, keys: [], sealer: NoSealer(), now: now)
            XCTAssertEqual(report.sourceName, name)
            for table in HistoryImport.tables {
                XCTAssertEqual(try count(fresh.database, table), try count(mac.database, table), "\(name) \(table)")
            }

            let imported = try RingHistory.inMemory()
            try imported.database.importHistory(fromBackupAt: backup, now: now)
            XCTAssertEqual(try imported.database.historyImports().map(\.kind), ["mac-backup"])
            let again = try imported.importPhoneBackup(atPath: backup, keys: [], sealer: NoSealer(), now: now)
            XCTAssertTrue(again.alreadyImported, name)
            XCTAssertEqual(again.rowsAdded, 0, name)
            XCTAssertEqual(try imported.database.historyImports().count, 1, name)
        }
    }

    func testABackupOfARestoredPhoneRestoresAgain() throws {
        // A copy the phone saves after a restore (it now holds the import ledger) can itself be brought back.
        let phone = try makeHistory(at: path("ring.db"))
        let first = try phone.writeBackup(toPath: path("ring-phone-2026-11-18.db"))
        let restored = try RingHistory(path: path("restored.db"))
        try restored.importPhoneBackup(atPath: first.path, now: now)
        let second = try restored.writeBackup(toPath: path("ring-phone-2026-11-19.db"))
        let third = try RingHistory.inMemory()
        let report = try third.importPhoneBackup(atPath: second.path, now: now)
        for table in HistoryImport.tables {
            XCTAssertEqual(report.tables[table]?.added, try count(phone.database, table), table)
        }
        for iso in days {
            let day = try XCTUnwrap(RingDay(iso: iso))
            XCTAssertEqual(try third.report(for: day), try phone.report(for: day), iso)
        }
    }
}
