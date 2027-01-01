// RingStoreTests: today's earlier backup is replaced only by one that holds all of it (issue 282). The phone,
// its lost history and the folder are made up; the sealer is a stand-in, so this runs on Linux too.
import Foundation
import XCTest
import RingTime
@testable import RingStore

/// Not encryption: XOR with the key, and a digest of key, additional data and bytes in place of the tag.
struct XORSealer: BackupSealer {
    private func check(_ key: Data, _ aad: Data, _ body: Data) -> Data {
        var sha = RingSHA256()
        sha.update(Array(key)); sha.update(Array(aad)); sha.update(Array(body))
        return Data(sha.finalize().prefix(16))
    }

    private func mix(_ data: Data, _ key: Data) -> Data { Data(data.enumerated().map { $0.element ^ key[$0.offset % key.count] }) }

    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        let body = mix(plain, key)
        return body + check(key, aad, body)
    }

    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        let body = Data(sealed.dropLast(16))
        guard sealed.count >= 16, Data(sealed.suffix(16)) == check(key, aad, body) else { throw BackupLockError.damaged }
        return mix(body, key)
    }
}

final class PhoneBackupComparisonTests: XCTestCase {
    private let today = RingDay(iso: "2026-12-29")!
    private let now = WallMinute(iso: "2026-12-29T21:00")!
    private let key = Data((0..<32).map { UInt8($0) })
    private let newKey = Data((0..<32).map { UInt8(200 - $0) })
    private let file = "ring-phone-2026-12-29.db.gz"
    private let aside = "ring-phone-2026-12-29.set-aside-1.db.gz"
    private var root: URL!
    private var folderURL: URL!
    private var folder: DirectoryFolder!
    private var written: [WrittenCopy] = []
    /// The temporary folder of the last backup.
    private var work: URL!

    override func setUpWithError() throws {
        root = try ImportFixtures.tempDirectory()
        folderURL = root.appendingPathComponent("Chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        folder = DirectoryFolder(folderURL)
        written = []
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - The phone

    private func minute(_ iso: String) throws -> WallMinute { try XCTUnwrap(WallMinute(iso: iso)) }

    private func addHeartRate(_ phone: RingDatabase, days: ClosedRange<Int>, value: Double = 58) throws {
        for day in days {
            let from = try minute(String(format: "2026-12-%02dT00:00", day))
            try phone.upsertSeries(kind: "hr", rows: (0..<48).map { SeriesPoint(ts: from.adding(minutes: 30 * $0)!, value: value) })
        }
    }

    private func night(_ start: String, _ end: String, light: Int) throws -> SleepSession {
        SleepSession(start: try minute(start), end: try minute(end), stages: [
            SleepStage(start: try minute(start), stage: "light", minutes: light),
            SleepStage(start: nil, stage: "deep", minutes: 60),
        ])
    }

    /// A phone in use since 1 December, with a reading every half hour, a night, a sync and a raw reply.
    private func fullPhone(_ name: String = "full.db") throws -> RingDatabase {
        let phone = try RingDatabase(path: root.appendingPathComponent(name).path)
        try addHeartRate(phone, days: 1...28)
        try phone.upsertSleep([night("2026-12-28T23:00", "2026-12-29T06:30", light: 390)])
        try phone.addRaw(syncedAt: minute("2026-12-29T07:00"), label: "hr", packets: [[0x15, 0x01], [0x15, 0x02]])
        try phone.recordRun(ts: minute("2026-12-29T07:00"), status: "ok", battery: 80, notesJSON: "{}")
        try phone.addBattery(ts: minute("2026-12-29T07:00"), percent: 80, charging: false, source: "sync")
        return phone
    }

    /// The app's own check of its files (`SavedEntries.holdsAll`), here only: is there a file for each earlier one?
    private func filesHeld(_ earlier: [String: Data], _ new: [String: Data]) -> Bool { Set(earlier.keys).isSubset(of: new.keys) }

    /// Back up now, with the steps of the app: the snapshot, the lock, the save.
    @discardableResult
    private func backUp(_ phone: RingDatabase, key: Data? = nil, keys: [Data]? = nil, files: [String: Data] = [:],
                        day: RingDay? = nil) throws -> PhoneBackupSaved {
        let key = key ?? self.key
        work = root.appendingPathComponent("phone-backup-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        let plain = try phone.writeBackup(toPath: work.appendingPathComponent(file).path, files: files)
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: XORSealer())
        let comparison = PhoneBackupComparison(snapshotPath: plain.path, keys: keys ?? [key], sealer: XORSealer(), filesHeld: filesHeld)
        let saved = try PhoneBackupSave.save(locked, day: day ?? today, into: folder, owner: "me", written: written,
                                             newFolder: "folder-1", comparison: comparison).get()
        written.removeAll { $0.folder == saved.written.folder && $0.day == saved.written.day }
        written.append(saved.written)
        // Nothing unpacked on the way is left behind, and nothing readable got into the folder.
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: work.path)), [file, file + ".locked"])
        for name in try names() where name.hasPrefix("ring-phone-") { XCTAssertTrue(BackupLock.isLocked(try bytes(name)), name) }
        return saved
    }

    private func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folderURL.path)) }

    private func bytes(_ name: String) throws -> Data { try Data(contentsOf: folderURL.appendingPathComponent(name)) }

    /// The heart rate readings that a restore of the folder's file `name` brings to an empty phone.
    private func restored(_ name: String, key: Data? = nil) throws -> Int {
        let plain = root.appendingPathComponent(UUID().uuidString + ".db.gz")
        try BackupLock.unlock(try bytes(name), key: key ?? self.key, sealer: XORSealer()).write(to: plain)
        let phone = try RingDatabase.inMemory()
        return try XCTUnwrap(phone.importHistory(fromBackupAt: plain.path, now: now, kind: HistoryImport.phoneBackupKind)
            .tables["samples"]).added
    }

    // MARK: - A lost history

    /// The fault of issue 282: the history was lost, the ring still held its last days, and the day's only full copy
    /// was replaced by them.
    func test_D3_aCopyOfTheLastDaysNeverReplacesTheFullOne() throws {
        try backUp(fullPhone())
        let full = try bytes(file)
        let after = try RingDatabase(path: root.appendingPathComponent("after.db").path)
        try addHeartRate(after, days: 23...29)
        let saved = try backUp(after)
        XCTAssertFalse(saved.replacedOwnCopy)
        XCTAssertEqual(saved.setAsideName, aside)
        XCTAssertEqual(try bytes(aside), full)
        XCTAssertEqual(try restored(aside), 28 * 48)
        XCTAssertEqual(try restored(file), 7 * 48)
        // The next copies of the day take the place of the short one only.
        try addHeartRate(after, days: 22...22)
        let next = try backUp(after)
        XCTAssertTrue(next.replacedOwnCopy)
        XCTAssertNil(next.setAsideName)
        XCTAssertEqual(try bytes(aside), full)
        XCTAssertEqual(try restored(file), 8 * 48)
    }

    /// More readings than before don't make up for missing ones: what counts is which, not how many.
    func test_D3_aLongerHistoryWithoutTheEarlierReadingsKeepsTheEarlierCopy() throws {
        let first = try RingDatabase(path: root.appendingPathComponent("first.db").path)
        try addHeartRate(first, days: 1...2)
        try backUp(first)
        let after = try RingDatabase(path: root.appendingPathComponent("after.db").path)
        try addHeartRate(after, days: 10...29)
        XCTAssertEqual(try backUp(after).setAsideName, aside)
        XCTAssertEqual(try restored(aside), 2 * 48)
    }

    func testASnapshotOfAnEmptyHistoryHasNoReadings() throws {
        let empty = try RingDatabase(path: root.appendingPathComponent("empty.db").path)
        // A failed sync, a battery reading and the person's tags aren't ring history.
        try empty.recordRun(ts: minute("2026-12-29T07:00"), status: "failed", battery: nil, notesJSON: "{}")
        try empty.addBattery(ts: minute("2026-12-29T07:00"), percent: 80, charging: false, source: "sync")
        func snapshot(_ phone: RingDatabase, _ name: String) throws -> PhoneBackupCopy {
            try phone.writeBackup(toPath: root.appendingPathComponent(name).path, files: ["day-tags.json": Data("{}".utf8)])
        }
        let copy = try snapshot(empty, "empty.db.gz")
        XCTAssertFalse(copy.hasReadings)
        XCTAssertFalse(try BackupLock.lockCopy(copy, key: key, sealer: XORSealer()).hasReadings)
        XCTAssertFalse(try snapshot(empty, "plain-empty.db").hasReadings)
        try empty.upsertSleep([night("2026-12-28T23:00", "2026-12-29T06:30", light: 390)])
        XCTAssertTrue(try snapshot(empty, "night.db.gz").hasReadings)
        XCTAssertTrue(try snapshot(fullPhone(), "full.db.gz").hasReadings)
    }

    // MARK: - An ordinary day

    /// A second backup after another sync takes the first one's place, as before: more readings, the last one with a
    /// newer value, a new raw reply, another battery level.
    func testAFullerCopyStillTakesTheEarlierOnesPlace() throws {
        let phone = try fullPhone()
        try backUp(phone, files: ["day-tags.json": Data("a".utf8)])
        try addHeartRate(phone, days: 28...29, value: 61)
        try phone.addRaw(syncedAt: minute("2026-12-29T18:00"), label: "hr", packets: [[0x15, 0x01], [0x15, 0x02]])
        try phone.recordRun(ts: minute("2026-12-29T18:00"), status: "ok", battery: 71, notesJSON: "{}")
        let saved = try backUp(phone, files: ["day-tags.json": Data("b".utf8), "experiments.json": Data("c".utf8)])
        XCTAssertTrue(saved.replacedOwnCopy)
        XCTAssertNil(saved.setAsideName)
        XCTAssertEqual(try names(), [file, "roshi-ring-backups.json"])
        XCTAssertEqual(try restored(file), 29 * 48)
        XCTAssertTrue(folder.changes.contains { $0.hasPrefix("replace ") })
        // Nothing new since: no file is written.
        let changes = folder.changes
        XCTAssertTrue(try backUp(phone, files: ["day-tags.json": Data("b".utf8), "experiments.json": Data("c".utf8)]).skippedUnchanged)
        XCTAssertEqual(folder.changes, changes)
    }

    /// The phone restored today's copy before: its own ledger names that file, and the copy is looked into all the same.
    func test_D3_aLedgerThatNamesTheEarlierCopyProvesNothing() throws {
        let phone = try fullPhone()
        try backUp(phone)
        let plain = root.appendingPathComponent("restored.db.gz")
        try BackupLock.unlock(try bytes(file), key: key, sealer: XORSealer()).write(to: plain)
        let digest = try RingSHA256.hex(fileAtPath: plain.path)
        let after = try RingDatabase(path: root.appendingPathComponent("after.db").path)
        try addHeartRate(after, days: 27...29)
        try after.connection.executeScript(RingSchema.phoneImportsTable)
        try after.connection.execute("INSERT INTO phone_imports (sha256, imported_at, kind, source_name, counts) VALUES (?,?,?,?,?)",
                                     [.text(digest), .text("2026-12-29T08:00"), .text("phone-backup"), .text(file), .text("{}")])
        XCTAssertEqual(try backUp(after).setAsideName, aside)
        // The phone's own ledger, and the one in its copy, are as they were.
        XCTAssertEqual(try after.historyImports().map(\.sha256), [digest])
        // With the whole history back, the copy replaces the short one again.
        try after.importHistory(fromBackupAt: root.appendingPathComponent("full.db").path, now: now)
        XCTAssertTrue(try backUp(after).replacedOwnCopy)
    }

    /// This phone holds all of today's copy through a restore: the ledger's line alone doesn't keep a copy. (The app keeps it,
    /// by `stays`, as in the next test.)
    func testTheLedgersLineIsNoReasonToKeepACopy() throws {
        try backUp(fullPhone())
        let plain = root.appendingPathComponent("restored.db.gz")
        try BackupLock.unlock(try bytes(file), key: key, sealer: XORSealer()).write(to: plain)
        let after = try RingDatabase(path: root.appendingPathComponent("after.db").path)
        try after.importHistory(fromBackupAt: plain.path, now: now, kind: HistoryImport.phoneBackupKind)
        try addHeartRate(after, days: 29...29)
        let saved = try backUp(after)
        XCTAssertTrue(saved.replacedOwnCopy)
        XCTAssertNil(saved.setAsideName)
    }

    /// From before a restore: the person may have the code of this one, and the new one can have another key.
    func testACopyThatStaysIsSetAsideAlsoWhenTheNewOneHoldsAllOfIt() throws {
        let phone = try fullPhone()
        let first = try backUp(phone)
        // `PhoneBackupState.recordingRestore`: there was a restore since.
        written[0].stays = true
        // Nothing new since: it is the newest copy already.
        XCTAssertTrue(try backUp(phone).skippedUnchanged)
        XCTAssertEqual(written[0].stays, true)
        try addHeartRate(phone, days: 29...29)
        let second = try backUp(phone, key: newKey, keys: [newKey, key])
        XCTAssertEqual(second.setAsideName, aside)
        XCTAssertEqual(RingSHA256.hex(try bytes(aside)), first.written.fileSHA256)
        // The next one of the day is an ordinary one again.
        try addHeartRate(phone, days: 30...30)
        XCTAssertTrue(try backUp(phone, key: newKey, keys: [newKey, key]).replacedOwnCopy)
        XCTAssertEqual(try names(), [file, aside, PhoneBackupFolder.markerName])
    }

    /// What the ring sent anew since: a longer night, another heart rate, and steps where the hour was still empty. The
    /// phone keeps the first night and the first reading as past ones, so nothing is lost and no second file is needed.
    func testWhatTheRingChangedSinceIsNoLoss() throws {
        let phone = try fullPhone()
        try phone.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: minute("2026-12-29T08:00"), value: 0)])
        try backUp(phone)
        try phone.upsertSleep([night("2026-12-28T23:00", "2026-12-29T07:15", light: 435)])
        try phone.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: minute("2026-12-28T12:00"), value: 64)])
        try phone.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: minute("2026-12-29T08:00"), value: 312)])
        XCTAssertTrue(try backUp(phone).replacedOwnCopy)
        // A blank or a night cut short changes nothing that is shown.
        try phone.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: minute("2026-12-29T08:00"), value: 0)])
        try phone.upsertSleep([night("2026-12-28T23:00", "2026-12-29T02:00", light: 120)])
        XCTAssertTrue(try backUp(phone).replacedOwnCopy)
        XCTAssertEqual(try names(), [file, "roshi-ring-backups.json"])
    }

    /// The history was lost, and the ring gives the same hour another value, or none: the first one is only in the
    /// earlier copy.
    func test_D3_aReadingHiddenByAnotherValueKeepsTheEarlierCopy() throws {
        for (i, value) in [0.0, 290].enumerated() {
            try tearDownWithError()
            try setUpWithError()
            let hour = try minute("2026-12-29T08:00")
            let phone = try fullPhone("phone-\(i).db")
            try phone.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: hour, value: 312)])
            try backUp(phone)
            let after = try fullPhone("after-\(i).db")
            try after.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: hour, value: value)])
            XCTAssertEqual(try backUp(after).setAsideName, aside, "\(value)")
        }
    }

    /// A phone with at least one row in every table of the schema.
    private func phoneWithEverything(_ name: String) throws -> RingDatabase {
        let phone = try fullPhone(name)
        try phone.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: minute("2026-12-05T12:00"), value: 64)])
        try phone.upsertSleep([night("2026-12-28T23:00", "2026-12-29T07:15", light: 435)])
        try phone.connection.execute("INSERT INTO link_log (ts, linked) VALUES ('2026-12-29T07:00', 1)")
        try phone.saveNote(MorningNote(day: today, createdAt: now, facts: "{}", noteValues: "{}", plain: "Slept well.", fixed: "",
                                       source: "plain", aiText: nil, reason: "ok", sent: nil, sentInstructions: nil, sentAt: nil))
        return phone
    }

    /// One row of each table that only the earlier copy has, or that says something else there, keeps it.
    func test_D3_aRowOfAnyTableThatIsGoneKeepsTheEarlierCopy() throws {
        let losses: [(table: String, sql: SQL)] = [
            ("samples", "DELETE FROM samples WHERE ts = '2026-12-05T12:30'"),
            ("samples", "UPDATE samples SET value = 59 WHERE ts = '2026-12-05T12:30'"),
            ("samples", "UPDATE samples SET value = NULL WHERE ts = '2026-12-05T12:30'"),
            ("past_samples", "DELETE FROM past_samples"),
            ("sleep_sessions", "DELETE FROM sleep_sessions"),
            ("sleep_sessions", "UPDATE sleep_sessions SET end = '2026-12-29T05:00'"),
            ("sleep_sessions", "UPDATE sleep_sessions SET wake_day = '2026-12-28'"),
            ("sleep_stages", "DELETE FROM sleep_stages WHERE stage = 'deep'"),
            ("sleep_stages", "UPDATE sleep_stages SET minutes = 61 WHERE stage = 'deep'"),
            ("past_sleep", "DELETE FROM past_sleep"),
            ("raw_packets", "DELETE FROM raw_packets"),
            ("raw_packets", "UPDATE raw_packets SET hex = x'1503' WHERE id = 1"),
            ("sync_runs", "DELETE FROM sync_runs"),
            ("sync_runs", "UPDATE sync_runs SET status = 'failed'"),
            ("battery_log", "DELETE FROM battery_log"),
            ("battery_log", "UPDATE battery_log SET percent = 79"),
            ("link_log", "DELETE FROM link_log"),
            ("link_log", "UPDATE link_log SET linked = 0"),
            ("morning_notes", "DELETE FROM morning_notes"),
            ("morning_notes", "UPDATE morning_notes SET plain = 'Slept badly.'"),
        ]
        for (i, loss) in losses.enumerated() {
            try tearDownWithError()
            try setUpWithError()
            let phone = try phoneWithEverything("phone-\(i).db")
            try backUp(phone)
            let full = try bytes(file)
            try phone.connection.execute(loss.sql)
            XCTAssertGreaterThan(phone.connection.changes, 0, loss.sql.text)
            XCTAssertEqual(try backUp(phone).setAsideName, aside, loss.sql.text)
            XCTAssertEqual(try bytes(aside), full, loss.sql.text)
        }
        // Every table there is has its loss above, and nothing in it makes an unchanged history look like one.
        let phone = try phoneWithEverything("whole.db")
        let tables = try phone.connection.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        XCTAssertEqual(Set(tables.compactMap { $0[0].string }), Set(losses.map(\.table)))
        XCTAssertTrue(try phone.holdsAll(of: phoneWithEverything("same.db"), itself: root.appendingPathComponent("whole.db").path))
    }

    /// The same reply stored twice has to be there twice, wherever its rows are.
    func testRepliesCountByWhatTheySayAndHowOften() throws {
        func phone(_ name: String, _ replies: [[[UInt8]]]) throws -> RingDatabase {
            let phone = try RingDatabase(path: root.appendingPathComponent(name).path)
            for packets in replies { try phone.addRaw(syncedAt: now, label: "hr", packets: packets) }
            return phone
        }
        let a: [[UInt8]] = [[0x15, 0x01], [0x15, 0x02]], b: [[UInt8]] = [[0x16, 0x01]]
        let twice = try phone("twice.db", [a, a]), once = try phone("once.db", [b, a]), all = try phone("all.db", [b, a, a])
        func holds(_ new: RingDatabase, _ earlier: RingDatabase) throws -> Bool {
            defer { try? earlier.connection.execute("DETACH DATABASE newer") }
            return try new.holdsAll(of: earlier, itself: XCTUnwrap(new.connection.filePath))
        }
        XCTAssertTrue(try holds(all, twice))
        XCTAssertTrue(try holds(all, once))
        XCTAssertFalse(try holds(once, twice))
        XCTAssertFalse(try holds(twice, once))
    }

    func test_D3_aTableThisVersionDoesntKnowKeepsTheEarlierCopy() throws {
        let phone = try fullPhone()
        try phone.connection.execute("CREATE TABLE later (ts TEXT)")
        try backUp(phone)
        try addHeartRate(phone, days: 29...29)
        XCTAssertEqual(try backUp(phone).setAsideName, aside)
    }

    func test_D3_anAppFileThatIsGoneKeepsTheEarlierCopy() throws {
        let phone = try fullPhone()
        try backUp(phone, files: ["day-tags.json": Data("tags".utf8), "experiments.json": Data("one".utf8)])
        XCTAssertEqual(try backUp(phone, files: ["day-tags.json": Data("tags".utf8)]).setAsideName, aside)
        // The app says it, from the files of the two copies.
        let plain = try phone.writeBackup(toPath: root.appendingPathComponent("again.db.gz").path, files: ["experiments.json": Data("two".utf8)])
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: XORSealer())
        var asked: [[String: Data]] = []
        for held in [true, false] {
            let comparison = PhoneBackupComparison(snapshotPath: plain.path, keys: [key], sealer: XORSealer()) {
                asked = [$0, $1]
                return held
            }
            XCTAssertEqual(comparison.mayReplace(file, digest: try folder.digest(of: file), with: locked, in: folder), held)
            XCTAssertEqual(asked, [["day-tags.json": Data("tags".utf8)], ["experiments.json": Data("two".utf8)]])
        }
    }

    /// An app file that this version doesn't read is no file that the new copy holds.
    func test_D3_anAppFileThatCantBeReadKeepsTheEarlierCopy() throws {
        let phone = try fullPhone()
        let tags = ["day-tags.json": Data("tags".utf8)]
        let new = try phone.writeBackup(toPath: root.appendingPathComponent("new.db.gz").path, files: tags)
        let locked = try BackupLock.lockCopy(new, key: key, sealer: XORSealer())
        let comparison = PhoneBackupComparison(snapshotPath: new.path, keys: [key], sealer: XORSealer(), filesHeld: filesHeld)
        func holds(_ change: (SQLiteConnection) throws -> Void) throws -> Bool {
            let database = root.appendingPathComponent(UUID().uuidString + ".db").path
            _ = try phone.writeBackup(toPath: database, files: tags)
            try change(SQLiteConnection(path: database))
            let plain = try Data(contentsOf: URL(fileURLWithPath: database))
            try BackupLock.lock(plain, key: key, sealer: XORSealer()).write(to: folderURL.appendingPathComponent(file))
            return comparison.mayReplace(file, digest: try folder.digest(of: file), with: locked, in: folder)
        }
        XCTAssertTrue(try holds { _ in })
        XCTAssertFalse(try holds { try $0.execute("INSERT INTO app_files (name, data) VALUES ('big.json', zeroblob(?))", [SQLValue(BackupFiles.mostBytes + 1)]) })
        XCTAssertFalse(try holds { try $0.execute("INSERT INTO app_files (name, data) VALUES ('words.json', 'text')") })
    }

    // MARK: - What can't be compared

    func test_D3_anEarlierCopyThatCantBeLookedIntoIsKept() throws {
        let phone = try fullPhone()
        try backUp(phone)
        let first = try bytes(file)
        try addHeartRate(phone, days: 29...29)
        folder.refusesCopyOut = true
        XCTAssertEqual(try backUp(phone).setAsideName, aside)
        XCTAssertEqual(try bytes(aside), first)
    }

    /// A folder that can't hand out its files, as Android's: with a comparison nothing is replaced, without one the
    /// caller sees to it.
    func testAFolderWithoutCopyOutReplacesOnlyForACallerThatComparesItself() throws {
        final class Plain: PhoneBackupFolderAccess {
            let base: DirectoryFolder
            init(_ base: DirectoryFolder) { self.base = base }
            func list() throws -> [ListedBackup] { try base.list() }
            func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { base.readMarker(listed: listed) }
            func create(_ name: String, contents: Data) throws { try base.create(name, contents: contents) }
            func copy(localFile path: String, to name: String) throws { try base.copy(localFile: path, to: name) }
            func rename(_ from: String, to: String) throws { try base.rename(from, to: to) }
            func replace(_ name: String, with from: String, expecting digest: String) throws {
                try base.replace(name, with: from, expecting: digest)
            }
            func size(of name: String) throws -> Int64 { try base.size(of: name) }
            func digest(of name: String) throws -> String { try base.digest(of: name) }
        }
        try backUp(fullPhone())
        let plain = try fullPhone("again.db").writeBackup(toPath: root.appendingPathComponent("again.db.gz").path)
        func save(_ comparison: PhoneBackupComparison?) throws -> PhoneBackupSaved {
            try PhoneBackupSave.save(plain, day: today, into: Plain(folder), owner: "me", written: written, newFolder: "x",
                                     comparison: comparison, skipIfUnchanged: false).get()
        }
        let saved = try save(PhoneBackupComparison(snapshotPath: plain.path, keys: [key], sealer: XORSealer(), filesHeld: filesHeld))
        XCTAssertEqual(saved.setAsideName, aside)
        written = [saved.written]
        XCTAssertTrue(try save(nil).replacedOwnCopy)
    }

    // MARK: - The key

    /// The key is gone from the keychain and a new one was made: the unchanged history is saved again with it, and the
    /// copy with the lost key stays, in case the key comes back.
    func test_D3_anUnchangedBackupIsSavedAgainWhenItsKeyIsGone() throws {
        let phone = try fullPhone()
        try backUp(phone)
        let old = try bytes(file)
        let saved = try backUp(phone, key: newKey)
        XCTAssertFalse(saved.skippedUnchanged)
        XCTAssertEqual(saved.setAsideName, aside)
        XCTAssertEqual(try bytes(aside), old)
        XCTAssertEqual(try restored(file, key: newKey), 28 * 48)
        XCTAssertTrue(try backUp(phone, key: newKey).skippedUnchanged)
    }

    /// The same for a copy of an earlier day: today's is written beside it.
    func testAnUnchangedBackupOfAnotherDayWithALostKeyIsNotSkipped() throws {
        let phone = try fullPhone()
        let yesterday = try XCTUnwrap(RingDay(iso: "2026-12-28"))
        try backUp(phone, day: yesterday)
        XCTAssertTrue(try backUp(phone).skippedUnchanged)
        XCTAssertFalse(try backUp(phone, key: newKey).skippedUnchanged)
        XCTAssertEqual(try restored("ring-phone-2026-12-28.db.gz"), 28 * 48)
        XCTAssertEqual(try restored(file, key: newKey), 28 * 48)
    }

    /// The phone has both keys, so the earlier copy can be compared, and the new one holds all of it. It stays all the same: the
    /// person may have the code of its key only. Also on the way back: a second key was used while the first was gone, and the
    /// copy of today is the only one that it opens.
    func test_D3_aCopyWithAnotherKeyIsNeverReplaced() throws {
        let phone = try fullPhone()
        try backUp(phone, day: try XCTUnwrap(RingDay(iso: "2026-12-28")))
        let yesterdays = try bytes("ring-phone-2026-12-28.db.gz")
        try addHeartRate(phone, days: 29...29)
        XCTAssertNil(try backUp(phone, key: newKey).setAsideName)
        let only = try bytes(file)
        for more in [[:], ["more.json": Data("{}".utf8)]] {
            written.removeAll { $0.day == today.iso }
            written.append(WrittenCopy(folder: "folder-1", day: today.iso, bytes: Int64(only.count), fileSHA256: RingSHA256.hex(only), damage: ""))
            try only.write(to: folderURL.appendingPathComponent(file))
            try? FileManager.default.removeItem(at: folderURL.appendingPathComponent(aside))
            let saved = try backUp(phone, keys: [newKey, key], files: more)
            XCTAssertFalse(saved.skippedUnchanged)
            XCTAssertFalse(saved.replacedOwnCopy)
            XCTAssertEqual(saved.setAsideName, aside)
            XCTAssertEqual(try bytes(aside), only)
            XCTAssertEqual(try restored(aside, key: newKey), 29 * 48)
            XCTAssertEqual(try restored(file), 29 * 48)
            XCTAssertEqual(try bytes("ring-phone-2026-12-28.db.gz"), yesterdays)
        }
        // With the same key the next one takes its place again.
        XCTAssertTrue(try backUp(phone, keys: [newKey, key], files: ["more.json": Data("{}".utf8), "a.json": Data()]).replacedOwnCopy)
        XCTAssertEqual(try bytes(aside), only)
    }

    /// A copy from before locking opens without any key. A locked one takes its place.
    func testACopyFromBeforeLockingGivesWay() throws {
        let phone = try fullPhone()
        try backUp(phone)
        let plain = try Data(contentsOf: work.appendingPathComponent(file))
        try plain.write(to: folderURL.appendingPathComponent(file))
        written = [WrittenCopy(folder: "folder-1", day: today.iso, bytes: Int64(plain.count), fileSHA256: RingSHA256.hex(plain))]
        XCTAssertTrue(try backUp(phone).replacedOwnCopy)
    }

    /// The file changes between the first look and the comparison: it isn't the one the record names any more.
    func testTheComparisonIsAboutTheExactFile() throws {
        let phone = try fullPhone()
        try backUp(phone)
        let comparison = PhoneBackupComparison(snapshotPath: work.appendingPathComponent(file).path, keys: [key],
                                               sealer: XORSealer(), filesHeld: filesHeld)
        let digest = try folder.digest(of: file)
        let locked = PhoneBackupCopy(path: work.appendingPathComponent(file + ".locked").path, bytes: 1, sha256: "")
        XCTAssertTrue(comparison.mayReplace(file, digest: digest, with: locked, in: folder))
        XCTAssertFalse(comparison.mayReplace(file, digest: String(repeating: "0", count: 64), with: locked, in: folder))
        XCTAssertTrue(comparison.isLockedAlike(file, digest: digest, as: locked, in: folder))
        XCTAssertFalse(comparison.isLockedAlike(file, digest: "0", as: locked, in: folder))
        // A copy from before locking is not locked alike.
        let plain = PhoneBackupCopy(path: work.appendingPathComponent(file).path, bytes: 1, sha256: "")
        XCTAssertFalse(comparison.isLockedAlike(file, digest: digest, as: plain, in: folder))
        try FileManager.default.copyItem(at: work.appendingPathComponent(file), to: folderURL.appendingPathComponent("plain.db.gz"))
        XCTAssertFalse(comparison.isLockedAlike("plain.db.gz", digest: try folder.digest(of: "plain.db.gz"), as: plain, in: folder))
    }
}
